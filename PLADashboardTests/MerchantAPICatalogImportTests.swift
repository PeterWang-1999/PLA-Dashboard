import Foundation
import Testing
@testable import PLADashboard

@MainActor
struct MerchantAPICatalogImportTests {
    private let costumes = "Toys & Hobbies > Historical & Vintage Costumes"
    private let games = "Toys & Hobbies > Toys & Games"

    @Test
    func importsSecondLevelCategoriesAndEnglishBeforeOtherLanguages() async throws {
        let database = try DatabaseClient.makeInMemoryForTesting()
        try await database.upsertProductLSINBatch(
            [("11705490", "S11705490"), ("456", "S456")], importId: "bi", importedAt: "2026-12-02"
        )
        var batches: [String] = []
        var reportCount = 0
        let summary = try await MerchantAPICatalogImport.run(
            categories: [costumes: ["S11705490": "11705490"], games: ["S456": "456"]],
            spendByProduct: ["456": 300, "11705490": 100],
            search: { query, token in
                reportCount += 1
                if query.contains("LIMIT 20") {
                    let isCostume = query.contains("Historical")
                    #expect(query.contains("product_type_l1 REGEXP_MATCH"))
                    #expect(query.contains("product_type_l2 REGEXP_MATCH"))
                    #expect(query.contains("language_code = 'en'"))
                    return try page(isCostume ? [costumeRow()] : [gameRow()])
                }
                #expect(query.contains("offer_id REGEXP_MATCH"))
                let isCostume = query.contains("c81263_")
                if query.contains("language_code != 'en'") {
                    return try page(isCostume ? [costumeRow(language: "es")] : [])
                }
                if isCostume && token == nil { return try page([], next: "next+/=") }
                return try page(isCostume ? [costumeRow()] : [gameRow()])
            },
            readProduct: { candidate in
                let parts = candidate.offerId.split(separator: "_")
                let isCostume = parts.first == "11705490"
                let attributes: [String: Any] = [
                    "mpn": "S" + (parts.first.map(String.init) ?? ""),
                    "productTypes": [isCostume ? "Translated c76_ > Translated c81263_ > Leaf" : "Toys & Hobbies c76_ > Toys & Games c225_"],
                    "imageLink": "https://example.com/\(candidate.languageCode).jpg",
                    "customLabel0": candidate.languageCode,
                ]
                let payload: [String: Any] = [
                    "name": "accounts/42/products/" + candidate.resourceID, "offerId": candidate.offerId,
                    "contentLanguage": candidate.languageCode, "feedLabel": candidate.feedLabel,
                    "productAttributes": attributes,
                ]
                return try JSONDecoder().decode(MerchantAPICatalogImport.Product.self, from: JSONSerialization.data(withJSONObject: payload))
            },
            onProgress: { _ in },
            importBatch: { batch in
                try await database.applyGMCBatch(batch.items)
                batches.append("\(batch.category):\(batch.language)")
            }
        )

        #expect(reportCount == 7)
        #expect(batches == ["\(games):en", "\(costumes):en", "\(costumes):es"])
        #expect(summary.batchCount == 3)
        #expect(summary.skuCount == 3)
        #expect(summary.skipped == 0)
        let product = try #require(try await database.fetchProducts(ids: ["11705490"]).first)
        #expect(product.imageUrl == "https://example.com/en.jpg")
        #expect(product.customLabel0 == "en")
    }

    @Test
    func productsWithoutGMCPrecedePreviouslyDownloadedProducts() async throws {
        var targetedIDs: [String] = []
        _ = try await MerchantAPICatalogImport.run(
            categories: [costumes: ["S11705490": "11705490"], games: ["S456": "456"]],
            spendByProduct: ["11705490": 900, "456": 10], existingProductIDs: ["11705490"],
            search: { query, _ in
                if query.contains("LIMIT 20") { return try page(query.contains("Historical") ? [costumeRow()] : [gameRow()]) }
                targetedIDs.append(query.contains("(456)") ? "456" : "11705490")
                return try page([])
            },
            readProduct: { _ in Issue.record("No candidate SKU was returned"); return nil },
            onProgress: { _ in },
            importBatch: { _ in Issue.record("Nothing should be imported") }
        )
        #expect(targetedIDs == ["456", "456", "11705490", "11705490"])
    }

    @Test
    func simultaneousUnauthorizedRequestsShareOneRefresh() async throws {
        actor RenewalCount {
            var count = 0
            func renew() async throws -> String {
                count += 1
                try await Task.sleep(for: .milliseconds(20))
                return "replacement"
            }
        }
        let counter = RenewalCount()
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let access = MerchantAPIAccess(token: "rejected", session: session) { _ in try await counter.renew() }
        async let first = access.renew(rejected: "rejected")
        async let second = access.renew(rejected: "rejected")
        let tokens = try await [first, second]
        #expect(tokens == ["replacement", "replacement"])
        #expect(try await access.renew(rejected: "rejected") == "replacement")
        #expect(await counter.count == 1)
    }

    @Test
    func streamsDetailWritesInChunks() async throws {
        let rows = (0..<40).map { index in
            var row = costumeRow()
            row["offerId"] = "11705490_\(index)_US_en"
            return row
        }
        var insertedCounts: [Int] = []
        let summary = try await MerchantAPICatalogImport.run(
            categories: [costumes: ["S11705490": "11705490"]],
            search: { query, _ in
                if query.contains("LIMIT 20") { return try page([costumeRow()]) }
                return try page(query.contains("!=") ? [] : rows)
            },
            readProduct: { candidate in
                let body: [String: Any] = [
                    "name": "accounts/42/products/" + candidate.resourceID,
                    "offerId": candidate.offerId, "contentLanguage": "en", "feedLabel": "US",
                    "productAttributes": ["mpn": "S11705490", "productTypes": ["Toys c76_ > Costumes c81263_"]],
                ]
                return try JSONDecoder().decode(MerchantAPICatalogImport.Product.self, from: JSONSerialization.data(withJSONObject: body))
            },
            onProgress: { _ in },
            importBatch: { batch in insertedCounts.append(batch.items.count) }
        )
        #expect(insertedCounts == [32, 8])
        #expect(summary.skuCount == 40)
    }

    @Test
    func doesNotRequestDetailsWhenReportLeavesSelectedScopeOrRepeatsPage() async throws {
        for scenario in ["otherCategory", "repeatToken"] {
            do {
                _ = try await MerchantAPICatalogImport.run(
                    categories: [costumes: ["S11705490": "11705490"]],
                    search: { query, _ in
                        if query.contains("LIMIT 20") { return try page([costumeRow()]) }
                        if scenario == "otherCategory" { return try page([gameRow()]) }
                        return try page([], next: "repeat")
                    },
                    readProduct: { _ in
                        Issue.record("No out-of-scope detail request is allowed")
                        return nil
                    },
                    onProgress: { _ in },
                    importBatch: { _ in Issue.record("The invalid report must not be imported") }
                )
                Issue.record("Expected filtered download to fail for \(scenario)")
            } catch {}
        }
    }

    @Test
    func unresolvedParentPathDoesNotBroadenSearch() async throws {
        let summary = try await MerchantAPICatalogImport.run(
            categories: [games: ["S456": "456"]],
            search: { query, _ in
                #expect(query.contains("LIMIT 20"))
                return try page([costumeRow()])
            },
            readProduct: { _ in Issue.record("Unresolved scope must not request details"); return nil },
            onProgress: { _ in },
            importBatch: { _ in Issue.record("Unresolved scope must not write") }
        )
        #expect(summary.unresolvedCategories == [games])
    }

    private func page(_ rows: [[String: String]], next: String? = nil) throws -> MerchantAPICatalogImport.ReportPage {
        var payload: [String: Any] = ["results": rows.map { ["productView": $0] }]
        if let next { payload["nextPageToken"] = next }
        return try JSONDecoder().decode(MerchantAPICatalogImport.ReportPage.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func costumeRow(language: String = "en") -> [String: String] {
        [
            "offerId": "11705490_00002_US_\(language)", "feedLabel": "US", "languageCode": language,
            "productTypeL1": language == "en" ? "toys & hobbies c76_" : "juguetes c76_",
            "productTypeL2": language == "en" ? "historical & vintage costumes c81263_" : "disfraces c81263_",
        ]
    }

    private func gameRow() -> [String: String] {
        [
            "offerId": "456_001_US_en", "feedLabel": "US", "languageCode": "en",
            "productTypeL1": "toys & hobbies c76_", "productTypeL2": "toys & games c225_",
        ]
    }
}
