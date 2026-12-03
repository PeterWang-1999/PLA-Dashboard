import Foundation

struct MerchantAPICatalogImport {
    struct Progress: Sendable {
        let category: String
        let language: String
        let completed: Int
        let total: Int
        let message: String
        var fractionWithinStep: Double = 0
    }

    struct Batch: Sendable {
        let category: String
        let language: String
        let items: [MerchantItemRecord]
    }

    struct Summary: Sendable {
        var batchCount = 0
        var skuCount = 0
        var productIDs = Set<String>()
        var skipped = 0
        var unresolvedCategories: [String] = []
    }

    typealias Search = (String, String?) async throws -> ReportPage
    typealias ReadProduct = @Sendable (Candidate) async throws -> Product?

    private static let detailFields = "name,offerId,contentLanguage,feedLabel,productAttributes(mpn,productTypes,title,structuredTitle,link,canonicalLink,imageLink,customLabel0,customLabel1,customLabel2,customLabel3,customLabel4)"

    static func download(
        merchantID: String, accessToken: String, categories: [String: [String: String]], spendByProduct: [String: Int64],
        existingProductIDs: Set<String>, refreshToken: @escaping @Sendable (String) async throws -> String,
        onProgress: @MainActor @Sendable (Progress) -> Void,
        importBatch: @escaping @MainActor @Sendable (Batch) async throws -> Void
    ) async throws -> Summary {
        try MerchantAPIProbe.validate(merchantID: merchantID, accessToken: accessToken)
        let session = MerchantAPIProbe.makeSession()
        let access = MerchantAPIAccess(token: accessToken, session: session, refresh: refreshToken)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await run(categories: categories, spendByProduct: spendByProduct, existingProductIDs: existingProductIDs, search: { query, token in
                let body = try JSONEncoder().encode(ReportRequest(query: query, pageSize: 1_000, pageToken: token))
                do {
                    let data = try await access.request(
                        path: "/reports/v1/accounts/\(merchantID)/reports:search", postBody: body
                    )
                    return try JSONDecoder().decode(ReportPage.self, from: data)
                } catch MerchantAPIProbe.ProbeError.http(403) {
                    throw CatalogError.reportingAccess
                }
            }, readProduct: { candidate in
                let parent = "accounts/\(merchantID)/products/"
                do {
                    let data = try await access.request(path: "/products/v1/" + parent + candidate.requestID,
                        query: [.init(name: "fields", value: detailFields)]
                    )
                    let product = try JSONDecoder().decode(Product.self, from: data)
                    guard product.name == parent + candidate.resourceID || product.name == parent + candidate.requestID else {
                        throw CatalogError.unexpectedProduct
                    }
                    return product
                } catch MerchantAPIProbe.ProbeError.http(404) {
                    return nil
                }
            }, onProgress: onProgress, importBatch: importBatch)
        } onCancel: {
            Task { await access.cancel() }
        }
    }

    static func run(
        categories: [String: [String: String]], spendByProduct: [String: Int64] = [:],
        existingProductIDs: Set<String> = [],
        search: Search, readProduct: @escaping ReadProduct,
        onProgress: @MainActor @Sendable (Progress) -> Void,
        importBatch: @escaping @MainActor @Sendable (Batch) async throws -> Void
    ) async throws -> Summary {
        let ordered = categories.sorted { left, right in
            let leftSpend = Set(left.value.values).reduce(Int64(0)) { $0 + spendByProduct[$1, default: 0] }
            let rightSpend = Set(right.value.values).reduce(Int64(0)) { $0 + spendByProduct[$1, default: 0] }
            return leftSpend == rightSpend ? left.key < right.key : leftSpend > rightSpend
        }.map(\.key)
        let idsByCategory = categories.mapValues { targets in
            Set(targets.values).sorted { left, right in
                let leftSpend = spendByProduct[left, default: 0]
                let rightSpend = spendByProduct[right, default: 0]
                return leftSpend == rightSpend ? left < right : leftSpend > rightSpend
            }
        }
        let plan = [false, true].flatMap { hasGMC in
            [true, false].flatMap { english in
                ordered.compactMap { category -> (String, Bool, [String])? in
                    let ids = (idsByCategory[category] ?? []).filter { existingProductIDs.contains($0) == hasGMC }
                    return ids.isEmpty ? nil : (category, english, ids)
                }
            }
        }
        let writer = BatchWriter(write: importBatch)
        var resolved: [String: CategoryCodes] = [:]
        var summary = Summary()
        var checkedOfferIDs = Set<String>()

        do {
            for (step, (category, english, ids)) in plan.enumerated() {
                try Task.checkCancellation()
                guard let targets = categories[category], !summary.unresolvedCategories.contains(category) else { continue }
                let phase = english ? "英语" : "其他语言"
                await onProgress(.init(category: category, language: phase, completed: step, total: plan.count,
                                       message: "正在筛选 GMC 商品"))
                let codes: CategoryCodes
                if let prior = resolved[category] {
                    codes = prior
                } else {
                    guard let found = try await resolveCategory(category, search: search) else {
                        summary.unresolvedCategories.append(category)
                        continue
                    }
                    codes = found
                    resolved[category] = codes
                }

                for start in stride(from: 0, to: ids.count, by: 60) {
                    try Task.checkCancellation()
                    let end = min(start + 60, ids.count)
                    let stage = "工作区商品 \(start + 1)–\(end) / \(ids.count)"
                    await onProgress(.init(category: category, language: phase, completed: step, total: plan.count,
                                           message: "正在筛选 · \(stage)", fractionWithinStep: Double(start) / Double(ids.count)))
                    let candidates = try await findCandidates(codes: codes, ids: ids[start..<end], english: english, search: search)
                    let languages = Dictionary(grouping: candidates, by: \.languageCode)
                    let byOfferID = Dictionary(grouping: candidates, by: \.offerId)
                    for (languageIndex, language) in languages.keys.sorted().enumerated() {
                        guard let rows = languages[language] else { continue }
                        let unique = rows.filter {
                            byOfferID[$0.offerId]?.count == 1 && !checkedOfferIDs.contains($0.offerId)
                        }
                        summary.skipped += rows.count - unique.count
                        checkedOfferIDs.formUnion(rows.map(\.offerId))
                        guard !unique.isEmpty else { continue }

                        let progress: (Int) async -> Void = { downloaded in
                            let languageFraction = (Double(languageIndex) + Double(downloaded) / Double(unique.count)) / Double(languages.count)
                            let categoryFraction = (Double(start) + Double(end - start) * languageFraction) / Double(ids.count)
                            await onProgress(.init(category: category, language: language, completed: step,
                                                   total: plan.count,
                                                   message: "\(stage) · 详情 \(downloaded) / \(unique.count)",
                                                   fractionWithinStep: categoryFraction))
                        }
                        let detail = try await streamDetails(unique, read: { candidate in
                            let product = try await readProduct(candidate)
                            return product.flatMap { mappedItem($0, candidate: candidate, codes: codes, targets: targets) }
                        }, onProgress: progress) { items in
                            try await writer.submit(.init(category: category, language: language, items: items))
                        }
                        summary.skuCount += detail.skuCount
                        summary.productIDs.formUnion(detail.productIDs)
                        summary.batchCount += detail.batchCount
                        summary.skipped += detail.skipped
                    }
                }
            }
        } catch {
            // The writer owns already queued rows, even if the next request fails or is cancelled.
            try await writer.finish()
            throw error
        }
        try await writer.finish()
        return summary
    }

    private actor BatchWriter {
        private let write: @MainActor @Sendable (Batch) async throws -> Void
        private var pending: Task<Void, Error>?

        init(write: @escaping @MainActor @Sendable (Batch) async throws -> Void) { self.write = write }

        func submit(_ batch: Batch) async throws {
            try await finish()
            let write = self.write
            pending = Task { try await write(batch) }
        }

        func finish() async throws {
            try await pending?.value
            pending = nil
        }
    }

    private static func resolveCategory(_ path: String, search: Search) async throws -> CategoryCodes? {
        let names = path.components(separatedBy: ProductCategoryPath.storageSeparator)
        guard names.count == 2 else { return nil }
        let clauses = names.enumerated().map { index, name in
            let escaped = NSRegularExpression.escapedPattern(for: name)
            return "product_type_l\(index + 1) REGEXP_MATCH " + literal("(?i)^\(escaped) c[0-9]+_$")
        }
        let query = "SELECT id, product_type_l1, product_type_l2 FROM product_view WHERE "
            + clauses.joined(separator: " AND ") + " AND language_code = 'en' LIMIT 20"
        let page = try await search(query, nil)
        let scopes = Set((page.results ?? []).compactMap { row -> CategoryCodes? in
            guard let first = row.productView.productTypeL1, let second = row.productView.productTypeL2 else { return nil }
            let labels = [first, second].map(ProductCategoryPath.displayName(fromSelfBuiltSegment:))
            guard zip(labels, names).allSatisfy({ $0.caseInsensitiveCompare($1) == .orderedSame }) else { return nil }
            return CategoryCodes(levels: [first, second])
        })
        return scopes.count == 1 ? scopes.first : nil
    }

    private static func findCandidates(
        codes: CategoryCodes, ids idGroup: ArraySlice<String>, english: Bool, search: Search
    ) async throws -> [Candidate] {
        var candidates: [String: Candidate] = [:]
        guard idGroup.allSatisfy({ $0.range(of: #"\A[0-9]+\z"#, options: .regularExpression) != nil }) else {
            throw CatalogError.unexpectedProduct
        }
        let validIDs = Set(idGroup)
        let pattern = "^(" + idGroup.joined(separator: "|") + ")(_.*)?$"
        let query = """
            SELECT id, offer_id, language_code, feed_label, channel, product_type_l1, product_type_l2 FROM product_view
            WHERE product_type_l1 REGEXP_MATCH \(literal("^.* \(codes.first)$"))
            AND product_type_l2 REGEXP_MATCH \(literal("^.* \(codes.second)$"))
            AND language_code \(english ? "=" : "!=") 'en'
            AND offer_id REGEXP_MATCH \(literal(pattern))
            """
        var token: String?
        var seenTokens = Set<String>()
        repeat {
            try Task.checkCancellation()
            let page = try await search(query, token)
            for row in page.results ?? [] {
                let view = row.productView
                guard let first = view.productTypeL1, let second = view.productTypeL2,
                      CategoryCodes(levels: [first, second]) == codes,
                      let candidate = Candidate(view),
                      (candidate.languageCode == "en") == english,
                      validIDs.contains(ProductIDNormalizer.normalize(candidate.offerId).productID) else {
                    throw CatalogError.unexpectedProduct
                }
                candidates[candidate.resourceID] = candidate
            }
            token = page.nextPageToken.flatMap { $0.isEmpty ? nil : $0 }
            if let token, !seenTokens.insert(token).inserted { throw CatalogError.repeatedPageToken }
        } while token != nil
        return candidates.values.sorted { $0.resourceID < $1.resourceID }
    }

    private static func streamDetails(
        _ candidates: [Candidate], read: @escaping @Sendable (Candidate) async throws -> MerchantItemRecord?,
        onProgress: (Int) async -> Void, commit: ([MerchantItemRecord]) async throws -> Void
    ) async throws -> Summary {
        try await withThrowingTaskGroup(of: MerchantItemRecord?.self) { group in
            var pending = candidates.makeIterator()
            for _ in 0..<min(16, candidates.count) {
                guard let candidate = pending.next() else { break }
                group.addTask { try await read(candidate) }
            }

            var summary = Summary()
            var buffer: [MerchantItemRecord] = []
            var downloaded = 0
            let clock = ContinuousClock()
            var lastProgress = clock.now
            await onProgress(0)

            while let result = try await group.next() {
                try Task.checkCancellation()
                if let candidate = pending.next() {
                    group.addTask { try await read(candidate) }
                }
                downloaded += 1
                if let result { buffer.append(result) } else { summary.skipped += 1 }
                let threshold = summary.batchCount == 0 ? 32 : 160
                if buffer.count >= threshold || (downloaded == candidates.count && !buffer.isEmpty) {
                    try await commit(buffer)
                    summary.skuCount += buffer.count
                    summary.productIDs.formUnion(buffer.map(\.productId))
                    summary.batchCount += 1
                    buffer.removeAll(keepingCapacity: true)
                }
                if clock.now - lastProgress >= .milliseconds(300) || downloaded == candidates.count {
                    await onProgress(downloaded)
                    lastProgress = clock.now
                }
            }
            return summary
        }
    }

    private static func mappedItem(
        _ product: Product, candidate: Candidate, codes: CategoryCodes, targets: [String: String]
    ) -> MerchantItemRecord? {
        guard product.offerId == candidate.offerId, product.contentLanguage == candidate.languageCode,
              product.feedLabel == candidate.feedLabel, let attributes = product.productAttributes,
              (attributes.productTypes ?? []).contains(where: {
                  CategoryCodes(levels: $0.components(separatedBy: ProductCategoryPath.selfBuiltLevelSeparator)) == codes
              }), let mpn = clean(attributes.mpn)?.uppercased(),
              let productID = targets[mpn], ProductIDNormalizer.normalize(product.offerId).productID == productID else {
            return nil
        }
        return MerchantItemRecord(
            importId: "gmc-sync", itemId: product.offerId, productId: productID,
            variantId: product.offerId.split(separator: "_").dropFirst().first.map(String.init),
            title: clean(attributes.title) ?? clean(attributes.structuredTitle?.content),
            canonicalLink: clean(attributes.canonicalLink) ?? clean(attributes.link), imageUrl: clean(attributes.imageLink),
            customLabel0: clean(attributes.customLabel0), customLabel1: clean(attributes.customLabel1),
            customLabel2: clean(attributes.customLabel2), customLabel3: clean(attributes.customLabel3),
            customLabel4: clean(attributes.customLabel4)
        )
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func literal(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private struct CategoryCodes: Hashable, Sendable {
        let first: String
        let second: String

        init?(levels: [String]) {
            guard levels.count >= 2 else { return nil }
            let codes = levels.prefix(2).map { level -> String? in
                let level = level.trimmingCharacters(in: .whitespacesAndNewlines)
                return level.range(of: #"c[0-9]+_$"#, options: .regularExpression).map { String(level[$0]) }
            }
            guard let first = codes[0], let second = codes[1] else { return nil }
            self.first = first
            self.second = second
        }
    }

    struct Candidate: Sendable {
        let offerId: String
        let languageCode: String
        let feedLabel: String
        let resourceID: String

        init?(_ view: ReportRow.View) {
            guard let id = view.offerId, !id.isEmpty, let language = view.languageCode, !language.isEmpty,
                  let feed = view.feedLabel, !feed.isEmpty else { return nil }
            offerId = id
            languageCode = language
            feedLabel = feed
            let prefix = view.channel == "LOCAL" ? "local~" : ""
            resourceID = prefix + "\(language)~\(feed)~\(id)"
        }

        var requestID: String {
            guard offerId.contains("/") || offerId.contains("~") else { return resourceID }
            return Data(resourceID.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
    }

    private struct ReportRequest: Encodable {
        let query: String
        let pageSize: Int
        let pageToken: String?
    }

    struct ReportPage: Decodable, Sendable {
        let results: [ReportRow]?
        let nextPageToken: String?
    }

    struct ReportRow: Decodable, Sendable {
        let productView: View

        struct View: Decodable, Sendable {
            let offerId: String?
            let languageCode: String?
            let feedLabel: String?
            let channel: String?
            let productTypeL1: String?
            let productTypeL2: String?
        }
    }

    struct Product: Decodable, Sendable {
        let name: String
        let offerId: String
        let contentLanguage: String
        let feedLabel: String
        let productAttributes: Attributes?
    }

    struct Attributes: Decodable, Sendable {
        struct StructuredTitle: Decodable, Sendable { let content: String? }
        let mpn: String?
        let productTypes: [String]?
        let title: String?
        let structuredTitle: StructuredTitle?
        let link: String?
        let canonicalLink: String?
        let imageLink: String?
        let customLabel0: String?
        let customLabel1: String?
        let customLabel2: String?
        let customLabel3: String?
        let customLabel4: String?
    }

    private enum CatalogError: LocalizedError {
        case reportingAccess, repeatedPageToken, unexpectedProduct

        var errorDescription: String? {
            switch self {
            case .reportingAccess: "HTTP 403。Google 拒绝了品类查询，请确认账号有 Merchant Center「效果和洞察」权限。"
            case .repeatedPageToken: "Google 重复返回分页标记，当前批次未完成。"
            case .unexpectedProduct: "Google 返回了不属于当前品类、语言或目标商品范围的记录。"
            }
        }
    }
}
