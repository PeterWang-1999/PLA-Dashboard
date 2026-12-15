import XCTest
@testable import PLADashboard

final class CategoryWeeklyBubbleDataTests: XCTestCase {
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
