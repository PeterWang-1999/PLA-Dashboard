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

        let rows = try JSONDecoder().decode([CategoryWeek].self, from: Data(contentsOf: archive))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.dailySpend, 20)
    }

    private func read(_ csv: String) async throws -> [CategoryWeek] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("csv")
        try Data(csv.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await CategoryReportReader().read(url)
    }
}
