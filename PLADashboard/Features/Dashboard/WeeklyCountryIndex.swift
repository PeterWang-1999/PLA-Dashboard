import Foundation

struct WeeklyCountryIndex {
    private var global = CategoryReportSnapshot()
    private var snapshots: [String: CategoryReportSnapshot] = [:]
    private var marketsByPath: [[String]: [String: CategoryWeek]] = [:]
    private var estimated: [String: Set<[String]>] = [:]
    private(set) var countryCodes: [String] = []

    init() {}

    init(channel: WeeklyReportArchive<[CategoryWeek]>,
         countrySummary: [String: [CategoryWeek]] = [:]) throws {
        global = CategoryReportSnapshot(channel.all)
        for code in Set(channel.byCountry.keys).union(countrySummary.keys) {
            let base = channel.byCountry[code, default: []]
            var summaryByPath: [[String]: CategoryWeek] = [:]
            for row in countrySummary[code, default: []]
            where row.parent != "Total" && row.child == "Total" && global.rowsByWeek[row.week] != nil {
                guard summaryByPath.updateValue(row, forKey: row.id) == nil else {
                    throw ImportPipelineError.invalidSyncData("国家二级类目小计出现重复记录。")
                }
            }
            let records = base.filter { summaryByPath[$0.id] == nil } + summaryByPath.values
            guard !records.isEmpty else { continue }
            let rows = records.map { row in
                guard row.dailySpend == nil, let cost = row.spend, let days = global.daysByWeek[row.week] else {
                    return row
                }
                return CategoryWeek(week: row.week, parent: row.parent, child: row.child, spend: cost,
                                    dailySpend: cost / days, roi: row.roi, sales: row.sales,
                                    orders: row.orders, contribution: row.contribution)
            }
            var details: [[String]: [CategoryWeek]] = [:]
            for row in rows {
                guard marketsByPath[row.id]?[code] == nil else {
                    throw ImportPipelineError.invalidSyncData("国家周报出现重复记录：\(code) \(row.id.joined(separator: " / "))")
                }
                marketsByPath[row.id, default: [:]][code] = row
                if row.parent != "Total" && row.child != "Total" {
                    details[[row.week, row.parent, "Total"], default: []].append(row)
                }
            }

            var combined = rows
            for (path, leaves) in details where marketsByPath[path]?[code] == nil {
                let subtotal = Self.subtotal(week: path[0], parent: path[1], leaves: leaves,
                                             days: global.daysByWeek[path[0]])
                marketsByPath[path, default: [:]][code] = subtotal
                estimated[code, default: []].insert(path)
                combined.append(subtotal)
            }
            snapshots[code] = CategoryReportSnapshot(combined, daysByWeek: global.daysByWeek)
        }
        countryCodes = snapshots.keys.sorted()
    }

    func snapshot(for countryCode: String?) -> CategoryReportSnapshot {
        guard let countryCode else { return global }
        return snapshots[countryCode] ?? CategoryReportSnapshot()
    }

    func countries(forWeek week: String) -> [String] {
        countryCodes.filter { snapshots[$0]?.rowsByWeek[week] != nil }
    }

    func rows(forWeek week: String, category: [String]) -> [String: CategoryWeek] {
        marketsByPath[[week] + category] ?? [:]
    }

    func isEstimated(_ row: CategoryWeek, in countryCode: String) -> Bool {
        estimated[countryCode]?.contains(row.id) == true
    }

    private static func subtotal(week: String, parent: String, leaves: [CategoryWeek],
                                 days: Double?) -> CategoryWeek {
        func sum(_ key: KeyPath<CategoryWeek, Double?>) -> Double? {
            var total = 0.0
            for row in leaves {
                guard let value = row[keyPath: key], value.isFinite else { return nil }
                total += value
            }
            return total.isFinite ? total : nil
        }

        let spend = sum(\.spend)
        func weightedROI() -> Double? {
            guard let spend, spend > 0 else { return nil }
            var weighted = 0.0
            for row in leaves {
                guard let cost = row.spend, cost >= 0 else { return nil }
                if cost == 0 { continue }
                guard let roi = row.roi, roi.isFinite else { return nil }
                weighted += cost * roi
            }
            let result = weighted / spend
            return result.isFinite ? result : nil
        }

        let daily = days.flatMap { days in spend.map { $0 / days } }
        return CategoryWeek(week: week, parent: parent, child: "Total", spend: spend, dailySpend: daily,
                            roi: weightedROI(), sales: sum(\.sales), orders: sum(\.orders),
                            contribution: sum(\.contribution))
    }
}
