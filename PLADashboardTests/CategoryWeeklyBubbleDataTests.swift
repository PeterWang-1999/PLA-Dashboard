import XCTest
@testable import PLADashboard

final class CategoryWeeklyBubbleDataTests: XCTestCase {
    func testCountryPairing() throws {
        func data(usHistory: [CategoryWeek]) throws -> CategoryWeeklyBubbleData {
            let index = try WeeklyCountryIndex(channel: .init(
                all: [row("202651", roi: 1.25)],
                byCountry: [
                    "US": usHistory + [row("202651")],
                    "CA": [row("202650", spend: 20), row("202651")]
                ]
            ))
            return CategoryWeeklyBubbleData(week: "202651", category: ["Toys", "Puzzles"], index: index)
        }

        let complete = try data(usHistory: [row("202650", spend: 10)])
        XCTAssertEqual(complete.automaticBaseline, 1.25)
        XCTAssertEqual(complete.points.first { $0.id == .country("US") }?.previous?.dailySpend, 10)
        XCTAssertEqual(complete.points.first { $0.id == .country("CA") }?.previous?.dailySpend, 20)
        let gap = try data(usHistory: [row("202649", spend: 30)])
        let point = try XCTUnwrap(gap.points.first { $0.id == .country("US") })
        XCTAssertNil(point.previous)
        XCTAssertEqual(gap.points.first { $0.id == .country("CA") }?.previous?.dailySpend, 20)
    }

    func testEstimatedParentInBothDimensions() throws {
        let total = CategoryWeek(week: "202651", parent: "Total", child: "Total", spend: 700,
                                 dailySpend: 100, roi: 1, sales: nil, orders: nil, contribution: nil)
        let leaf = CategoryWeek(week: "202651", parent: "Toys", child: "Puzzles", spend: 70,
                                dailySpend: 10, roi: 1.25, sales: 140, orders: nil, contribution: nil)
        let index = try WeeklyCountryIndex(channel: .init(all: [total], byCountry: ["US": [leaf]]))
        let countries = CategoryWeeklyBubbleData(week: "202651", category: ["Toys", "Total"], index: index)
        let country = try XCTUnwrap(countries.points.first)
        XCTAssertTrue(country.isEstimated)
        XCTAssertEqual(country.current.dailySales, 20)

        let snapshot = index.snapshot(for: "US")
        let categories = CategoryWeeklyBubbleData(week: "202651", parent: nil, rowsByWeek: snapshot.rowsByWeek,
                                                  daysByWeek: snapshot.daysByWeek,
                                                  isEstimated: { index.isEstimated($0, in: "US") })
        let category = try XCTUnwrap(categories.points.first)
        XCTAssertEqual(category.id, .category("Toys", "Total"))
        XCTAssertTrue(category.isEstimated)
    }

    func testPreviousWeekDoesNotSkipMissingWeeks() {
        XCTAssertEqual(WeekCalendar.previousPLAWeekKey(for: "202701"), "202653")
        XCTAssertEqual(WeekCalendar.previousPLAWeekKey(for: "202602"), "202601")
        XCTAssertNil(WeekCalendar.previousPLAWeekKey(for: "202654"))

        let data = CategoryWeeklyBubbleData(
            week: "202651", parent: "Toys",
            rowsByWeek: ["202649": [row("202649")], "202651": [row("202651")]], daysByWeek: [:]
        )
        XCTAssertEqual(data.previousWeek, "202650")
        XCTAssertEqual(data.points.count, 1)
        XCTAssertNil(data.points.first?.previous)
    }

    func testPairsByFullPathAndUsesEachWeeksCoverage() throws {
        let rows = [
            "202650": [row("202650", parent: "Other", sales: 7000), row("202650", sales: 700)],
            "202651": [row("202651", sales: 600), row("202651", child: "Zero", sales: 0),
                       row("202651", child: "Bad spend", spend: .infinity),
                       row("202651", child: "Bad ROI", roi: .nan),
                       row("202651", child: "Total", roi: 1.12)]
        ]
        let data = CategoryWeeklyBubbleData(week: "202651", parent: "Toys", rowsByWeek: rows,
                                            daysByWeek: ["202651": 3, "202650": 7])
        let matched = try XCTUnwrap(data.points.first)
        XCTAssertEqual(matched.current.dailySales, 200)
        XCTAssertEqual(matched.previous?.dailySales, 100)
        XCTAssertEqual(data.points.count, 2)
        XCTAssertEqual(data.points.last?.current.dailySales, 0)
        XCTAssertEqual(data.automaticBaseline, 1.12)

        let unknownCoverage = CategoryWeeklyBubbleData(week: "202651", parent: "Toys",
                                                        rowsByWeek: rows, daysByWeek: [:])
        XCTAssertNil(unknownCoverage.points.first?.current.dailySales)
    }

    func testAxesUseVisibleWeeksAndKeepExtremeROIAtTheEdge() {
        let data = CategoryWeeklyBubbleData(
            week: "202651", parent: "Toys",
            rowsByWeek: [
                "202649": [row("202649", spend: 90_000, roi: 1.5e13)],
                "202650": [row("202650", spend: 50, roi: 1.1)],
                "202651": [row("202651", spend: 125, roi: 1.3),
                           row("202651", child: "Other", spend: 200, roi: 1.5e13)]
            ], daysByWeek: [:]
        )
        XCTAssertLessThan(data.spendAxis.domain.upperBound, 300)
        XCTAssertTrue(data.spendAxis.domain.contains(50))
        let axis = data.roiAxis(baseline: 1.2)
        XCTAssertLessThan(axis.domain.upperBound, 2)
        XCTAssertTrue(axis.domain.contains(1.2))
        XCTAssertEqual(axis.position(of: 1.5e13), 1.3)
        XCTAssertEqual(data.points.last?.current.roi, 1.5e13)
    }

    private func row(_ week: String, parent: String = "Toys", child: String = "Puzzles",
                     spend: Double = 125, roi: Double = 1.3, sales: Double = 500) -> CategoryWeek {
        CategoryWeek(week: week, parent: parent, child: child, spend: nil, dailySpend: spend,
                     roi: roi, sales: sales, orders: nil, contribution: nil)
    }
}
