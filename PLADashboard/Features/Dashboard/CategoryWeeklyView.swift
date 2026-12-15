import AppKit
import Charts
import SwiftUI

struct CategoryWeek: Codable, Identifiable {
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

actor CategoryReportReader {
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
        let channelContribution = number("渠道边贡").flatMap { $0.isFinite ? $0 : nil }
        let row = CategoryWeek(week: week, parent: value("二级品类"), child: value("三级品类"), spend: number("cost"), dailySpend: number("日均cost"), roi: number("bi_roi"), sales: number("sales_total"), orders: number("orders_total"), contribution: channelContribution)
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
    case channelContribution = "日均渠道边贡"
    case cpa = "CPA（推算）", adROI = "广告 ROI", cpc = "CPC", cvr = "CVR"
    var id: Self { self }
}

private struct CategoryAdTotals: Codable {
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

enum CategoryReportArchive {
    static func url(for source: URL) -> URL {
        source.deletingPathExtension().appendingPathExtension("imported.json")
    }

    static func importReport(_ report: BIReport, from source: URL) async throws {
        let data: Data
        switch report {
        case .channelAnalysis:
            data = try JSONEncoder().encode(await CategoryReportReader().read(source))
        case .productDetail:
            data = try JSONEncoder().encode(await CategoryAdReader().read(source, sheet: 1))
        case .productSales:
            throw ImportPipelineError.invalidSyncData("此报表不属于定时周报。")
        }
        try Task.checkCancellation()
        try data.write(to: url(for: source), options: .atomic)
    }

    fileprivate static func read<T: Decodable>(_ type: T.Type, for source: URL) throws -> T? {
        let archive = url(for: source)
        guard FileManager.default.fileExists(atPath: archive.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: archive))
    }
}

private struct CategoryReportSnapshot {
    let rowsByWeek: [String: [CategoryWeek]]
    let seriesByCategory: [[String]: [CategoryWeek]]
    let daysByWeek: [String: Double]
    let latestWeek: String

    init(_ rows: [CategoryWeek] = []) {
        rowsByWeek = Dictionary(grouping: rows, by: \.week)
        seriesByCategory = Dictionary(grouping: rows, by: { [$0.parent, $0.child] })
            .mapValues { $0.sorted { $0.week < $1.week } }
        daysByWeek = rowsByWeek.compactMapValues { values in
            guard let total = values.first(where: { $0.parent == "Total" && $0.child == "Total" }),
                  let spend = total.spend, let dailySpend = total.dailySpend, dailySpend > 0 else { return nil }
            let days = (spend / dailySpend).rounded()
            return (1...7).contains(days) ? days : nil
        }
        latestWeek = rowsByWeek.keys.max() ?? ""
    }
}

@Observable
private final class CategoryTableScroll {
    var offset: CGFloat = 0
}

/// Horizontal scroll updates only the displaced header and frozen cells.
private struct CategoryTableScrollContent<Content: View>: View {
    let scroll: CategoryTableScroll
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        content(scroll.offset)
    }
}

struct CategoryWeeklyView: View {
    let accountID: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(BIDownloadStore.self) private var store
    @State private var report = CategoryReportSnapshot()
    @State private var error: String?
    @State private var ads: [[String]: CategoryAdTotals] = [:]
    @State private var settledLoadID: [String]?
    private static let reportHeaderHeight: CGFloat = 35

    @State private var parentTableScroll = CategoryTableScroll()
    @State private var childTableScroll = CategoryTableScroll()
    @State private var reportWidth: CGFloat = 0
    @State private var trendScrollRequest = 0

    private static let pageInset: CGFloat = 20
    private static let columnSpacing: CGFloat = 16
    private static let cellInset: CGFloat = 12
    private var categoryWidth: CGFloat { min(320, max(200, reportWidth * 0.19)) }
    private var metricWidth: CGFloat {
        let count = CGFloat(CategoryMetric.allCases.count + 1)
        return max(96, (reportWidth - categoryWidth - 2 * Self.cellInset) / count - Self.columnSpacing)
    }
    @State private var trendCategory = ["Total", "Total"]

    private var adRuns: [BIDownloadRun] {
        guard let run else { return [] }
        return store.workspace(accountID).runs.filter {
            $0.reportKind == .productDetail && $0.submittedAt == run.submittedAt && $0.origin == run.origin
        }
    }
    private var weeklyRuns: [BIDownloadRun] {
        store.workspace(accountID).runs.filter {
            $0.reportKind == .channelAnalysis && $0.filters.dimensions == Set(BIDimension.allCases)
        }
    }
    private var run: BIDownloadRun? {
        weeklyRuns.filter { $0.status == .completed }.max { $0.submittedAt < $1.submittedAt }
    }
    private var latestRun: BIDownloadRun? {
        weeklyRuns.max { $0.submittedAt < $1.submittedAt }
    }
    private var loadID: [String] {
        [run?.id.uuidString ?? ""] + adRuns.map { $0.id.uuidString + $0.status.rawValue }
    }
    private var downloadStatus: String? {
        switch latestRun?.status {
        case .queued: "等待下载周报"
        case .submitting, .generating: "BI Data 正在生成周报"
        case .downloading: "正在下载周报"
        default: nil
        }
    }
    private var progressStatus: String? {
        if settledLoadID != loadID, downloadStatus == nil || run != nil {
            return "正在加载类目周报"
        }
        return downloadStatus
    }
    private var statusError: String? {
        if let error { return error }
        switch latestRun?.status {
        case .needsLogin: return "请在账户设置中登录 BI Data，然后重新更新周报。"
        case .connectionFailed, .failed:
            return latestRun?.detail ?? "周报下载失败，请重新更新周报。"
        default: return nil
        }
    }
    private var week: String { report.latestWeek }
    private var current: [CategoryWeek] { report.rowsByWeek[week, default: []] }
    private var activeCategories: [CategoryWeek] {
        current.filter { $0.parent != "Total" && ($0.spend ?? $0.dailySpend ?? 0) != 0 }
    }
    private var parents: [CategoryWeek] {
        ordered(activeCategories.filter { $0.child == "Total" })
    }
    private var children: [CategoryWeek] {
        ordered(activeCategories.filter {
            $0.child != "Total" && (trendCategory[0] == "Total" || $0.parent == trendCategory[0])
        })
    }
    private var categoryTitle: String {
        if trendCategory[1] != "Total" { return trendCategory[1] }
        return trendCategory[0] == "Total" ? "全部类目" : trendCategory[0]
    }
    private func ordered(_ values: [CategoryWeek]) -> [CategoryWeek] {
        values.sorted { ($0.dailySpend ?? $0.spend ?? 0) > ($1.dailySpend ?? $1.spend ?? 0) }
    }
    private var reportSubtitle: String {
        guard !week.isEmpty else { return "" }
        let label = trendWeekLabel(week)
        guard let days = dayCount(for: week), days < 7 else { return label }
        return "\(label) · 已统计 \(Int(days))/7 天"
    }

    private var reportScrollView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                if let progressStatus {
                    reportProgress(progressStatus)
                }
                if let statusError { Text(statusError).foregroundStyle(.secondary) }
                reportOverview.id("categoryWeeklyTrend")
                tableTitle("二级类目当周数据", count: parents.count)
                reportTable(parents, child: false)
                tableTitle("三级类目当周数据", count: children.count,
                           scope: trendCategory[0] == "Total" ? nil : trendCategory[0])
                    .padding(.top, 12)
                reportTable(children, child: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.pageInset)
        }
        .onGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.size.width - 2 * Self.pageInset)
        } action: { reportWidth = $0 }
    }

    private var reportPlaceholder: some View {
        Group {
            if let progressStatus {
                reportProgress(progressStatus)
            } else if let statusError {
                ContentUnavailableView("无法显示类目周报", systemImage: "exclamationmark.triangle",
                                       description: Text(statusError))
            } else if run != nil {
                ContentUnavailableView("周报中没有数据", systemImage: "tablecells",
                                       description: Text("可点击「更新周报」，重新获取报表。"))
            } else {
                ContentUnavailableView("尚未下载类目周报", systemImage: "arrow.down.document",
                                       description: Text("点击工具栏中的「更新周报」，从 BI Data 下载报表。"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Self.pageInset)
    }

    private func reportProgress(_ title: String) -> some View {
        HStack(spacing: 8) {
            if reduceMotion {
                Image(systemName: "hourglass")
                    .accessibilityHidden(true)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
            Text(title)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let requestedLoadID = loadID
        Group {
            if week.isEmpty {
                reportPlaceholder
            } else {
                ScrollViewReader { proxy in
                    reportScrollView
                        .onChange(of: trendScrollRequest) {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                                proxy.scrollTo("categoryWeeklyTrend", anchor: .top)
                            }
                        }
                }
            }
        }
        .navigationTitle("类目周报")
        .navigationSubtitle(reportSubtitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                CategoryToolbarMenu(groups: reportCategoryGroups, selection: reportCategorySelection)
                    .disabled(week.isEmpty)
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                Button(action: refreshReport) {
                    Label("更新周报", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .help("更新周报")
                .disabled(downloadStatus != nil)
            }
        }
        .task(id: requestedLoadID) {
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { settledLoadID = requestedLoadID }
            }
            guard let run else {
                report = CategoryReportSnapshot()
                ads = [:]
                return
            }
            guard let url = store.downloadURL(for: run, accountID: accountID) else {
                error = "找不到已下载的周报，请重新更新周报。"
                return
            }
            error = nil
            await load(url, details: adRuns.allSatisfy { $0.status == .completed }
                ? adRuns.compactMap { store.downloadURL(for: $0, accountID: accountID) } : [])
        }
    }

    private var reportCategoryGroups: [GoogleProductCategoryCatalog.Group] {
        let groups = Dictionary(grouping: activeCategories, by: \.parent)
        return groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { parent in
            let children = Set(groups[parent, default: []].map(\.child).filter { $0 != "Total" })
            return .init(level2: parent, level3: children.sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            })
        }
    }

    private var reportCategorySelection: Binding<CategoryFilterSelection> {
        Binding {
            if trendCategory[0] == "Total" { return .all }
            if trendCategory[1] == "Total" { return .level2(trendCategory[0]) }
            return .level3(level2: trendCategory[0], level3: trendCategory[1])
        } set: { selection in
            switch selection {
            case .all: trendCategory = ["Total", "Total"]
            case .level2(let parent): trendCategory = [parent, "Total"]
            case .level3(let parent, let child): trendCategory = [parent, child]
            case .plaPath: return
            }
            trendScrollRequest += 1
        }
    }

    private func refreshReport() {
        var filters = store.workspace(accountID).effectivePresets.first?.filters ?? BIFilters()
        filters.dimensions = Set(BIDimension.allCases)
        let queued = store.enqueue(filters, origin: .manual, accountID: accountID, includeProductDetail: true)
        error = queued ? nil : "请先在账户设置中配置 BI Data。"
    }

    private func load(_ url: URL, details: [URL] = []) async {
        do {
            let data: [CategoryWeek]
            if let imported = try CategoryReportArchive.read([CategoryWeek].self, for: url) {
                data = imported
            } else {
                data = try await CategoryReportReader().read(url)
            }
            try Task.checkCancellation()
            var adData: [[String]: CategoryAdTotals] = [:]
            let workbook = url.pathExtension.lowercased() == "xlsx"
            for file in workbook ? [url] : details {
                do {
                    let report: [[String]: CategoryAdTotals]
                    if let imported = try CategoryReportArchive.read([[String]: CategoryAdTotals].self, for: file) {
                        report = imported
                    } else {
                        report = try await CategoryAdReader().read(file, sheet: workbook ? 5 : 1)
                    }
                    for (key, value) in report {
                        adData[key, default: CategoryAdTotals()].cost += value.cost
                        adData[key, default: CategoryAdTotals()].clicks += value.clicks
                        adData[key, default: CategoryAdTotals()].conversions += value.conversions
                        adData[key, default: CategoryAdTotals()].value += value.value
                    }
                } catch {
                    try Task.checkCancellation()
                    report = CategoryReportSnapshot(data)
                    trendCategory = ["Total", "Total"]
                    ads = [:]
                    self.error = "广告指标读取失败。\(error.localizedDescription)"
                    return
                }
            }
            try Task.checkCancellation()
            ads = adData
            report = CategoryReportSnapshot(data)
            trendCategory = ["Total", "Total"]
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private var reportOverview: some View {
        let metrics: [CategoryMetric] = [.spend, .sales, .roi, .adROI]
        let selected = current.first { [$0.parent, $0.child] == trendCategory }
        let priorWeek = previousWeek()
        let prior = priorWeek.flatMap { report.rowsByWeek[$0] }?.first { [$0.parent, $0.child] == trendCategory }
        return VStack(alignment: .leading, spacing: 16) {
            Text(categoryTitle)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                      count: reportWidth >= 660 ? 4 : 2), spacing: 12) {
                ForEach(metrics) { metric in
                    let value = selected.flatMap { metricValue(metric, $0) }
                    let delta = change(value, prior.flatMap { metricValue(metric, $0) })
                    VStack(alignment: .leading, spacing: 4) {
                        Text(metric.rawValue).font(.subheadline).foregroundStyle(.secondary)
                        Text(metric == .spend || metric == .sales
                             ? value.map { trendCurrency($0, digits: 2) } ?? "—"
                             : formatted(value, for: metric))
                            .font(.title3.weight(.semibold)).monospacedDigit()
                        if delta != "—" {
                            Text("周环比 \(delta)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 67, alignment: .topLeading)
                    .padding(12)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityElement(children: .combine)
                }
            }
            if reportWidth >= 1120 {
                Grid(alignment: .topLeading, horizontalSpacing: 20) {
                    GridRow {
                        reportCard(fillHeight: true) { trend }
                        reportCard(fillHeight: true) { spendScatter }
                            .frame(width: min(420, reportWidth * 0.30))
                    }
                }
            } else {
                reportCard { trend }
                reportCard { spendScatter }
            }
        }
        .padding(.bottom, 8)
    }

    private func reportCard<Content: View>(fillHeight: Bool = false,
                                          @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil,
                   alignment: .topLeading)
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
    }

    private var spendScatter: some View {
        let parent = trendCategory[0]
        let showChildren = parent != "Total"
        let points = current.compactMap { row -> CategorySpendScatter.Point? in
            let isInScope = showChildren
                ? row.parent == parent && row.child != "Total"
                : row.parent != "Total" && row.child == "Total"
            guard isInScope else { return nil }
            guard let spend = row.dailySpend, let roi = row.roi,
                  spend.isFinite, roi.isFinite else { return nil }
            return .init(row: row, name: showChildren ? row.child : row.parent, spend: spend, roi: roi)
        }
        let baseline = current.first { $0.parent == parent && $0.child == "Total" }?.roi
        return CategorySpendScatter(
            points: points,
            baseline: baseline.flatMap { $0.isFinite ? $0 : nil },
            scope: showChildren ? parent : "全类目",
            isShowingChildren: showChildren,
            selectedCategory: trendCategory,
            onSelect: selectCategory
        )
    }

    private func tableTitle(_ title: String, count: Int, scope: String? = nil) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(scope.map { "\($0) · \(count) 个类目" } ?? "\(count) 个类目")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func selectCategory(_ row: CategoryWeek) {
        trendCategory = [row.parent, row.child]
        trendScrollRequest += 1
    }

    private var trend: some View {
        let series = report.seriesByCategory[trendCategory, default: []]
        return VStack(alignment: .leading, spacing: 6) {
            if series.isEmpty {
                Text("周趋势").font(.headline)
                Text("暂无趋势数据").foregroundStyle(.secondary).frame(height: 52)
            } else {
                trendChart(series)
            }
        }
    }

    private func trendChart(_ series: [CategoryWeek]) -> some View {
        let amountNames = [CategoryMetric.spend.rawValue, CategoryMetric.sales.rawValue,
                           CategoryMetric.channelContribution.rawValue]
        let roiMetrics: [CategoryMetric] = [.roi, .adROI]
        let amounts = series.map { row in
            [row.dailySpend, metricValue(.sales, row), metricValue(.channelContribution, row)]
        }
        let ratios = series.map { row in roiMetrics.map { metricValue($0, row) } }
        let amountValues = amounts.flatMap { $0.compactMap { $0 } }
        let minimumAmount = min(amountValues.min() ?? 0, 0)
        let maximumAmount = max(amountValues.max() ?? 0, 0)
        let amountSpan = max(maximumAmount - minimumAmount, 1)
        let amountStep = axisStep(amountSpan)
        let top = max(ceil(maximumAmount / amountStep), 1) * amountStep
        // Round the negative limit on a finer scale so a large positive peak
        // does not leave an entire major interval below the lowest bar.
        let lowerStep = axisStep(amountSpan / 10)
        let amountBottom = floor(minimumAmount / lowerStep) * lowerStep
        let roiValues = ratios.flatMap { $0.compactMap { $0 } }
        let minimumROI = min(roiValues.min() ?? 0, 0)
        let maximumROI = max(roiValues.max() ?? 0, 0)
        let roiStep = axisStep(max(maximumROI - minimumROI, 1))
        let roundedMaximumROI = max(ceil(maximumROI / roiStep), 1) * roiStep

        // Scale ROI around zero so both axes share the bars' baseline.
        let positiveScale = top / roundedMaximumROI
        let roiScale = minimumROI < 0 && amountBottom < 0
            ? min(positiveScale, amountBottom / minimumROI)
            : positiveScale
        let bottom = amountBottom == 0 && minimumROI < 0
            ? floor(minimumROI * roiScale / lowerStep) * lowerStep
            : amountBottom
        let tickStep = (top - bottom) / 4
        let ticks = ((0...4).map { bottom + tickStep * Double($0) }
            .filter { abs($0) >= tickStep * 0.45 } + [0.0]).sorted()
        let names = amountNames + roiMetrics.map(\.rawValue)
        // Muted fills keep the amount series quiet; ROI lines carry the contrast.
        let colors: [Color] = [
            Color(red: 0.43, green: 0.52, blue: 0.64),
            Color(red: 0.56, green: 0.70, blue: 0.86),
            Color(red: 0.76, green: 0.68, blue: 0.52),
            Color(red: 0.35, green: 0.69, blue: 0.66),
            Color(red: 0.66, green: 0.60, blue: 0.78)
        ]

        return VStack(spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("周趋势").font(.headline).fixedSize()
                    Spacer()
                    trendLegend(names: names, colors: colors, barCount: amountNames.count)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("周趋势").font(.headline)
                    ScrollView(.horizontal) {
                        trendLegend(names: names, colors: colors, barCount: amountNames.count)
                    }.scrollIndicators(.hidden)
                }
            }
            .accessibilityAddTraits(.isHeader)

            Chart {
                ForEach(series.indices, id: \.self) { index in
                    let week = series[index].week
                    ForEach(amountNames.indices, id: \.self) { column in
                        if let value = amounts[index][column] {
                            let name = amountNames[column]
                            let start = Double(index) + Double(column - 1) * 0.2 - 0.1
                            let end = Double(index) + Double(column - 1) * 0.2 + 0.1
                            RectangleMark(xStart: .value("起点", start), xEnd: .value("终点", end),
                                          yStart: .value(name, 0.0), yEnd: .value(name, value))
                                .foregroundStyle(by: .value("指标", name))
                                .cornerRadius(4)
                                .accessibilityLabel("\(week) \(name)")
                        }
                    }
                }
                ForEach(series.indices, id: \.self) { index in
                    let week = series[index].week
                    ForEach(roiMetrics.indices, id: \.self) { column in
                        if let value = ratios[index][column] {
                            let metric = roiMetrics[column]
                            let y = value * roiScale
                            let segment = ratios[..<index].filter { $0[column] == nil }.count
                            LineMark(x: .value("统计周", Double(index)), y: .value("绘图高度", y),
                                     series: .value("连续数据", "\(column)-\(segment)"))
                                .foregroundStyle(by: .value("指标", metric.rawValue))
                                .zIndex(1)
                                .interpolationMethod(.monotone)
                                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round,
                                                       dash: column == 0 ? [] : [6, 4]))
                                .accessibilityHidden(true)
                            PointMark(x: .value("统计周", Double(index)), y: .value("绘图高度", y))
                                .foregroundStyle(by: .value("指标", metric.rawValue))
                                .zIndex(2)
                                .accessibilityLabel("\(week) \(metric.rawValue)")
                                .accessibilityValue(formatted(value, for: metric))
                        }
                    }
                }
            }
            .chartXScale(domain: -0.5...(Double(series.count) - 0.5))
            .chartYScale(domain: bottom...top)
            .chartForegroundStyleScale(domain: names, range: colors)
            .chartLegend(.hidden)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: ticks) { tick in
                    let isZero = tick.as(Double.self) == 0
                    AxisGridLine(stroke: StrokeStyle(lineWidth: isZero ? 1 : 0.5))
                        .foregroundStyle(Color.secondary.opacity(isZero ? 0.45 : 0.28))
                    AxisValueLabel {
                        if let value = tick.as(Double.self) { Text(trendCurrency(value, digits: 0)) }
                    }
                }
                AxisMarks(position: .trailing, values: ticks) { tick in
                    AxisValueLabel {
                        if let value = tick.as(Double.self) {
                            Text(amount(value / roiScale))
                        }
                    }
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.82), value: trendCategory)
            .chartOverlay { proxy in
                ZStack {
                    GeometryReader { geometry in
                        if let anchor = proxy.plotFrame {
                            let plot = geometry[anchor]
                            ForEach(series.indices, id: \.self) { index in
                                if let x = proxy.position(forX: Double(index)) {
                                    Text(trendWeekLabel(series[index].week))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize()
                                        .position(x: plot.minX + x, y: plot.maxY + 10)
                                }
                            }
                        }
                    }
                    .allowsHitTesting(false)
                    CategoryTrendHoverOverlay(proxy: proxy, weeks: series.map(\.week),
                                              panelID: "category-\(accountID)-\(trendCategory.joined(separator: "/"))",
                                              values: zip(amounts, ratios).map { $0 + $1 }) { index in
                        let current = amounts[index] + ratios[index]
                        let previous = index > 0 ? amounts[index - 1] + ratios[index - 1] : []
                        return trendDetails(week: series[index].week, names: names, colors: colors,
                                            values: current, previous: previous)
                    }
                }
            }
            .frame(height: 260)
            .padding(.bottom, 20)
        }
    }

    private func trendWeekLabel(_ week: String) -> String {
        "\(week.prefix(4))-W\(week.suffix(2))"
    }

    private func trendCurrency(_ value: Double, digits: Int) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(digits)))
    }

    private func trendLegend(names: [String], colors: [Color], barCount: Int) -> some View {
        HStack(spacing: 10) {
            ForEach(names.indices, id: \.self) { index in
                HStack(spacing: 4) {
                    Image(systemName: index < barCount ? "square.fill" : (index == barCount ? "minus" : "ellipsis"))
                        .foregroundStyle(colors[index])
                        .accessibilityHidden(true)
                    Text(names[index]).foregroundStyle(.secondary)
                }
            }
        }
        .font(.caption)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func trendDetails(week: String, names: [String], colors: [Color],
                              values: [Double?], previous: [Double?]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(trendWeekLabel(week)).font(.headline)
                Spacer()
                if let days = dayCount(for: week), days < 7 {
                    Text("已统计 \(Int(days))/7 天").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("指标").gridColumnAlignment(.leading)
                    Text("数值")
                    Text("变化")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(names.indices, id: \.self) { index in
                    GridRow {
                        Label {
                            Text(names[index])
                        } icon: {
                            Image(systemName: "circle.fill")
                                .font(.system(size: 6))
                                .foregroundStyle(colors[index])
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        Text(values[index].map { index < 3 ? trendCurrency($0, digits: 2) : amount($0, digits: 4) } ?? "—")
                        let prior = previous.indices.contains(index) ? previous[index] : nil
                        let difference = names[index] == CategoryMetric.channelContribution.rawValue
                            ? channelContributionChange(values[index], prior)
                            : change(values[index], prior)
                        Text(difference)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.subheadline)
        }
        .monospacedDigit()
        .frame(minWidth: 226)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(8)
        .fixedSize()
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
        report.daysByWeek[week]
    }

    private func metricValue(_ metric: CategoryMetric, _ row: CategoryWeek) -> Double? {
        let ad = ads[row.id]
        return switch metric {
        case .spend: row.dailySpend
        case .roi: row.roi
        case .orders: ratio(row.orders, dayCount(for: row.week))
        case .sales: ratio(row.sales, dayCount(for: row.week))
        case .channelContribution: ratio(row.contribution, dayCount(for: row.week))
        case .cpa: ratio(row.spend, row.orders)
        case .adROI: ratio(ad?.value, ad?.cost)
        case .cpc: ratio(ad?.cost, ad?.clicks)
        case .cvr: ratio(ad?.conversions, ad?.clicks)
        }
    }

    private func formatted(_ value: Double?, for metric: CategoryMetric) -> String {
        if metric == .channelContribution { return value.map { trendCurrency($0, digits: 2) } ?? "—" }
        if metric == .cvr { return value?.formatted(.percent.precision(.fractionLength(2))) ?? "—" }
        return amount(value, digits: metric == .roi ? 4 : 2)
    }

    private func reportTable(_ data: [CategoryWeek], child: Bool) -> some View {
        let priorWeek = previousWeek()
        let priorRows = priorWeek.flatMap { report.rowsByWeek[$0] } ?? []
        let previous = Dictionary(priorRows.map { ([$0.parent, $0.child], $0) },
                                  uniquingKeysWith: { first, _ in first })
        let total = current.first { $0.parent == "Total" && $0.child == "Total" }
        let priorTotal = previous[["Total", "Total"]]
        let scroll = child ? childTableScroll : parentTableScroll
        let contributions = data.map {
            roiContribution($0, prior: previous[[$0.parent, $0.child]], total: total, priorTotal: priorTotal)
        }
        let magnitude = contributions.compactMap { $0 }.map(abs).max() ?? 0
        return Section {
            if data.isEmpty {
                Text("暂无有消费的类目")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 16)
            }
            ScrollView(.horizontal) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(data.enumerated()), id: \.element.id) { index, row in
                        let prior = previous[[row.parent, row.child]]
                        let name = child ? row.child : row.parent
                        let stripe = index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.045)
                        HStack(spacing: Self.columnSpacing) {
                            Text(name)
                                .frame(width: categoryWidth, alignment: .leading)
                                .hidden()

                            ForEach(CategoryMetric.allCases) { metric in
                                let value = metricValue(metric, row)
                                let previousValue = prior.flatMap { metricValue(metric, $0) }
                                let label = formatted(value, for: metric)
                                let note = metric == .channelContribution
                                    ? row.contribution.map { "合计 \(trendCurrency($0, digits: 2))" }
                                    : change(value, previousValue)
                                VStack(alignment: .trailing) {
                                    Text(label)
                                    if let note {
                                        Text(note).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1).minimumScaleFactor(0.8)
                                    }
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(metric.rawValue) \(label)" + (note.map {
                                    metric == .channelContribution ? "，\($0)" : "，周环比 \($0)"
                                } ?? ""))
                                .frame(width: metricWidth, alignment: .trailing)
                            }

                            contributionCell(contributions[index], magnitude: magnitude)
                                .frame(width: metricWidth, alignment: .trailing)
                        }
                        .padding(.horizontal, Self.cellInset)
                        .padding(.vertical, 8)
                        .background(stripe)
                        .overlay(alignment: .leading) {
                            CategoryTableScrollContent(scroll: scroll) { offset in
                                Button(name) { selectCategory(row) }
                                    .buttonStyle(.link)
                                    .help(child ? row.parent : "查看三级类目和周趋势")
                                    .multilineTextAlignment(.leading)
                                    .frame(width: categoryWidth, alignment: .leading)
                                    .padding(.leading, Self.cellInset)
                                    .padding(.trailing, Self.columnSpacing)
                                    .frame(maxHeight: .infinity)
                                    .background {
                                        if offset > 0 {
                                            Rectangle().fill(stripe)
                                                .background(Color(nsColor: .windowBackgroundColor))
                                        }
                                    }
                                    .offset(x: offset)
                            }
                        }
                    }
                }
                .monospacedDigit()
                .onGeometryChange(for: CGFloat.self) { geometry in
                    max(0, -geometry.frame(in: .named(child)).minX)
                } action: { scroll.offset = $0 }
            }
            .coordinateSpace(name: child)
        } header: {
            CategoryTableScrollContent(scroll: scroll) { offset in
                reportTableHeader(offset: offset)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
    }

    private func reportTableHeader(offset: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("类目")
                    .frame(width: categoryWidth, alignment: .leading)
                    .padding(.leading, Self.cellInset)
                    .padding(.trailing, Self.columnSpacing)
                Color.clear
                    .frame(height: Self.reportHeaderHeight - 1)
                    .overlay(alignment: .leading) {
                        HStack(spacing: Self.columnSpacing) {
                            ForEach(CategoryMetric.allCases) { metric in
                                Text(metric.rawValue).frame(width: metricWidth, alignment: .trailing)
                            }
                            Text("ROI 贡献").frame(width: metricWidth, alignment: .trailing)
                        }
                        .fixedSize()
                        .offset(x: -offset)
                    }
                    .clipped()
            }
            .padding(.trailing, Self.cellInset)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            Divider()
        }
        .frame(height: Self.reportHeaderHeight)
        .accessibilityAddTraits(.isHeader)
    }

    private func roiContribution(_ row: CategoryWeek, prior: CategoryWeek?,
                                 total: CategoryWeek?, priorTotal: CategoryWeek?) -> Double? {
        guard let share = ratio(row.dailySpend, total?.dailySpend),
              let priorShare = ratio(prior?.dailySpend, priorTotal?.dailySpend),
              let roi = row.roi, let priorROI = prior?.roi else { return nil }
        let result = (roi - priorROI) * share + priorROI * (share - priorShare)
        return result.isFinite ? result : nil
    }

    private func contributionCell(_ value: Double?, magnitude: Double) -> some View {
        let label = value.map { String(format: "%+.4f", $0) } ?? "—"
        return VStack(alignment: .trailing, spacing: 5) {
            Text(label)
            if let value, magnitude > 0 {
                GeometryReader { geometry in
                    let halfWidth = geometry.size.width / 2
                    let width = halfWidth * abs(value) / magnitude
                    Rectangle().fill(Color.primary.opacity(0.18))
                        .frame(width: 1)
                        .offset(x: halfWidth)
                    Capsule().fill(value < 0 ? Color.orange.opacity(0.65) : Color.teal.opacity(0.75))
                        .frame(width: width, height: 4)
                        .offset(x: value < 0 ? halfWidth - width : halfWidth, y: 1)
                }
                .frame(height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("ROI 贡献 \(label)")
    }

    private func previousWeek() -> String? {
        guard let year = Int(week.prefix(4)), let number = Int(week.suffix(2)), number > 0 else { return nil }
        if number > 1 { return String(format: "%04d%02d", year, number - 1) }
        let lastDay = String(format: "%04d-12-31", year - 1)
        guard let start = WeekCalendar.weekStartSunday(forDay: lastDay) else { return nil }
        let end = WeekCalendar.plaWeekLabel(forWeekStartDay: start)?.replacingOccurrences(of: "-W", with: "")
        return end?.hasPrefix(String(year - 1)) == true ? end : report.rowsByWeek.keys.filter { $0.hasPrefix(String(year - 1)) && $0.suffix(2) >= "52" }.max()
    }

    private func change(_ value: Double?, _ previous: Double?) -> String {
        guard let value, let previous, previous != 0 else { return "—" }
        return String(format: "%+.2f%%", (value / previous - 1) * 100)
    }

    private func channelContributionChange(_ value: Double?, _ previous: Double?) -> String {
        guard let value, let previous else { return "—" }
        let difference = value - previous
        return (difference > 0 ? "+" : "") + trendCurrency(difference, digits: 2)
    }

    private func amount(_ value: Double?, digits: Int = 2) -> String {
        value?.formatted(.number.precision(.fractionLength(digits))) ?? "—"
    }
}


private struct CategorySpendScatter: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    struct Point: Identifiable {
        let row: CategoryWeek
        let name: String
        let spend: Double
        let roi: Double

        var id: [String] { row.id }
        var spendingLabel: String {
            spend.formatted(.currency(code: "USD").precision(.fractionLength(2)))
        }
        var roiLabel: String {
            roi.formatted(.number.precision(.fractionLength(4)))
        }
        var metrics: String {
            "日均消费 \(spendingLabel)，绩效 ROI \(roiLabel)"
        }
    }

    private enum HoverTarget: Equatable {
        case point(Point.ID)
        case baseline
    }

    let points: [Point]
    let baseline: Double?
    let scope: String
    let isShowingChildren: Bool
    let selectedCategory: [String]
    let onSelect: (CategoryWeek) -> Void

    @State private var hoverTarget: HoverTarget?

    private var dotColor: Color {
        colorScheme == .dark ? Color(red: 0.58, green: 0.67, blue: 0.78)
            : Color(red: 0.36, green: 0.47, blue: 0.60)
    }

    private var highlightedDotColor: Color {
        colorScheme == .dark ? Color(red: 0.79, green: 0.87, blue: 0.95)
            : Color(red: 0.18, green: 0.29, blue: 0.43)
    }

    private var focusedID: Point.ID? {
        if case .point(let id) = hoverTarget { return id }
        return points.first { [$0.row.parent, $0.row.child] == selectedCategory }?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("日均消费与绩效 ROI").font(.headline).accessibilityAddTraits(.isHeader)
            Text(isShowingChildren ? "\(scope) · 三级类目" : "二级类目")
                .font(.caption).foregroundStyle(.secondary)
            if points.isEmpty {
                Text("暂无可绘制的消费和绩效 ROI 数据")
                    .foregroundStyle(.secondary)
                    .frame(height: 260)
            } else {
                scatter.frame(height: 260)
            }
        }
        .onChange(of: points.map(\.id)) { clearHover() }
        .onChange(of: baseline) { clearHover() }
        .onDisappear { clearHover() }
    }

    private var scatter: some View {
        let focusedID = self.focusedID
        return Chart {
            if let baseline {
                RuleMark(y: .value("基准 ROI", baseline))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor).opacity(0.65))
                    .accessibilityLabel("\(scope)本周绩效 ROI 基准")
                    .accessibilityValue(baseline.formatted(.number.precision(.fractionLength(4))))
            }
            ForEach(points) { point in
                PointMark(x: .value("日均消费", point.spend), y: .value("绩效 ROI", point.roi))
                    .symbolSize(55)
                    .foregroundStyle(focusedID == point.id ? highlightedDotColor : dotColor)
                    .accessibilityLabel(point.name)
                    .accessibilityValue(point.metrics)
            }
        }
        .chartXScale(domain: .automatic(includesZero: true))
        .chartYScale(domain: .automatic(includesZero: true))
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
        .chartXAxisLabel("日均消费（USD）")
        .chartYAxisLabel("绩效 ROI", position: .leading)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let plot = geometry[anchor]
                    Color.clear.contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                updateHover(at: location, in: plot, proxy: proxy)
                            case .ended:
                                clearHover()
                            }
                        }
                        .gesture(SpatialTapGesture().onEnded { tap in
                            if let point = nearest(to: tap.location, in: plot, proxy: proxy) {
                                clearHover()
                                onSelect(point.row)
                            }
                        })
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func updateHover(at location: CGPoint, in plot: CGRect, proxy: ChartProxy) {
        let point = nearest(to: location, in: plot, proxy: proxy)
        let target: HoverTarget
        if let point {
            target = .point(point.id)
        } else if let baseline, let y = proxy.position(forY: baseline), plot.contains(location),
                  abs(plot.minY + y - location.y) <= 5 {
            target = .baseline
        } else {
            clearHover()
            return
        }
        if hoverTarget != target { hoverTarget = target }
        let panelID = "weekly-spend-\(scope)-\(point?.id.joined(separator: "/") ?? "baseline")"
        TrendHoverPanelController.shared.show(
            id: panelID, at: NSEvent.mouseLocation, content: AnyView(hoverPanel(for: point))
        )
    }

    private func clearHover() {
        guard hoverTarget != nil else { return }
        hoverTarget = nil
        TrendHoverPanelController.shared.hide()
    }

    private func hoverPanel(for point: Point?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(point?.name ?? "本周绩效 ROI 基准").font(.headline)
            Divider()
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                if let point {
                    GridRow {
                        Text("日均消费").gridColumnAlignment(.leading)
                        Text(point.spendingLabel)
                    }
                    GridRow {
                        Text("绩效 ROI")
                        Text(point.roiLabel)
                    }
                }
                if let baseline {
                    GridRow {
                        Text("\(scope)本周 ROI").gridColumnAlignment(.leading).foregroundStyle(.secondary)
                        Text(baseline.formatted(.number.precision(.fractionLength(4))))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.subheadline)
        }
        .monospacedDigit()
        .frame(minWidth: 226, maxWidth: 340, alignment: .leading)
        .padding(12)
        .fixedSize()
        .background(
            reduceTransparency
                ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor))
                : AnyShapeStyle(.regularMaterial),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .padding(8)
    }

    private func nearest(to location: CGPoint, in plot: CGRect, proxy: ChartProxy) -> Point? {
        guard plot.insetBy(dx: -8, dy: -8).contains(location) else { return nil }
        var best: Point?
        var distance: CGFloat = 14
        for point in points {
            guard let x = proxy.position(forX: point.spend), let y = proxy.position(forY: point.roi) else { continue }
            let candidate = hypot(plot.minX + x - location.x, plot.minY + y - location.y)
            if candidate < distance {
                distance = candidate
                best = point
            }
        }
        return best
    }
}

private struct CategoryTrendHoverOverlay<Detail: View>: View {
    let proxy: ChartProxy
    let weeks: [String]
    let panelID: String
    let values: [[Double?]]
    let detail: (Int) -> Detail

    @State private var hoveredIndex: Int?

    var body: some View {
        GeometryReader { geometry in
            if let anchor = proxy.plotFrame {
                let plot = geometry[anchor]
                ZStack(alignment: .topLeading) {
                    if let hoveredIndex, let x = proxy.position(forX: Double(hoveredIndex)) {
                        Path { path in
                            path.move(to: CGPoint(x: plot.minX + x, y: plot.minY))
                            path.addLine(to: CGPoint(x: plot.minX + x, y: plot.maxY))
                        }
                        .stroke(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }

                    Color.clear.contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case let .active(location):
                                guard !weeks.isEmpty, plot.contains(location),
                                      let slot = proxy.value(atX: location.x - plot.minX, as: Double.self) else {
                                    clearHover()
                                    return
                                }
                                let index = min(max(Int(slot.rounded()), 0), weeks.count - 1)
                                if hoveredIndex != index { hoveredIndex = index }
                                TrendHoverPanelController.shared.show(
                                    id: "\(panelID)-\(weeks[index])",
                                    at: NSEvent.mouseLocation,
                                    content: AnyView(detail(index))
                                )
                            case .ended:
                                clearHover()
                            }
                        }
                }
            }
        }
        .onChange(of: panelID) { clearHover() }
        .onChange(of: weeks) { clearHover() }
        .onChange(of: values) { clearHover() }
        .onDisappear { clearHover() }
    }

    private func clearHover() {
        guard hoveredIndex != nil else { return }
        hoveredIndex = nil
        TrendHoverPanelController.shared.hide()
    }
}
