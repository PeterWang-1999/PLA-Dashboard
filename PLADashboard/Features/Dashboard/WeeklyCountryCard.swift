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
        let showsMap = style == .map && !index.countryCodes.isEmpty && WeeklyWorldGeometry.bundled != nil
        let mapBaseline = showsMap ? (customBaseline ?? index.snapshot(for: nil).seriesByCategory[selection.category]?
            .first(where: { $0.week == week })?.roi) : nil
        VStack(alignment: .leading, spacing: 8) {
            header(showsMap: showsMap, baseline: mapBaseline)
            if index.countryCodes.isEmpty {
                Text("此报表未保留国家明细，请重新下载")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 260)
            } else {
                let rows = index.rows(forWeek: week, category: selection.category)
                let scope = selection.category.last(where: { $0 != "Total" }) ?? "全部类目"
                let fallback = style == .map && !showsMap
                Text(fallback ? "地图资源不可用，暂时显示气泡图" : "\(scope) · \(rows.count) 个市场 · W\(week.suffix(2))")
                    .font(.caption).foregroundStyle(.secondary)
                if showsMap {
                    let estimated = Set(rows.keys.filter { code in
                        rows[code].map { index.isEstimated($0, in: code) } ?? false
                    })
                    WeeklyCountryMap(rows: rows, estimatedCodes: estimated, baseline: mapBaseline,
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

    @ViewBuilder
    private func header(showsMap: Bool, baseline: Double?) -> some View {
        let title = Text("国家与地区").font(.headline).accessibilityAddTraits(.isHeader)
        if showsMap {
            ViewThatFits(in: .horizontal) {
                HStack {
                    title.fixedSize()
                    Spacer(minLength: 12)
                    WeeklyCountryMapLegend(baseline: baseline)
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    title
                    ScrollView(.horizontal) {
                        WeeklyCountryMapLegend(baseline: baseline)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        } else {
            title
        }
    }
}
