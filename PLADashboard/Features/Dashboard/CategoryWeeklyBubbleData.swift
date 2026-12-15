import Foundation

struct CategoryWeeklyBubbleData {
    struct Metrics: Equatable {
        let dailySpend: Double
        let roi: Double
        let dailySales: Double?

        init?(row: CategoryWeek, days: Double?) {
            guard let spend = row.dailySpend, spend.isFinite,
                  let roi = row.roi, roi.isFinite else { return nil }
            dailySpend = spend
            self.roi = roi
            if let sales = row.sales, sales.isFinite, sales >= 0,
               let days, days.isFinite, (1...7).contains(days) {
                dailySales = sales / days
            } else {
                dailySales = nil
            }
        }
    }

    struct Point: Identifiable {
        let row: CategoryWeek
        let name: String
        let current: Metrics
        let previous: Metrics?

        var id: [String] { [row.parent, row.child] }
    }

    let week: String
    let previousWeek: String?
    let points: [Point]
    let automaticBaseline: Double?
    let scopeMetrics: [Metrics]

    struct Axis {
        let bounds: ClosedRange<Double>
        let domain: ClosedRange<Double>

        init(values: [Double], baseline: Double? = nil, minimumSpan: Double, outlierFloor: Double) {
            let sorted = values.filter(\.isFinite).sorted()
            let center = sorted.isEmpty ? 0 : sorted[(sorted.count - 1) / 2]
            let deviations = sorted.map { abs($0 - center) }.sorted()
            let medianDeviation = deviations.isEmpty ? 0 : deviations[(deviations.count - 1) / 2]
            // Exclude isolated magnitudes far beyond the typical plotted range.
            let cutoff = max(outlierFloor, abs(center) * 10, medianDeviation * 12)
            let regular = sorted.filter { abs($0 - center) <= cutoff }
            let anchored = regular + [baseline].compactMap { $0 }
            let lower = anchored.min() ?? 0
            let upper = anchored.max() ?? lower
            bounds = lower...upper
            let padding = max(upper - lower, minimumSpan) * 0.12
            domain = (lower - padding)...(upper + padding)
        }

        func position(of value: Double) -> Double {
            min(max(value, bounds.lowerBound), bounds.upperBound)
        }
    }

    var plottedMetrics: [Metrics] {
        points.flatMap { [$0.current] + [$0.previous].compactMap { $0 } }
    }

    var spendAxis: Axis {
        Axis(values: plottedMetrics.map(\.dailySpend), minimumSpan: 25, outlierFloor: 1_000)
    }

    func roiAxis(baseline: Double?) -> Axis {
        Axis(values: plottedMetrics.map(\.roi), baseline: baseline, minimumSpan: 0.2, outlierFloor: 10)
    }

    init(week: String, parent: String?, rowsByWeek: [String: [CategoryWeek]], daysByWeek: [String: Double]) {
        self.week = week
        let priorWeek = WeekCalendar.previousPLAWeekKey(for: week)
        previousWeek = priorWeek

        let scope = parent ?? "Total"
        let currentRows = rowsByWeek[week, default: []]
        func isCategoryInScope(_ row: CategoryWeek) -> Bool {
            if let parent { return row.parent == parent && row.child != "Total" }
            return row.parent != "Total" && row.child == "Total"
        }
        func baseline(in rows: [CategoryWeek]) -> Double? {
            guard let roi = rows.first(where: { $0.parent == scope && $0.child == "Total" })?.roi,
                  roi.isFinite else { return nil }
            return roi
        }
        automaticBaseline = baseline(in: currentRows)
        scopeMetrics = rowsByWeek.flatMap { key, rows in
            rows.filter(isCategoryInScope).compactMap { Metrics(row: $0, days: daysByWeek[key]) }
        }

        let prior = priorWeek.map { key in
            Dictionary(rowsByWeek[key, default: []].filter(isCategoryInScope).compactMap { row in
                Metrics(row: row, days: daysByWeek[key]).map { (row.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
        } ?? [:]
        points = currentRows.filter(isCategoryInScope).compactMap { row in
            guard let current = Metrics(row: row, days: daysByWeek[week]) else { return nil }
            let previous = priorWeek.flatMap { prior[[$0, row.parent, row.child]] }
            return Point(row: row, name: parent == nil ? row.parent : row.child,
                         current: current, previous: previous)
        }
    }
}
