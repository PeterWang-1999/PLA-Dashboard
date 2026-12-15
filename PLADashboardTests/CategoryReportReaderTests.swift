import Foundation
import XCTest
@testable import PLADashboard

final class CategoryReportReaderTests: XCTestCase {
    func testChannelContributionFromDownloadedCSVAtBothCategoryLevels() async throws {
        let csv = """
        日期,国家,二级品类,三级品类,cost,日均cost,bi_roi,sales_total,orders_total,渠道边贡
        2026-W49,Total,Toys,Total,500,100,1.2,800,20,"-1,234.50"
        2026-W49,Total,Toys,Puzzles,250,50,1.2,400,10,0
        2026-W49,Total,Toys,Games,100,20,1.1,170,5,
        2026-W49,Total,Total,Shared,150,30,1.1,230,5,140
        2026-W49,US,Toys,Shared,100,20,1.2,150,4,-20
        2026-W49,CA,Toys,Shared,25,5,1.1,35,1,10
        2026-W49,US,Costumes,Shared,25,5,1.1,45,1,150
        """
        let rows = try await read(csv)
        XCTAssertEqual(rows.first { $0.parent == "Toys" && $0.child == "Total" }?.contribution, -1_234.50)
        XCTAssertEqual(rows.first { $0.parent == "Toys" && $0.child == "Puzzles" }?.contribution, 0)
        XCTAssertNil(rows.first { $0.parent == "Toys" && $0.child == "Games" }?.contribution)
        XCTAssertEqual(rows.first { $0.parent == "Toys" && $0.child == "Shared" }?.contribution, -10)
        XCTAssertEqual(rows.first { $0.parent == "Costumes" && $0.child == "Shared" }?.contribution, 150)
    }

    func testOlderReportWithoutChannelContributionStillLoads() async throws {
        let rows = try await read("""
        日期,国家,二级品类,三级品类,cost,日均cost,bi_roi,sales_total,orders_total
        2026-W49,Total,Toys,Puzzles,100,20,1.1,170,5
        """)
        XCTAssertEqual(rows.first?.dailySpend, 20)
        XCTAssertNil(rows.first?.contribution)
    }

    func testImportedChannelReportRemainsReadableAfterRemovingSource() async throws {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("csv")
        let archive = CategoryReportArchive.url(for: source)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: archive)
        }
        let csv = """
        日期,国家,二级品类,三级品类,cost,日均cost,bi_roi,sales_total,orders_total
        2026-W49,Total,Toys,Puzzles,100,20,1.1,170,5
        """
        try Data(csv.utf8).write(to: source)
        try await CategoryReportArchive.importReport(.channelAnalysis, from: source)
        try FileManager.default.removeItem(at: source)

        let rows = try XCTUnwrap(CategoryReportArchive.read([CategoryWeek].self, for: source))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.dailySpend, 20)
    }

    func testCountryArchiveRoundTrip() async throws {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("csv")
        let archive = CategoryReportArchive.url(for: source)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: archive)
        }
        let csv = """
        日期,国家,二级品类,三级品类,cost,日均cost,bi_roi,sales_total,orders_total
        2026-W49,Total,Total,Total,101,20,1,100,5
        2026-W49,Total,Toys,Games,61,12,1,60,3
        2026-W49, us ,Total,Total,100,20,1,100,5
        2026-W49,US,Toys,Total,100,20,1,100,5
        2026-W49,US,Toys,Games,60,12,1,60,3
        2026-W49,US,Toys,Puzzles,40,8,NaN,40,2
        2026-W49,US,Total,Games,60,12,1,60,3
        2026-W49,,Toys,Puzzles,40,8,1,40,2
        Total,US,Total,Total,100,20,1,100,5
        """
        try Data(csv.utf8).write(to: source)
        try await CategoryReportArchive.importReport(.channelAnalysis, from: source)
        try FileManager.default.removeItem(at: source)
        let decoded = try XCTUnwrap(CategoryReportArchive.readArchive([CategoryWeek].self, for: source))
        XCTAssertNil(decoded.byCountry["US"]?.last?.roi)
        XCTAssertEqual(decoded.version, 2)
        XCTAssertEqual(decoded.all.first?.spend, 101)
        XCTAssertEqual(Array(decoded.byCountry.keys), ["US"])
        XCTAssertEqual(decoded.byCountry["US"]?.compactMap(\.spend), [100, 100, 60, 40])

        try JSONEncoder().encode(decoded.all).write(to: archive)
        let legacy = try XCTUnwrap(CategoryReportArchive.readArchive([CategoryWeek].self, for: source))
        XCTAssertTrue(legacy.byCountry.isEmpty)
        XCTAssertEqual(legacy.all.first?.spend, 101)

        try Data(#"{"version":3,"all":[],"byCountry":{}}"#.utf8).write(to: archive)
        XCTAssertThrowsError(try CategoryReportArchive.readArchive([CategoryWeek].self, for: source))
    }

    func testCountryAdTotalsAndLegacyArchive() throws {
        let header = ["日期", "CMS2", "CMS3", "Market Cost", "Clicks", "Conversions", "Conversion Value"]
        let row = ["2026-W49", "Toys", "Games", "2", "1", "1", "10"]
        var ads = CategoryAdReader.Accumulator()
        try ads.consume(.header(header + ["国家"]))
        try ads.consume(.row(rowNumber: 2, fields: row + [" us "]))
        try ads.consume(.row(rowNumber: 3, fields: ["2026-W49", "Toys", "Games", "3", "2", "1", "12", "CA"]))
        let key = ["202649", "Toys", "Games"]
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = CategoryReportArchive.url(for: source)
        defer { try? FileManager.default.removeItem(at: archive) }
        try JSONEncoder().encode(ads.archive).write(to: archive)
        let decoded = try XCTUnwrap(CategoryReportArchive.readArchive([[String]: CategoryAdTotals].self, for: source))
        for path in [key, ["202649", "Toys", "Total"], ["202649", "Total", "Total"]] {
            XCTAssertEqual(decoded.all[path]?.cost, 5)
            XCTAssertEqual(decoded.byCountry["US"]?[path]?.cost, 2)
            XCTAssertEqual(decoded.byCountry["CA"]?[path]?.cost, 3)
        }

        var global = CategoryAdReader.Accumulator()
        try global.consume(.header(header))
        try global.consume(.row(rowNumber: 2, fields: row))
        XCTAssertTrue(global.archive.byCountry.isEmpty)
        XCTAssertEqual(global.archive.all[key]?.cost, 2)
        try JSONEncoder().encode(global.archive.all).write(to: archive)
        let legacy = try XCTUnwrap(CategoryReportArchive.readArchive([[String]: CategoryAdTotals].self, for: source))
        XCTAssertTrue(legacy.byCountry.isEmpty)
        XCTAssertEqual(legacy.all[key]?.cost, 2)
    }

    private func read(_ csv: String) async throws -> [CategoryWeek] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("csv")
        try Data(csv.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await CategoryReportReader().read(url)
    }
}
