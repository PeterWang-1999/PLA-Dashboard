import XCTest
@testable import PLADashboard

final class WeeklyCountryIndexTests: XCTestCase {
    private func row(_ child: String, parent: String = "Dance", week: String = "202650",
                     spend: Double? = 75, daily: Double? = nil, roi: Double? = 1,
                     sales: Double? = 20) -> CategoryWeek {
        CategoryWeek(week: week, parent: parent, child: child, spend: spend, dailySpend: daily,
                     roi: roi, sales: sales, orders: 1, contribution: -2)
    }

    func testWeightedParent() throws {
        let global = row("Total", parent: "Total", spend: 300, daily: 150)
        let leaves = [row("A"), row("B", spend: 25, roi: 2), row("A", parent: "Other", spend: 40)]
        let direct = row("Total", spend: 101, daily: 49, roi: 1.27)
        let index = try WeeklyCountryIndex(channel: .init(all: [global], byCountry: [
            "US": leaves, "CA": leaves + [direct], "GB": [row("A", week: "202649")]
        ]))
        let rows = index.rows(forWeek: "202650", category: ["Dance", "Total"])
        let parent = try XCTUnwrap(rows["US"])
        XCTAssertEqual(parent.spend, 100)
        XCTAssertEqual(parent.dailySpend, 50)
        XCTAssertEqual(try XCTUnwrap(parent.roi), 1.25, accuracy: 0.0001)
        XCTAssertEqual(index.rows(forWeek: "202650", category: ["Dance", "A"])["US"]?.dailySpend, 37.5)
        XCTAssertNil(index.rows(forWeek: "202649", category: ["Dance", "A"])["GB"]?.dailySpend)
        XCTAssertEqual(parent.orders, 2)
        XCTAssertEqual(parent.sales, 40)
        XCTAssertEqual(parent.contribution, -4)
        XCTAssertTrue(index.isEstimated(parent, in: "US"))
        XCTAssertEqual(rows["CA"]?.roi, 1.27)
        XCTAssertEqual(rows["CA"]?.dailySpend, 49)
        XCTAssertFalse(index.isEstimated(direct, in: "CA"))
        XCTAssertEqual(index.rows(forWeek: "202650", category: ["Other", "A"])["US"]?.spend, 40)
        XCTAssertEqual(index.snapshot(for: "US").daysByWeek["202650"], 2)
        XCTAssertEqual(index.snapshot(for: nil).rowsByWeek["202650"]?.first?.spend, 300)
        XCTAssertTrue(index.snapshot(for: "XX").rowsByWeek.isEmpty)
        XCTAssertEqual(index.countryCodes, ["CA", "GB", "US"])
        XCTAssertEqual(index.countries(forWeek: "202650"), ["CA", "US"])
        XCTAssertTrue(index.rows(forWeek: "202650", category: ["Total", "Total"]).isEmpty)
    }

    func testIncompleteAndZeroWeights() throws {
        func subtotal(_ leaves: [CategoryWeek]) throws -> CategoryWeek {
            let index = try WeeklyCountryIndex(channel: .init(all: [], byCountry: ["US": leaves]))
            return try XCTUnwrap(index.rows(forWeek: "202650", category: ["Dance", "Total"])["US"])
        }
        XCTAssertNil(try subtotal([row("A", spend: 0)]).roi)
        XCTAssertNil(try subtotal([row("A"), row("B", roi: nil)]).roi)
        XCTAssertNil(try subtotal([row("A"), row("B", spend: -1)]).roi)
        let missing = try subtotal([row("A"), row("B", spend: nil)])
        XCTAssertNil(missing.spend)
        XCTAssertNil(missing.roi)
        let zero = try subtotal([row("A"), row("B", spend: 0, roi: nil, sales: nil)])
        XCTAssertNil(zero.sales)
        XCTAssertEqual(zero.roi, 1)
    }

    func testDuplicatePathRejected() {
        XCTAssertThrowsError(try WeeklyCountryIndex(channel: .init(all: [], byCountry: ["US": [row("A"), row("A")]])))
    }
}
