import XCTest
@testable import PLADashboard

final class WeeklySelectionTests: XCTestCase {
    private func row(_ week: String, _ child: String) -> CategoryWeek {
        CategoryWeek(week: week, parent: "Dance", child: child, spend: 25, dailySpend: 5,
                     roi: 1, sales: 45, orders: 1, contribution: -3)
    }

    func testOrderIndependentSelection() {
        var countryFirst = WeeklySelection()
        countryFirst.select(.country("US"))
        countryFirst.select(.category("Dance", "Skating"))
        var categoryFirst = WeeklySelection()
        categoryFirst.select(.category("Dance", "Skating"))
        categoryFirst.select(.country("US"))
        XCTAssertEqual(countryFirst, categoryFirst)
        XCTAssertEqual(countryFirst.category, ["Dance", "Skating"])
        XCTAssertEqual(countryFirst.countryCode, "US")
        countryFirst.select(.country("US"))
        XCTAssertNil(countryFirst.countryCode)
        XCTAssertEqual(countryFirst.category, ["Dance", "Skating"])
        categoryFirst.select(.category("Sport", "Total"))
        XCTAssertEqual(categoryFirst.category, ["Sport", "Total"])
        XCTAssertEqual(categoryFirst.countryCode, "US")
    }

    func testEmptyIntersectionAndDelayedAdsPreserveFilters() throws {
        let leaf = row("202650", "Skating")
        let other = row("202650", "Other")
        let index = try WeeklyCountryIndex(channel: .init(all: [leaf, other], byCountry: ["US": [other], "CA": [leaf]]))
        let initial = WeeklySelection(week: leaf.week, category: ["Dance", "Skating"], countryCode: "US")
        var selection = initial
        selection.reconcile(with: index)
        XCTAssertEqual(selection, initial)
        let empty = index.trend(for: selection)
        XCTAssertEqual(empty.map(\.week), ["202650"])
        XCTAssertNil(empty.first?.spend)
        var ads = WeeklyAdvertising()
        ads.merge(.init(all: [other.id: CategoryAdTotals(cost: 90)], byCountry: [:]))
        XCTAssertTrue(ads.totals(for: selection.countryCode).isEmpty)
        ads = WeeklyAdvertising()
        ads.merge(.init(all: [:], byCountry: ["US": [other.id: CategoryAdTotals(cost: 12)]]))
        selection.reconcile(with: index)
        XCTAssertEqual(selection, initial)
        XCTAssertEqual(ads.totals(for: selection.countryCode)[other.id]?.cost, 12)
        XCTAssertNil(ads.totals(for: selection.countryCode)[leaf.id])
    }

    func testNewBatchRemovesInvalidFiltersAndExpiredWeek() throws {
        let rows = (46...50).map { row("2026\($0)", "Other") }
        let index = try WeeklyCountryIndex(channel: .init(all: rows, byCountry: ["CA": rows]))
        var selection = WeeklySelection(week: "202646", category: ["Dance", "Skating"], countryCode: "US")
        selection.reconcile(with: index)
        XCTAssertNil(selection.week)
        XCTAssertNil(selection.countryCode)
        XCTAssertEqual(selection.category, ["Dance", "Total"])
        selection.reconcile(with: WeeklyCountryIndex())
        XCTAssertEqual(selection, WeeklySelection())
    }

    func testMissingChangeSortsLastInBothDirections() {
        typealias Detail = WeeklyCountryDetailRow
        let value = row("202650", "Skating")
        let items = [nil, 0.2, -0.1].enumerated().map { i, change in
            Detail(id: String(i), name: String(i), row: value, estimated: false, change: change)
        }
        XCTAssertEqual(items.sorted(using: Detail.Comparator(column: .change)).map(\.id), ["2", "1", "0"])
        let descending = Detail.Comparator(column: .change, order: .reverse)
        XCTAssertEqual(items.sorted(using: descending).map(\.id), ["1", "2", "0"])
    }

    func testMissingReportWeekSplitsTrend() {
        XCTAssertEqual(WeeklySelection.trendSegments(for: ["202648", "202650", "202651"]), [0, 1, 1])
        XCTAssertEqual(WeeklySelection.trendSegments(for: ["202653", "202701"]), [0, 0])
    }

    func testSpendChange() {
        XCTAssertEqual(WeeklyCountryDetailRow.change(30, from: 20), 0.5)
        XCTAssertEqual(WeeklyCountryDetailRow.change(0, from: 20), -1)
        XCTAssertNil(WeeklyCountryDetailRow.change(30, from: 0))
        XCTAssertNil(WeeklyCountryDetailRow.change(nil, from: 20))
        XCTAssertNil(WeeklyCountryDetailRow.change(30, from: nil))
    }
}
