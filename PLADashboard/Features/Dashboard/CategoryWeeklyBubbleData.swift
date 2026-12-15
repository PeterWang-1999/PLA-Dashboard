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

    enum Key: Hashable {
        case category(String, String)
        case country(String)
    }

    struct Point: Identifiable, Equatable {
        let id: Key
        let row: CategoryWeek
        let name: String
        let current: Metrics
        let previous: Metrics?
        let isEstimated: Bool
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

    private struct Input {
        let id: Key
        let row: CategoryWeek
        let name: String
        let isEstimated: Bool
    }

    init(week: String, parent: String?, rowsByWeek: [String: [CategoryWeek]], daysByWeek: [String: Double],
         isEstimated: (CategoryWeek) -> Bool = { _ in false }) {
        let baseline = rowsByWeek[week]?.first { $0.parent == (parent ?? "Total") && $0.child == "Total" }
        let inputs = rowsByWeek.mapValues { rows in
            rows.compactMap { row -> Input? in
                if let parent {
                    guard row.parent == parent && row.child != "Total" else { return nil }
                } else {
                    guard row.parent != "Total" && row.child == "Total" else { return nil }
                }
                return Input(id: .category(row.parent, row.child), row: row,
                             name: parent == nil ? row.parent : row.child, isEstimated: isEstimated(row))
            }
        }
        self.init(week: week, inputs: inputs, daysByWeek: daysByWeek, baseline: baseline?.roi)
    }

    init(week: String, category: [String], index: WeeklyCountryIndex) {
        let global = index.snapshot(for: nil)
        let baseline = global.seriesByCategory[category]?.first { $0.week == week }
        let locale = Locale(identifier: "zh_CN")
        var inputs: [String: [Input]] = [:]
        for code in index.countryCodes {
            for row in index.snapshot(for: code).seriesByCategory[category] ?? [] {
                inputs[row.week, default: []].append(Input(
                    id: .country(code), row: row, name: locale.localizedString(forRegionCode: code) ?? code,
                    isEstimated: index.isEstimated(row, in: code)
                ))
            }
        }
        self.init(week: week, inputs: inputs, daysByWeek: global.daysByWeek, baseline: baseline?.roi)
    }

    private init(week: String, inputs: [String: [Input]], daysByWeek: [String: Double], baseline: Double?) {
        self.week = week
        automaticBaseline = baseline.flatMap { $0.isFinite ? $0 : nil }
        let priorWeek = WeekCalendar.previousPLAWeekKey(for: week)
        previousWeek = priorWeek
        var prior: [Key: Metrics] = [:]
        var current: [(Input, Metrics)] = []
        var scope: [Metrics] = []
        for (key, rows) in inputs {
            for input in rows {
                guard let metrics = Metrics(row: input.row, days: daysByWeek[key]) else { continue }
                scope.append(metrics)
                if key == priorWeek, prior[input.id] == nil { prior[input.id] = metrics }
                if key == week { current.append((input, metrics)) }
            }
        }
        scopeMetrics = scope
        points = current.map { input, metrics in
            Point(id: input.id, row: input.row, name: input.name, current: metrics,
                  previous: prior[input.id], isEstimated: input.isEstimated)
        }
    }
}
