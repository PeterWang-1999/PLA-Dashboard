import Foundation
import Testing
@testable import PLADashboard

struct WeeklyCountrySummaryTests {
    @Test func importedSubtotalReplacesOnlyItsCountryAndCategory() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let detail = folder.appendingPathComponent("detail.csv")
        let summary = folder.appendingPathComponent("summary.csv")
        try """
        日期,国家,二级品类,三级品类,Cost,SALES_TOTAL,BI_ROI,ORDERS_TOTAL,渠道边贡
        202651,Total,Carnival Costumes,Accessories,99,354,1.8875,6,81
        202651,DE,Carnival Costumes,Accessories,99,354,1.8875,6,81
        202651,FR,Carnival Costumes,Accessories,20,32,0.9,2,-2
        """.write(to: detail, atomically: true, encoding: .utf8)
        try """
        日期,国家,二级品类,Cost,SALES_TOTAL,BI_ROI,ORDERS_TOTAL,渠道边贡
        202651,DE,Carnival Costumes,99,354,1.8681,6,81
        """.write(to: summary, atomically: true, encoding: .utf8)

        let loader = WeeklyReportLoader()
        let category = ["Carnival Costumes", "Total"]
        let fallback = try await loader.index(from: detail)
        let estimated = try #require(fallback.rows(forWeek: "202651", category: category)["DE"])
        #expect(abs(try #require(estimated.roi) - 1.8875) < 0.000001)
        #expect(fallback.isEstimated(estimated, in: "DE"))

        try await CategoryReportArchive.importReport(.channelAnalysis, from: summary, countrySummary: true)
        try FileManager.default.removeItem(at: summary)
        let index = try await loader.index(from: detail, countrySummary: summary)
        let exact = try #require(index.rows(forWeek: "202651", category: category)["DE"])
        #expect(exact.roi == 1.8681)
        #expect(exact.spend == 99 && exact.sales == 354 && exact.orders == 6 && exact.contribution == 81)
        #expect(!index.isEstimated(exact, in: "DE"))
        let unmatched = try #require(index.rows(forWeek: "202651", category: category)["FR"])
        #expect(index.isEstimated(unmatched, in: "FR"))
        #expect(index.rows(forWeek: "202651", category: ["Carnival Costumes", "Accessories"])["DE"]?.roi == 1.8875)
        #expect(index.snapshot(for: nil).rowsByWeek == fallback.snapshot(for: nil).rowsByWeek)
    }
}
