import XCTest
@testable import PLADashboard

final class WeeklyReportLoaderTests: XCTestCase {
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
