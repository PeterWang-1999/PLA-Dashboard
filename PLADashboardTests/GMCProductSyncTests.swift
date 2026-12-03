import Foundation
import Testing
@testable import PLADashboard

struct GMCProductSyncTests {
    @Test @MainActor
    func importsNewDownloadWhenSafariReplyIsMissing() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let downloads = root.appendingPathComponent("Downloads")
        let queue = root.appendingPathComponent("Queue")
        try files.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        let product = GMCProduct(productID: "123", mpn: "S123")
        let tsv = "标题\t序号\tMPN\t链接\t图片链接\nSample\t123_001_US_en\tS123\thttps://example.com\thttps://example.com/image.jpg"
        let stale = downloads.appendingPathComponent("existing.tsv")
        let fresh = downloads.appendingPathComponent("new.tsv")
        try tsv.write(to: stale, atomically: true, encoding: .utf8)

        let exportTask = Task { try await GMCProductSync().export(.product(product), from: downloads, queue: queue) }
        defer { exportTask.cancel() }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        var pendingJob: URL?
        while pendingJob == nil, clock.now < deadline {
            let jobs = (try? files.contentsOfDirectory(at: queue, includingPropertiesForKeys: nil)) ?? []
            pendingJob = jobs.first { files.fileExists(atPath: $0.appendingPathComponent("pending").path) }
            if pendingJob == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let job = try #require(pendingJob)
        try Data().write(to: job.appendingPathComponent("started"))
        try tsv.write(to: fresh, atomically: true, encoding: .utf8)
        let export = try #require(try await exportTask.value)
        #expect(export.sourceURL.lastPathComponent == "new.tsv")
        #expect(export.items.map(\.itemId) == ["123_001_US_en"])
        #expect(files.fileExists(atPath: stale.path))
    }

    @Test
    func ranksSelectedCategoryProductsByDashboardSpend() async throws {
        let database = try DatabaseClient.makeInMemoryForTesting()
        try await database.upsertProductLSINBatch(
            [("123", "S123"), ("456", "S456"), ("789", "S789")],
            importId: "bi",
            importedAt: "2026-11-13"
        )
        let job = ImportJobRecord(
            id: "bi", sourceKind: ImportSourceKind.plaDeliveryDetail.rawValue, fileName: "fixture",
            importedAt: "2026-11-13", status: ImportJobStatus.succeeded.rawValue,
            totalRows: 3, validRows: 3, invalidRows: 0, warningRows: 0, schemaVersion: 1
        )
        try await database.createImportJob(job)
        try await database.finishProductDetailImport(
            job, firstListedDates: [], categories: [
                ("123", PlaProductCategory(path: "Toys & Hobbies > Toys & Games > Puzzles", cms3: "Puzzles")),
                ("456", PlaProductCategory(path: "Toys & Hobbies > Toys & Games", cms3: nil)),
                ("789", PlaProductCategory(path: "Toys & Hobbies > Toys & Games Accessories", cms3: nil))
            ],
            productTags: [:], replacingExisting: false
        )
        let rows = [("123", 15_000_000), ("456", 35_000_000), ("789", 75_000_000)].map { id, cost in
            AdsProductDailyRecord(
                date: "2026-11-12", itemId: id, productId: id, variantId: nil,
                campaign: "", currencyCode: "USD", costMicros: cost,
                impressions: 0, clicks: 0, conversions: 0, conversionValueCents: 0, importId: "bi"
            )
        }
        try await database.insertAdsProductDailyBatch(rows)
        try await database.rebuildProductWeeklyMetrics()

        let ranked = try await database.gmcProductsBySpend(categoryPaths: ["Toys & Hobbies > Toys & Games"])
        #expect(ranked.map(\.mpn) == ["S456", "S123"])
    }

    @Test @MainActor
    func mapsLocalizedTypesByCategoryCodesAtTheCorrectDepth() throws {
        let product = GMCProduct(
            productID: "123", mpn: "S123", categoryPath: "Toys & Hobbies > Toys & Games > Puzzles > Wooden Puzzles"
        )
        let english = GMCProductTypeSample(
            productType: "Toys & Hobbies c76_ > Toys & Games c225_ > Puzzles c123_ > Wooden Puzzles c555_", language: "en"
        )
        let spanish = GMCProductTypeSample(
            productType: "Juguetes c76_ > Juegos c225_ > Rompecabezas c123_ > Madera c555_", language: "es"
        )
        let unrelated = GMCProductTypeSample(
            productType: "Juguetes c76_ > Juegos c225_ > Otro c456_", language: "es"
        )
        let batches = GMCProductSync.batches(
            for: product, samples: [english, spanish, unrelated], within: ["Toys & Hobbies > Toys & Games"]
        )
        #expect(batches == [
            GMCProductTypeBatch(prefix: "Toys & Hobbies c76_ > Toys & Games c225_ > Puzzles c123_", language: "en"),
            GMCProductTypeBatch(prefix: "Juguetes c76_ > Juegos c225_ > Rompecabezas c123_", language: "es"),
        ])
    }

    @Test
    func mergesBatchesAndKeepsOnlyMatchedDashboardProducts() async throws {
        let database = try DatabaseClient.makeInMemoryForTesting()
        try await database.upsertProductLSINBatch(
            [("123", "S123"), ("456", "S456")], importId: "bi", importedAt: "2026-11-13"
        )
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tsv")
        defer { try? FileManager.default.removeItem(at: file) }
        let prefix = "Toys & Hobbies c76_ > Toys & Games c225_ > Puzzles c123_"
        let targets = ["S123": "123"]
        let header = "title\tid\tmpn\tlink\timage link\tcustom label 0\tproduct type\tlanguage"
        let en = "English\t123_001_US_en\tS123\thttps://example.com\thttps://example.com/en.jpg\ten\t\(prefix)\ten"
        let unrelated = "Other\t456_001_US_en\tS456\thttps://example.com\thttps://example.com/other.jpg\tother\t\(prefix)\ten"
        try [header, en, unrelated].joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let firstFilter = GMCExportFilter.productType(GMCProductTypeBatch(prefix: prefix, language: "en"), targets: targets)
        let first = try #require(try await GMCProductExport.read(file, matching: firstFilter))
        #expect(first.items.map(\.itemId) == ["123_001_US_en"])
        try await database.applyGMCBatch(first.items)
        try first.removeSourceFile()

        let esPrefix = "Juguetes c76_ > Juegos c225_ > Rompecabezas c123_"
        let es = "Español\t123_001_US_es\tS123\thttps://example.com\thttps://example.com/es.jpg\tes\t\(esPrefix)\tes"
        try [header, es].joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        #expect(try await GMCProductExport.read(file, matching: firstFilter) == nil)
        let secondFilter = GMCExportFilter.productType(GMCProductTypeBatch(prefix: esPrefix, language: "es"), targets: targets)
        let second = try #require(try await GMCProductExport.read(file, matching: secondFilter))
        try await database.applyGMCBatch(second.items)
        try second.removeSourceFile()

        let product = try #require(try await database.fetchProducts(ids: ["123"]).first)
        #expect(product.imageUrl == "https://example.com/en.jpg")
        #expect(product.customLabel0 == "en")
        #expect(!product.missingInGmc)
        #expect(try await database.fetchDistinctProductIds(importId: "gmc-sync") == ["123"])
    }

    @Test
    func importsMultilingualSKUsAndRefreshesProductWithoutAffectingOtherProducts() async throws {
        let database = try DatabaseClient.makeInMemoryForTesting()
        try await database.upsertProductLSINBatch([("123", "S123"), ("456", "S456")], importId: "bi", importedAt: "2026-11-13")
        let product = GMCProduct(productID: "123", mpn: "S123")
        let other = GMCProduct(productID: "456", mpn: "S456")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tsv")
        defer { try? FileManager.default.removeItem(at: file) }

        let header = "\u{FEFF}标题\t序号\tMPN\t链接\t图片链接\t自定义标签 0"
        let es = "Español\t123_001_US_es\tS123\thttps://example.com/es\thttps://example.com/es.jpg\tes"
        let en = "English\t123_001_US_en\tS123\thttps://example.com/en\thttps://example.com/en.jpg\ten"
        try [header, es, en].joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let export = try #require(try await GMCProductExport.read(file, for: product))
        #expect(export.items.count == 2)
        #expect(try await GMCProductExport.read(file, for: other) == nil)

        try await database.applyGMCExport(export.items, for: product)
        try export.removeSourceFile()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let row = try #require(try await database.fetchProducts(ids: ["123"]).first)
        #expect(row.imageUrl == "https://example.com/en.jpg")
        #expect(row.customLabel0 == "en")
        #expect(!row.missingInGmc)
        #expect(try await database.fetchDistinctProductIds(importId: "gmc-sync") == ["123"])

        try await database.applyGMCExport([], for: product)
        let missing = try #require(try await database.fetchProducts(ids: ["123"]).first)
        #expect(missing.missingInGmc)
        #expect(missing.imageUrl == nil)
        #expect(missing.customLabel0 == nil)
        #expect(try await database.fetchDistinctProductIds(importId: "gmc-sync").isEmpty)
        #expect(try await database.fetchProducts(ids: ["456"]).first?.lsin == "S456")
    }
}
