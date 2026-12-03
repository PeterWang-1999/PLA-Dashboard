import Foundation
import SafariServices

struct GMCProduct: Sendable {
    let productID: String
    let mpn: String
    var categoryPath: String = ""
}

struct GMCProductTypeBatch: Hashable, Sendable {
    let prefix: String
    let language: String

    func matches(_ productType: String) -> Bool {
        productType.caseInsensitiveCompare(prefix) == .orderedSame ||
            productType.lowercased().hasPrefix(prefix.lowercased() + ProductCategoryPath.selfBuiltLevelSeparator)
    }
}

struct GMCProductTypeSample: Hashable, Sendable {
    let productType: String
    let language: String

    var levels: [String] {
        productType.components(separatedBy: ProductCategoryPath.selfBuiltLevelSeparator)
    }

    var categoryCodes: [String] {
        levels.compactMap { level in
            level.range(of: #"c[0-9]+_$"#, options: .regularExpression).map { String(level[$0]) }
        }
    }

    func batch(depth: Int) -> GMCProductTypeBatch? {
        guard levels.count >= depth, !language.isEmpty,
              levels.prefix(depth).allSatisfy({ $0.range(of: #" c[0-9]+_$"#, options: .regularExpression) != nil })
        else { return nil }
        return GMCProductTypeBatch(
            prefix: levels.prefix(depth).joined(separator: ProductCategoryPath.selfBuiltLevelSeparator),
            language: language
        )
    }
}

enum GMCExportFilter: Sendable {
    case product(GMCProduct)
    case productType(GMCProductTypeBatch, targets: [String: String])

    var label: String {
        switch self {
        case .product(let product): product.mpn
        case .productType(let batch, _): batch.prefix
        }
    }
}

enum GMCProductSyncError: LocalizedError {
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): message
        }
    }
}

struct GMCProductExport: Sendable {
    let sourceURL: URL
    let items: [MerchantItemRecord]
    let productTypes: Set<GMCProductTypeSample>
    private let sourceMetadata: FileMetadata

    struct FileMetadata: Equatable, Sendable {
        let size: Int
        let modified: Date
        let identity: String

        init?(url: URL) {
            let keys: Set<URLResourceKey> = [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey
            ]
            var freshURL = url
            freshURL.removeAllCachedResourceValues()
            guard let values = try? freshURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let size = values.fileSize, size > 0, let modified = values.contentModificationDate,
                  let identity = values.fileResourceIdentifier else { return nil }
            self.size = size
            self.modified = modified
            self.identity = String(describing: identity)
        }
    }

    func removeSourceFile() throws {
        guard FileMetadata(url: sourceURL) == sourceMetadata else {
            throw GMCProductSyncError.unavailable("GMC 文件已变更，应用保留了下载文件。")
        }
        try FileManager.default.removeItem(at: sourceURL)
    }

    static func read(_ url: URL, for product: GMCProduct) async throws -> Self? {
        try await read(url, matching: .product(product))
    }

    static func read(_ url: URL, matching filter: GMCExportFilter) async throws -> Self? {
        guard let metadata = FileMetadata(url: url) else { return nil }
        var columns: MerchantCenterColumnMap?
        var mpnIndex: Int?
        var typeIndex: Int?
        var languageIndex: Int?
        var items: [MerchantItemRecord] = []
        var productTypes = Set<GMCProductTypeSample>()
        var itemIDs = Set<String>()
        var hasVerifiedBatchRows = false
        var matches = true
        try await StreamingDelimitedParser(fileURL: url).forEachEvent { event in
            try Task.checkCancellation()
            guard matches else { return }
            switch event {
            case .header(let rawHeaders):
                let headers = rawHeaders.map(ImportTextEncoding.normalizeHeaderField)
                mpnIndex = headers.firstIndex { $0.caseInsensitiveCompare("MPN") == .orderedSame }
                typeIndex = headers.firstIndex { ["类型", "商品类型", "product type"].contains($0.lowercased()) }
                languageIndex = headers.firstIndex { ["语言", "language", "content language"].contains($0.lowercased()) }
                columns = try? MerchantCenterColumnMap(headers: headers, accountKind: .selfBuilt)
                matches = mpnIndex != nil && columns != nil
                if case .productType = filter { matches = matches && typeIndex != nil && languageIndex != nil }
            case .row(_, let fields):
                guard let columns else { return }
                let rawType = columns.value(at: typeIndex, in: fields)
                let language = columns.value(at: languageIndex, in: fields)?.lowercased()
                let mpn = columns.value(at: mpnIndex, in: fields)?.uppercased()
                let productID: String
                switch filter {
                case .product(let product):
                    guard mpn == product.mpn else {
                        matches = false
                        return
                    }
                    productID = product.productID
                    if let rawType, let language {
                        productTypes.insert(GMCProductTypeSample(productType: rawType, language: language))
                    }
                case .productType(let batch, let targets):
                    guard let rawType, batch.matches(rawType), language != nil else {
                        matches = false
                        return
                    }
                    hasVerifiedBatchRows = true
                    guard let mpn, let target = targets[mpn] else { return }
                    productID = target
                }
                guard let itemID = columns.value(at: columns.itemIdIndex, in: fields),
                      ProductIDNormalizer.normalize(itemID).productID == productID else {
                    matches = false
                    return
                }
                guard itemIDs.insert(itemID).inserted else {
                    if case .product = filter { matches = false }
                    return
                }
                items.append(MerchantItemRecord(
                    importId: "gmc-sync",
                    itemId: itemID,
                    productId: productID,
                    variantId: itemID.split(separator: "_").dropFirst().first.map(String.init),
                    title: columns.value(at: columns.titleIndex, in: fields),
                    canonicalLink: columns.value(at: columns.canonicalLinkIndex, in: fields),
                    imageUrl: columns.value(at: columns.imageURLIndex, in: fields),
                    customLabel0: columns.customLabel(at: 0, in: fields),
                    customLabel1: columns.customLabel(at: 1, in: fields),
                    customLabel2: columns.customLabel(at: 2, in: fields),
                    customLabel3: columns.customLabel(at: 3, in: fields),
                    customLabel4: columns.customLabel(at: 4, in: fields)
                ))
            }
        }
        guard matches, !itemIDs.isEmpty || hasVerifiedBatchRows else { return nil }
        return Self(sourceURL: url, items: items, productTypes: productTypes, sourceMetadata: metadata)
    }
}

@MainActor
struct GMCProductSync {
    static let extensionID = "Peter-Wang.PLADashboard.GMCSafariExtension"

    static func batches(
        for product: GMCProduct,
        samples: Set<GMCProductTypeSample>,
        within selectedPaths: [String]
    ) -> Set<GMCProductTypeBatch> {
        let depth = batchDepth(for: product.categoryPath, within: selectedPaths)
        let expected = product.categoryPath.components(separatedBy: ProductCategoryPath.storageSeparator).prefix(depth)
        let anchors = samples.filter { sample in
            let names = sample.levels.prefix(depth).map(ProductCategoryPath.displayName(fromSelfBuiltSegment:))
            return names.count == expected.count && zip(names, expected).allSatisfy {
                $0.caseInsensitiveCompare($1) == .orderedSame
            }
        }
        let codes = Set(anchors.map { Array($0.categoryCodes.prefix(depth)) })
        return Set(samples.compactMap { sample in
            guard codes.contains(Array(sample.categoryCodes.prefix(depth))) else { return nil }
            return sample.batch(depth: depth)
        })
    }

    static func batchDepth(for productPath: String, within selectedPaths: [String]) -> Int {
        let separator = ProductCategoryPath.storageSeparator
        let path = productPath.lowercased()
        let selectedDepth = selectedPaths.compactMap { selected -> Int? in
            let normalized = selected.lowercased()
            guard path == normalized || path.hasPrefix(normalized + separator) else { return nil }
            return selected.components(separatedBy: separator).count
        }.max() ?? 1
        return min(max(3, selectedDepth), productPath.components(separatedBy: separator).count)
    }

    private struct PendingExport: Encodable {
        let mpn: String?
        let productType: String?
        let expiresAt: Date
    }

    private struct Receipt: Decodable {
        let status: String
        let message: String?
    }

    func export(_ filter: GMCExportFilter, from downloads: URL) async throws -> GMCProductExport? {
        let files = FileManager.default
        guard let group = Bundle.main.object(forInfoDictionaryKey: "GMCAppGroup") as? String,
              let container = files.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw GMCProductSyncError.unavailable("无法访问 GMC 扩展的共享目录。")
        }
        return try await export(filter, from: downloads, queue: container.appendingPathComponent("GMC")) {
            SFSafariApplication.dispatchMessage(
                withName: "gmcExportQueued", toExtensionWithIdentifier: Self.extensionID, userInfo: nil
            ) { _ in }
        }
    }

    func export(
        _ filter: GMCExportFilter,
        from downloads: URL,
        queue: URL,
        notifySafari: () -> Void = {}
    ) async throws -> GMCProductExport? {
        let files = FileManager.default
        let existing = try downloadFiles(in: downloads)
        let id = UUID()
        let job = queue.appendingPathComponent(id.uuidString, isDirectory: true)
        try files.createDirectory(at: job, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: job) }
        try Task.checkCancellation()
        let claimTimeout: TimeInterval = 75
        let expiresAt = Date().addingTimeInterval(claimTimeout)
        let pending: PendingExport
        switch filter {
        case .product(let product):
            pending = PendingExport(mpn: product.mpn, productType: nil, expiresAt: expiresAt)
        case .productType(let batch, _):
            pending = PendingExport(mpn: nil, productType: batch.prefix, expiresAt: expiresAt)
        }
        try JSONEncoder().encode(pending).write(to: job.appendingPathComponent("pending"), options: .atomic)
        notifySafari()

        let clock = ContinuousClock()
        var nextWake = clock.now + .seconds(10)
        var deadline = clock.now + .seconds(claimTimeout)
        let startedURL = job.appendingPathComponent("started")
        var started = false
        let receiptURL = job.appendingPathComponent("receipt.json")
        var acknowledged = false
        var observed: [URL: GMCProductExport.FileMetadata] = [:]
        var rejected: [URL: GMCProductExport.FileMetadata] = [:]
        while clock.now < deadline {
            try Task.checkCancellation()
            if !started, files.fileExists(atPath: startedURL.path) {
                started = true
                deadline = clock.now + .seconds(300)
            }
            if !started, clock.now >= nextWake {
                notifySafari()
                nextWake = clock.now + .seconds(10)
            }
            var exportFailure: String?
            if !acknowledged, let data = try? Data(contentsOf: receiptURL) {
                let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                switch receipt.status {
                case "missing": return nil
                case "ready":
                    acknowledged = true
                    deadline = clock.now + .seconds(65)
                default:
                    exportFailure = receipt.message ?? "Safari 未能导出 GMC 数据。"
                }
            }
            // Safari can finish writing the file even when the extension's reply is lost.
            if started || acknowledged {
                let candidates = try downloadFiles(in: downloads).filter { existing[$0.key] != $0.value }
                var matching: [GMCProductExport] = []
                for (url, info) in candidates where observed[url] == info && rejected[url] != info {
                    if let result = try await GMCProductExport.read(url, matching: filter),
                       GMCProductExport.FileMetadata(url: url) == info {
                        matching.append(result)
                        continue
                    }
                    rejected[url] = info
                }
                guard matching.count <= 1 else {
                    throw GMCProductSyncError.unavailable("找到多份匹配的 GMC 下载文件，已保留文件供核对。")
                }
                if let result = matching.first { return result }
                observed = candidates
                // A file may have appeared in the same poll as a messaging error.
                if candidates.contains(where: { rejected[$0.key] != $0.value }) {
                    exportFailure = nil
                }
            }
            if let exportFailure { throw GMCProductSyncError.unavailable(exportFailure) }
            try await Task.sleep(for: .seconds(1))
        }
        let message: String
        if !rejected.isEmpty {
            message = "检测到新的 TSV，但内容与 \(filter.label) 不匹配。文件已保留。"
        } else if acknowledged {
            message = "Safari 未保存与本次筛选匹配的 TSV。请确认应用授权的文件夹与 Safari 的下载位置一致，并允许 GMC 下载。"
        } else if started {
            message = "Safari 扩展已接收任务，但 GMC 导出超时。请检查 Safari 中的商品页。"
        } else {
            let diagnostic = ["diagnostic", "no-visible-tab"].lazy.compactMap { name in
                try? String(contentsOf: job.appendingPathComponent(name), encoding: .utf8)
            }.first
            message = switch diagnostic {
            case "ambiguousMerchant": "Safari 中打开了多个 GMC 商户的商品页，扩展无法确定要同步哪个商户。"
            case "siteAccessMissing": "Safari 尚未允许扩展访问 merchants.google.com。请在 Safari 的扩展设置中允许此网站。"
            case "productControlsMissing": "Safari 已连接 GMC 商品页，但未检测到商品筛选控件。"
            case "scriptInjectionFailed": "Safari 找到了 GMC 商品页，但无法启动同步脚本。"
            case "scriptInjected", "pagePolling": "Safari 已找到 GMC 商品页，但扩展未能完成任务交接。"
            case let stage? where stage.hasPrefix("noProductTab"):
                "Safari 扩展在领取任务前未检测到可用的 GMC 商品页。"
            default: "Safari 扩展未响应本次同步请求。请检查扩展是否已启用。"
            }
        }
        throw GMCProductSyncError.unavailable(message)
    }

    private func downloadFiles(in folder: URL) throws -> [URL: GMCProductExport.FileMetadata] {
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            )
        } catch {
            throw GMCProductSyncError.unavailable("无法读取 Safari 下载文件夹。请在「设置 → 账户管理」重新选择下载文件夹。")
        }
        return Dictionary(uniqueKeysWithValues: urls.compactMap { url in
            guard url.pathExtension.lowercased() == "tsv",
                  let metadata = GMCProductExport.FileMetadata(url: url) else { return nil }
            return (url, metadata)
        })
    }
}
