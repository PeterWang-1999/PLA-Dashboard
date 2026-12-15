import XCTest
@testable import PLADashboard

final class WeeklyReportLoaderTests: XCTestCase {
    func testBatchBecomesReadyOnlyWhenAllAdsComplete() {
        var batch = BIDownloadRun.batch(origin: .scheduled, filters: BIFilters(), createdAt: Date())
        let channel = batch.removeFirst()
        let waiting = WeeklyAdvertising.readyRuns(for: channel, in: batch)
        XCTAssertTrue(waiting.isEmpty)
        batch[0].status = .generating
        XCTAssertTrue(WeeklyAdvertising.readyRuns(for: channel, in: batch).isEmpty)
        batch[0].status = .completed
        XCTAssertEqual(WeeklyAdvertising.readyRuns(for: channel, in: batch).map(\.id), [batch[0].id])
        let unrelated = BIDownloadRun.batch(origin: .scheduled, filters: BIFilters(),
                                           createdAt: channel.submittedAt.addingTimeInterval(1))
        XCTAssertTrue(WeeklyAdvertising.readyRuns(for: unrelated[0], in: batch).isEmpty)
    }

    func testCountryAdsNeverFallBackToGlobalOrPartialTotals() {
        let key = ["202650", "Dance", "Skating"]
        let totals = [key: CategoryAdTotals(cost: 100)]
        var result = WeeklyAdvertising()
        result.merge(.init(all: totals, byCountry: ["US": totals]))
        XCTAssertEqual(result.totals(for: "US")[key]?.cost, 100)
        XCTAssertNil(result.totals(for: "GB")[key])
        result.merge(.init(all: totals, byCountry: [:]))
        XCTAssertEqual(result.totals(for: nil)[key]?.cost, 200)
        XCTAssertNil(result.totals(for: "US")[key])
    }
}
