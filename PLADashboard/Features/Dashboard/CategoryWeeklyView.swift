import Charts
import SwiftUI
import UniformTypeIdentifiers

private struct CategoryWeek: Codable, Identifiable {
    let week: String
    let parent: String
    let child: String
    let spend: Double?
    let dailySpend: Double?
    let roi: Double?
    let sales: Double?
    let orders: Double?
    let contribution: Double?
    var id: [String] { [week, parent, child] }
}

private actor CategoryReportReader {
    private var leaves: [[String]: [CategoryWeek]] = [:]
    private var headers: [String] = []
    private var rows: [CategoryWeek] = []

    private func header(_ fields: [String]) throws {
        headers = fields.map { ImportTextEncoding.normalizeHeaderField($0).lowercased() }
        guard ["日期","国家","二级品类","三级品类","cost","bi_roi","sales_total","orders_total"].allSatisfy(headers.contains) else {
            throw ImportPipelineError.invalidSyncData("需要包含日期、国家、二级品类和三级品类的渠道投放分析报表。")
        }
    }

    private func append(_ fields: [String]) {
        func value(_ key: String) -> String {
            guard let i = headers.firstIndex(of: key), fields.indices.contains(i) else { return "" }
            return fields[i].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func number(_ key: String) -> Double? { Double(value(key).replacingOccurrences(of: ",", with: "")) }
        let week = value("日期").replacingOccurrences(of: "-W", with: "")
        guard week.count == 6, Int(week) != nil else { return }
        let row = CategoryWeek(week: week, parent: value("二级品类"), child: value("三级品类"), spend: number("cost"), dailySpend: number("日均cost"), roi: number("bi_roi"), sales: number("sales_total"), orders: number("orders_total"), contribution: number("渠道边贡"))
        if value("国家").lowercased() == "total" { rows.append(row) }
        else if row.parent != "Total", row.child != "Total" {
            leaves[[week, row.child], default: []].append(row)
        }
    }

    func read(_ url: URL) async throws -> [CategoryWeek] {
        if url.pathExtension.lowercased() == "xlsx" {
            try await StreamingXLSXRowParser(fileURL: url, sheetNumber: 4).forEachEvent { event in
                switch event {
                case .header(let fields): try await self.header(fields)
                case .row(_, let fields): await self.append(fields)
                }
            }
        } else {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: url, to: copy)
            defer { try? FileManager.default.removeItem(at: copy) }
            try ImportTextEncoding.normalizeToUTF8IfNeeded(at: copy)
            let parser = StreamingDelimitedParser(fileURL: copy, delimiter: try DelimitedFileSniffer.detectSeparator(fileURL: copy))
            try await parser.forEachEvent { event in
                switch event {
                case .header(let fields): try self.header(fields)
                case .row(_, let fields): self.append(fields)
                }
            }
        }
        let totals = rows.filter { $0.parent == "Total" && $0.child != "Total" }
        rows.removeAll { $0.parent == "Total" && $0.child != "Total" }
        for total in totals {
            let groups = Dictionary(grouping: leaves[[total.week, total.child]] ?? [], by: \.parent)
            for (parent, detail) in groups {
                if rows.contains(where: { $0.week == total.week && $0.parent == parent && $0.child == total.child }) { continue }
                func sum(_ key: KeyPath<CategoryWeek, Double?>) -> Double? {
                    let values = detail.compactMap { $0[keyPath: key] }
                    return values.count == detail.count ? values.reduce(0,+) : nil
                }
                let single = groups.count == 1
                let cost = sum(\.spend)
                let weighted = detail.compactMap { row in row.roi.flatMap { roi in row.spend.map { roi * $0 } } }
                let roi = cost.flatMap { $0 > 0 && weighted.count == detail.count ? weighted.reduce(0,+) / $0 : nil }
                rows.append(CategoryWeek(week: total.week, parent: parent, child: total.child,
                                         spend: single ? total.spend : cost, dailySpend: single ? total.dailySpend : sum(\.dailySpend),
                                         roi: single ? total.roi : roi, sales: single ? total.sales : sum(\.sales),
                                         orders: single ? total.orders : sum(\.orders),
                                         contribution: single ? total.contribution : sum(\.contribution)))
            }
        }
        guard rows.contains(where: { $0.parent != "Total" && $0.child != "Total" }) else {
            throw ImportPipelineError.invalidSyncData("报表缺少按国家汇总的三级类目。")
        }
        return rows
    }
}

private enum CategoryMetric: String, CaseIterable, Identifiable {
    case spend = "日均消费", roi = "绩效 ROI", orders = "日均订单", sales = "日均销售"
    case cpa = "CPA（推算）", adROI = "广告 ROI", cpc = "CPC", cvr = "CVR"
    var id: Self { self }
}

private struct CategoryAdTotals {
    var cost = 0.0
    var clicks = 0.0
    var conversions = 0.0
    var value = 0.0
}

private actor CategoryAdReader {
    private var totals: [[String]: CategoryAdTotals] = [:]
    private var columns: [Int] = []
    private let names = ["日期", "CMS2", "CMS3", "Market Cost", "Clicks", "Conversions", "Conversion Value"]

    func read(_ url: URL, sheet: Int) async throws -> [[String]: CategoryAdTotals] {
        try await StreamingXLSXRowParser(fileURL: url, sheetNumber: sheet).forEachEvent { event in
            try await self.consume(event)
        }
        return totals
    }

    private func consume(_ event: StreamingXLSXRowParser.Event) throws {
        switch event {
        case .header(let fields):
            let headers = fields.map { ImportTextEncoding.normalizeHeaderField($0).lowercased() }
            columns = names.compactMap { headers.firstIndex(of: $0.lowercased()) }
            guard columns.count == names.count else {
                throw ImportPipelineError.invalidSyncData("投放产品明细缺少日期、CMS2、CMS3 或广告指标。")
            }
        case .row(_, let fields):
            guard columns.allSatisfy(fields.indices.contains) else { return }
            let values = columns.map { fields[$0].trimmingCharacters(in: .whitespacesAndNewlines) }
            let raw = values[0]
            let label = ImportValueParsers.parseISODate(raw)
                .flatMap { WeekCalendar.weekStartSunday(forDay: $0) }
                .flatMap { WeekCalendar.plaWeekLabel(forWeekStartDay: $0) } ?? raw
            let week = label.replacingOccurrences(of: "-W", with: "")
            guard week.count == 6, Int(week) != nil,
                  let cost = ImportValueParsers.parseDecimal(values[3]),
                  let clicks = ImportValueParsers.parseDecimal(values[4]),
                  let conversions = ImportValueParsers.parseDecimal(values[5]),
                  let value = ImportValueParsers.parseDecimal(values[6]) else { return }
            var keys = [[week, "Total", "Total"], [week, values[1], "Total"]]
            if values[2] != "Total" { keys.append([week, values[1], values[2]]) }
            for key in Set(keys) {
                totals[key, default: CategoryAdTotals()].cost += cost
                totals[key, default: CategoryAdTotals()].clicks += clicks
                totals[key, default: CategoryAdTotals()].conversions += conversions
                totals[key, default: CategoryAdTotals()].value += value
            }
        }
    }
}

struct CategoryWeeklyView: View {
    let accountID: String
    @Environment(BIDownloadStore.self) private var store
    @State private var rows: [CategoryWeek] = []
    @State private var week = ""
    @State private var parent = ""
    @State private var picking = false
    @State private var error: String?
    @State private var ads: [[String]: CategoryAdTotals] = [:]
    @State private var trendCategory = ["Total", "Total"]

    private var adRuns: [BIDownloadRun] {
        guard let run else { return [] }
        return store.workspace(accountID).runs.filter {
            $0.reportKind == .productDetail && $0.submittedAt == run.submittedAt && $0.origin == run.origin
        }
    }
    private var run: BIDownloadRun? {
        store.workspace(accountID).runs.filter { $0.reportKind == .channelAnalysis && $0.status == .completed && $0.filters.dimensions == Set(BIDimension.allCases) }.max { $0.submittedAt < $1.submittedAt }
    }
    private var current: [CategoryWeek] { rows.filter { $0.week == week } }
    private var parents: [CategoryWeek] { ordered(current.filter { $0.child == "Total" && $0.parent != "Total" }) }
    private func ordered(_ values: [CategoryWeek]) -> [CategoryWeek] {
        values.sorted { ($0.dailySpend ?? $0.spend ?? 0) > ($1.dailySpend ?? $1.spend ?? 0) }
    }
    private var days: Double? {
        guard let total = current.first(where: { $0.parent == "Total" && $0.child == "Total" }),
              let cost = total.spend, let daily = total.dailySpend, daily > 0 else { return nil }
        let result = (cost / daily).rounded()
        return (1...7).contains(result) ? result : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("统计周", selection: $week) {
                    ForEach(Set(rows.map(\.week)).sorted(by: >), id: \.self) { Text($0).tag($0) }
                }.fixedSize()
                if let days { Text("已统计 \(Int(days)) 天 · 美元").foregroundStyle(.secondary) }
                Spacer()
                Button("更新周报") {
                    var filters = store.workspace(accountID).effectivePresets.first?.filters ?? BIFilters()
                    filters.dimensions = Set(BIDimension.allCases)
                    if !store.enqueue(filters, origin: .manual, accountID: accountID, includeProductDetail: true) {
                        error = "请先在账户设置中配置 BI Data。"
                    } else { error = nil }
                }
                Button("打开报表…") { picking = true }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
            if rows.isEmpty {
                ContentUnavailableView("暂无类目周报", systemImage: "tablecells", description: Text("在「数据下载」导出渠道投放分析，或打开 BI类目数据.xlsx。"))
            } else {
                trend
                Text("二级类目当周数据").font(.headline)
                reportTable(parents, child: false)
                HStack {
                    Text("三级类目当周数据").font(.headline)
                    Picker("二级类目", selection: $parent) {
                        Text("全部").tag("")
                        ForEach(parents) { Text($0.parent).tag($0.parent) }
                    }.fixedSize()
                }
                reportTable(ordered(current.filter { $0.child != "Total" && (parent.isEmpty || $0.parent == parent) }), child: true)
            }
        }.padding().navigationTitle("类目周报")
         .onChange(of: week) { _, _ in parent = ""; trendCategory = ["Total", "Total"] }
        .onChange(of: parent) { _, selection in
            if selection != trendCategory[0] {
                trendCategory = [selection.isEmpty ? "Total" : selection, "Total"]
            }
        }
        .task(id: [run?.id.uuidString ?? ""] + adRuns.map { $0.id.uuidString + $0.status.rawValue }) {
            if let run, let url = store.downloadURL(for: run, accountID: accountID) {
                await load(url, details: adRuns.allSatisfy { $0.status == .completed }
                    ? adRuns.compactMap { store.downloadURL(for: $0, accountID: accountID) } : [])
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText, UTType(filenameExtension: "xlsx")!]) { result in
            do {
                let url = try result.get()
                Task {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    await load(url)
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func load(_ url: URL, details: [URL] = []) async {
        do {
            let data = try await CategoryReportReader().read(url)
            try Task.checkCancellation()
            var adData: [[String]: CategoryAdTotals] = [:]
            let workbook = url.pathExtension.lowercased() == "xlsx"
            for file in workbook ? [url] : details {
                do {
                    let report = try await CategoryAdReader().read(file, sheet: workbook ? 5 : 1)
                    for (key, value) in report {
                        adData[key, default: CategoryAdTotals()].cost += value.cost
                        adData[key, default: CategoryAdTotals()].clicks += value.clicks
                        adData[key, default: CategoryAdTotals()].conversions += value.conversions
                        adData[key, default: CategoryAdTotals()].value += value.value
                    }
                } catch {
                    try Task.checkCancellation()
                    rows = data
                    week = data.map(\.week).max() ?? ""
                    parent = ""
                    ads = [:]
                    self.error = "广告指标读取失败。\(error.localizedDescription)"
                    return
                }
            }
            try Task.checkCancellation()
            ads = adData
            rows = data
            week = data.map(\.week).max() ?? ""
            parent = ""
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private var trend: some View {
        let series = rows.filter { [$0.parent, $0.child] == trendCategory }.sorted { $0.week < $1.week }
        let label = trendCategory[1] == "Total"
            ? (trendCategory[0] == "Total" ? "全部类目" : trendCategory[0]) : trendCategory[1]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("周趋势 · \(label)").font(.headline)
                if trendCategory[0] != "Total" {
                    Button("查看整体") { trendCategory = ["Total", "Total"] }
                }
            }
            if series.isEmpty {
                Text("暂无趋势数据").foregroundStyle(.secondary).frame(height: 52)
            } else {
                trendChart(series)
            }
        }
    }

    private func trendChart(_ series: [CategoryWeek]) -> some View {
        let amountNames = ["消费", "销售", "边贡"]
        let roiMetrics: [CategoryMetric] = [.roi, .adROI]
        let amounts = series.map { row in
            [row.dailySpend, metricValue(.sales, row), ratio(row.contribution, dayCount(for: row.week))]
        }
        let ratios = series.map { row in roiMetrics.map { metricValue($0, row) } }
        let amountValues = amounts.flatMap { $0.compactMap { $0 } }
        let amountStep = axisStep(max((amountValues.max() ?? 0) - min(amountValues.min() ?? 0, 0), 1))
        let bottom = min(floor((amountValues.min() ?? 0) / amountStep), 0) * amountStep
        let top = max(ceil((amountValues.max() ?? 0) / amountStep), 1) * amountStep
        let roiValues = ratios.flatMap { $0.compactMap { $0 } }
        let roiBottom = min(roiValues.min() ?? 0, 0)
        let roiStep = axisStep(max((roiValues.max() ?? 0) - roiBottom, 1))
        let roiMin = floor(roiBottom / roiStep) * roiStep
        let roiMax = max(ceil((roiValues.max() ?? 0) / roiStep), 1) * roiStep
        let roiTicks = Array(stride(from: roiMin, through: roiMax + roiStep / 10, by: roiStep))
        let roiScale = (top - bottom) / (roiMax - roiMin)
        let roiPositions = roiTicks.map { bottom + ($0 - roiMin) * roiScale }

        return VStack(spacing: 4) {
            HStack {
                Text("日均金额（美元）")
                Spacer()
                Text("ROI（倍）")
            }.font(.caption).foregroundStyle(.secondary)

            Chart {
                ForEach(series.indices, id: \.self) { index in
                    let week = series[index].week
                    ForEach(amountNames.indices, id: \.self) { column in
                        if let value = amounts[index][column] {
                            let name = amountNames[column]
                            BarMark(x: .value("统计周", week), y: .value(name, value))
                                .position(by: .value("金额指标", name))
                                .foregroundStyle(by: .value("指标", name))
                                .accessibilityLabel("\(week) 日均\(name)")
                        }
                    }
                    ForEach(roiMetrics.indices, id: \.self) { column in
                        if let value = ratios[index][column] {
                            let metric = roiMetrics[column]
                            let y = bottom + (value - roiMin) * roiScale
                            let segment = ratios[..<index].filter { $0[column] == nil }.count
                            LineMark(x: .value("统计周", week), y: .value("绘图高度", y),
                                     series: .value("连续数据", "\(column)-\(segment)"))
                                .foregroundStyle(by: .value("指标", metric.rawValue))
                                .accessibilityHidden(true)
                            PointMark(x: .value("统计周", week), y: .value("绘图高度", y))
                                .foregroundStyle(by: .value("指标", metric.rawValue))
                                .accessibilityLabel("\(week) \(metric.rawValue)")
                                .accessibilityValue(formatted(value, for: metric))
                        }
                    }
                }
            }
            .chartXScale(domain: series.map(\.week))
            .chartYScale(domain: bottom...top)
            .chartForegroundStyleScale(domain: amountNames + roiMetrics.map(\.rawValue),
                                       range: [Color.blue, .orange, .yellow, .green, .purple])
            .chartYAxis {
                AxisMarks(position: .leading, values: Array(stride(from: bottom, through: top, by: amountStep))) {
                    AxisGridLine()
                    AxisValueLabel()
                }
                AxisMarks(position: .trailing, values: roiPositions) { tick in
                    AxisValueLabel {
                        Text(roiTicks[tick.index].formatted(.number.precision(.fractionLength(2))))
                    }
                }
            }
            .frame(height: 190)
        }
    }

    private func axisStep(_ span: Double) -> Double {
        let target = span / 5
        let magnitude = pow(10, floor(log10(target)))
        let unit = [1.0, 2, 5, 10].first { $0 >= target / magnitude } ?? 10
        return unit * magnitude
    }

    private func ratio(_ numerator: Double?, _ denominator: Double?) -> Double? {
        guard let numerator, let denominator, denominator > 0 else { return nil }
        return numerator / denominator
    }

    private func dayCount(for week: String) -> Double? {
        let total = rows.first { $0.week == week && $0.parent == "Total" && $0.child == "Total" }
        let inferredDays = ratio(total?.spend, total?.dailySpend)?.rounded()
        return inferredDays.flatMap { (1...7).contains($0) ? $0 : nil }
    }

    private func metricValue(_ metric: CategoryMetric, _ row: CategoryWeek) -> Double? {
        let ad = ads[row.id]
        return switch metric {
        case .spend: row.dailySpend
        case .roi: row.roi
        case .orders: ratio(row.orders, dayCount(for: row.week))
        case .sales: ratio(row.sales, dayCount(for: row.week))
        case .cpa: ratio(row.spend, row.orders)
        case .adROI: ratio(ad?.value, ad?.cost)
        case .cpc: ratio(ad?.cost, ad?.clicks)
        case .cvr: ratio(ad?.conversions, ad?.clicks)
        }
    }

    private func formatted(_ value: Double?, for metric: CategoryMetric) -> String {
        if metric == .cvr { return value?.formatted(.percent.precision(.fractionLength(2))) ?? "—" }
        return amount(value, digits: metric == .roi ? 4 : 2)
    }

    private func reportTable(_ data: [CategoryWeek], child: Bool) -> some View {
        let priorWeek = previousWeek()
        let previous = Dictionary(rows.filter { $0.week == priorWeek }.map { ([$0.parent, $0.child], $0) }, uniquingKeysWith: { first, _ in first })
        let total = current.first { $0.parent == "Total" && $0.child == "Total" }
        return Table(data) {
            TableColumn("类目") { row in
                Button(child ? row.child : row.parent) {
                    if !child { parent = row.parent }
                    trendCategory = [row.parent, row.child]
                }.buttonStyle(.link).help(child ? row.parent : "查看三级类目和周趋势")
            }.width(min: 150, ideal: 200)
            TableColumnForEach(CategoryMetric.allCases) { metric in
                TableColumn(metric.rawValue) { row in
                    let value = metricValue(metric, row)
                    let prior = previous[[row.parent, row.child]].flatMap { metricValue(metric, $0) }
                    VStack(alignment: .trailing) {
                        Text(formatted(value, for: metric))
                        Text(change(value, prior)).font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("周环比 \(change(value, prior))")
                    }.frame(maxWidth: .infinity, alignment: .trailing)
                }.width(min: 70, ideal: 90)
            }
            TableColumn("ROI 贡献") { row in
                let prior = previous[[row.parent, row.child]]
                let share = ratio(row.dailySpend, total?.dailySpend)
                let priorShare = ratio(prior?.dailySpend, previous[["Total", "Total"]]?.dailySpend)
                if let share, let priorShare, let roi = row.roi, let priorROI = prior?.roi {
                    Text(String(format: "%+.4f", (roi - priorROI) * share + priorROI * (share - priorShare)))
                } else { Text("—") }
            }.width(min: 72, ideal: 90)
        }.monospacedDigit()
    }

    private func previousWeek() -> String? {
        guard let year = Int(week.prefix(4)), let number = Int(week.suffix(2)), number > 0 else { return nil }
        if number > 1 { return String(format: "%04d%02d", year, number - 1) }
        let lastDay = String(format: "%04d-12-31", year - 1)
        guard let start = WeekCalendar.weekStartSunday(forDay: lastDay) else { return nil }
        let end = WeekCalendar.plaWeekLabel(forWeekStartDay: start)?.replacingOccurrences(of: "-W", with: "")
        return end?.hasPrefix(String(year - 1)) == true ? end : rows.map(\.week).filter { $0.hasPrefix(String(year - 1)) && $0.suffix(2) >= "52" }.max()
    }

    private func change(_ value: Double?, _ previous: Double?) -> String {
        guard let value, let previous, previous != 0 else { return "—" }
        return String(format: "%+.2f%%", (value / previous - 1) * 100)
    }

    private func amount(_ value: Double?, digits: Int = 2) -> String {
        value?.formatted(.number.precision(.fractionLength(digits))) ?? "—"
    }
}
