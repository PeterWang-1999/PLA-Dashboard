import SwiftUI

struct WeeklyCountryCard: View {
    let index: WeeklyCountryIndex
    let week: String
    @Binding var selection: WeeklySelection
    let customBaseline: Double?
    var style: WeeklyCountryStyle = .bubble

    nonisolated static func name(for code: String) -> String {
        guard let name = Locale(identifier: "zh_CN").localizedString(forRegionCode: code),
              name != code else { return code }
        return "\(name) · \(code)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("国家与地区").font(.headline).accessibilityAddTraits(.isHeader)
            if index.countryCodes.isEmpty {
                Text("此报表未保留国家明细，请重新下载")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 260)
            } else {
                let rows = index.rows(forWeek: week, category: selection.category)
                let scope = selection.category.last(where: { $0 != "Total" }) ?? "全部类目"
                let fallback = style == .map && WeeklyWorldGeometry.bundled == nil
                Text(fallback ? "地图资源不可用，暂时显示气泡图" : "\(scope) · \(rows.count) 个市场 · W\(week.suffix(2))")
                    .font(.caption).foregroundStyle(.secondary)
                if style == .map && !fallback {
                    let baseline = customBaseline ?? index.snapshot(for: nil).seriesByCategory[selection.category]?
                        .first(where: { $0.week == week })?.roi
                    let estimated = Set(rows.keys.filter { code in
                        rows[code].map { index.isEstimated($0, in: code) } ?? false
                    })
                    WeeklyCountryMap(rows: rows, estimatedCodes: estimated, baseline: baseline,
                                     selectedCode: selection.countryCode,
                                     onSelect: { selection.select(.country($0)) })
                        .frame(height: 260)
                } else {
                    let data = CategoryWeeklyBubbleData(week: week, category: selection.category, index: index)
                    CategoryWeeklyBubbleChart(data: data, baseline: customBaseline ?? data.automaticBaseline,
                                              isCustomBaseline: customBaseline != nil,
                                              selectedID: selection.countryCode.map(CategoryWeeklyBubbleData.Key.country),
                                              scopeID: selection.category.joined(separator: "/"),
                                              onSelect: { selection.select($0) })
                        .id(style.rawValue)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WeeklyCountryDetailRow: Identifiable {
    let id: String
    let name: String
    let row: CategoryWeek
    let estimated: Bool
    let change: Double?

    static func change(_ current: Double?, from previous: Double?) -> Double? {
        guard let current, let previous, previous.isFinite, previous != 0 else { return nil }
        let ratio = current / previous - 1
        return ratio.isFinite ? ratio : nil
    }

    enum Column: String, CaseIterable {
        case spend = "消费", daily = "日均消费", sales = "销售额", roi = "BI ROI"
        case orders = "订单", contribution = "渠道边贡", change = "消费周环比"
    }

    func value(_ column: Column) -> Double? {
        switch column {
        case .spend: row.spend
        case .daily: row.dailySpend
        case .sales: row.sales
        case .roi: row.roi
        case .orders: row.orders
        case .contribution: row.contribution
        case .change: change
        }
    }

    func formatted(_ column: Column) -> String {
        guard let number = value(column), number.isFinite else { return "—" }
        if column == .change { return number.formatted(.percent.precision(.fractionLength(1))) }
        if column == .roi {
            return number.formatted(.number.precision(.fractionLength(4))) + (estimated ? "（估算）" : "")
        }
        return number.formatted(.number.precision(.fractionLength(0...2)))
    }

    struct Comparator: SortComparator {
        let column: Column?
        var order: SortOrder = .forward

        func compare(_ lhs: WeeklyCountryDetailRow, _ rhs: WeeklyCountryDetailRow) -> ComparisonResult {
            let (first, second) = order == .forward ? (lhs, rhs) : (rhs, lhs)
            guard let column else { return first.name.localizedStandardCompare(second.name) }
            let x = lhs.value(column), y = rhs.value(column)
            guard let x, x.isFinite else { return y?.isFinite == true ? .orderedDescending : .orderedSame }
            guard let y, y.isFinite else { return .orderedAscending }
            if x == y { return .orderedSame }
            return (x < y) == (order == .forward) ? .orderedAscending : .orderedDescending
        }
    }
}

struct WeeklyCountryDetails: View {
    private typealias Row = WeeklyCountryDetailRow
    let index: WeeklyCountryIndex
    let week: String
    @Binding var selection: WeeklySelection
    @State private var expanded = true
    @State private var sortOrder = [Row.Comparator(column: .spend, order: .reverse)]

    /// - Complexity: O(n log n) for n markets.
    private var rows: [Row] {
        let current = index.rows(forWeek: week, category: selection.category)
        let previous = WeekCalendar.previousPLAWeekKey(for: week).map {
            index.rows(forWeek: $0, category: selection.category)
        } ?? [:]
        return current.keys.sorted().compactMap { code -> Row? in
            guard let row = current[code] else { return nil }
            return Row(id: code, name: WeeklyCountryCard.name(for: code), row: row,
                       estimated: index.isEstimated(row, in: code),
                       change: Row.change(row.spend, from: previous[code]?.spend))
        }.sorted(using: sortOrder)
    }

    var body: some View {
        DisclosureGroup("国家与地区明细", isExpanded: $expanded) {
            let items = rows
            // An empty intersection must not clear the page's country filter.
            let visibleCode = Binding<String?>(
                get: { selection.countryCode.flatMap { code in items.contains { $0.id == code } ? code : nil } },
                set: { code in
                    if let code { selection.countryCode = code }
                    else if items.contains(where: { $0.id == selection.countryCode }) { selection.countryCode = nil }
                }
            )
            Table(items, selection: visibleCode, sortOrder: $sortOrder) {
                TableColumn("国家", sortUsing: Row.Comparator(column: nil)) { row in
                    if selection.countryCode == row.id {
                        Button { selection.select(.country(row.id)) } label: {
                            Label(row.name, systemImage: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .help("取消国家筛选")
                        .accessibilityLabel("取消筛选 " + row.name)
                    } else {
                        Text(row.name)
                    }
                }.width(min: 120, ideal: 155)
                TableColumnForEach(Row.Column.allCases, id: \.self) { column in
                    TableColumn(column.rawValue, sortUsing: Row.Comparator(column: column)) { row in
                        Text(row.formatted(column)).monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }.width(min: 85, ideal: column == .roi ? 125 : 100)
                }
            }
            .frame(height: CGFloat(min(10, max(2, items.count))) * 26 + 36)
        }
    }
}
