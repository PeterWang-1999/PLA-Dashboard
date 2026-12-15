import AppKit
import Charts
import SwiftUI

enum WeeklyMarkStyle {
    static let dimmedOpacity = 0.28

    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : DashboardTrendStyle.transition(reduceMotion: false)
    }
}

struct WeeklyMetricTooltip: View {
    let name: String
    let row: CategoryWeek
    let isEstimated: Bool
    var standalone = true

    var body: some View {
        if standalone {
            content.modifier(TrendHoverGlassSurface())
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.headline)
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("消费").gridColumnAlignment(.leading)
                    Text(money(row.spend))
                    Text("日均消费").gridColumnAlignment(.leading)
                    Text(money(row.dailySpend))
                }
                GridRow {
                    Text("销售额")
                    Text(money(row.sales))
                    Text(isEstimated ? "BI ROI（估算）" : "BI ROI")
                    Text(number(row.roi))
                }
                GridRow {
                    Text("订单")
                    Text(number(row.orders))
                    Text("渠道边贡")
                    Text(money(row.contribution))
                }
            }
            .font(.caption)
            .monospacedDigit()
        }
    }

    private func money(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return value.formatted(.currency(code: "USD"))
    }

    private func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0...4)))
    }
}

struct CategoryWeeklyBubbleChart: View {
    private typealias Point = CategoryWeeklyBubbleData.Point
    private typealias Metrics = CategoryWeeklyBubbleData.Metrics

    let data: CategoryWeeklyBubbleData
    let baseline: Double?
    let isCustomBaseline: Bool
    let selectedID: CategoryWeeklyBubbleData.Key?
    var scopeID: String = ""
    let onSelect: (CategoryWeeklyBubbleData.Key) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: CategoryWeeklyBubbleData.Key?
    private let colors = DashboardTrendStyle.categoryPalette

    var body: some View {
        Group {
            if data.points.isEmpty {
                Text("暂无可绘制的消费和绩效 ROI 数据")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            } else {
                chart
            }
        }
        .frame(height: 260)
        .animation(WeeklyMarkStyle.animation(reduceMotion: reduceMotion), value: data.week)
        .animation(WeeklyMarkStyle.animation(reduceMotion: reduceMotion), value: selectedID)
        .onChange(of: scopeID) { clearHover() }
        .onChange(of: data.week) { clearHover() }
        .onChange(of: data.points) { clearHover() }
        .onDisappear { clearHover() }
    }

    private var chart: some View {
        let maxSales = data.scopeMetrics.compactMap(\.dailySales).max() ?? 0
        let spendAxis = data.spendAxis
        let roiAxis = data.roiAxis(baseline: baseline)
        let hasOutliers = data.plottedMetrics.contains {
            !spendAxis.bounds.contains($0.dailySpend) || !roiAxis.bounds.contains($0.roi)
        }
        let baselineName = isCustomBaseline ? "自定义基准" : "范围基准"
        return VStack(alignment: .leading, spacing: 3) {
            if hasOutliers {
                Text("超出显示范围的数值贴边显示，悬停可查看原值")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Chart {
                if let baseline {
                    RuleMark(y: .value("基准 ROI", baseline))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .foregroundStyle(.secondary)
                        .annotation(position: .top, alignment: .leading, spacing: 3) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(baselineName)
                                Text(roi(baseline)).monospacedDigit()
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        }
                        .accessibilityLabel(baselineName)
                        .accessibilityValue(roi(baseline))
                }
                ForEach(data.points) { point in
                    PointMark(x: .value("日均消费", spendAxis.position(of: point.current.dailySpend)),
                              y: .value("绩效 ROI", roiAxis.position(of: point.current.roi)))
                        .foregroundStyle(Color.clear)
                        .accessibilityHidden(true)
                }
            }
            .chartXScale(domain: spendAxis.domain,
                         range: .plotDimension(padding: 20))
            .chartYScale(domain: roiAxis.domain,
                         range: .plotDimension(padding: 18))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
            .chartXAxisLabel("日均消费（USD）")
            .chartYAxisLabel("绩效 ROI", position: .leading)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let anchor = proxy.plotFrame {
                        let plot = geometry[anchor]
                        let bubbles = data.points.compactMap { point -> ProjectedBubble? in
                            guard let center = position(point.current, in: plot, proxy: proxy, spendAxis: spendAxis, roiAxis: roiAxis) else { return nil }
                            return ProjectedBubble(point: point, center: center,
                                                   start: point.previous.flatMap { position($0, in: plot, proxy: proxy, spendAxis: spendAxis, roiAxis: roiAxis) },
                                                   radius: sqrt(area(for: point, maxSales: maxSales) / .pi))
                        }
                        ForEach(bubbles, id: \.point.id) { bubble in
                            let point = bubble.point
                            AnimatedBubble(
                                center: bubble.center, start: bubble.start ?? bubble.center,
                                radius: bubble.radius, trailOpacity: bubble.start == nil ? 0 : 1,
                                color: color(for: point), focused: isFocused(point),
                                hovered: !reduceMotion && hoveredID == point.id,
                                selected: selectedID == point.id,
                                clipped: !spendAxis.bounds.contains(point.current.dailySpend)
                                    || !roiAxis.bounds.contains(point.current.roi),
                                title: data.points.count <= 6 || isFocused(point) ? point.name : nil,
                                accessibilityLabel: point.name + (point.isEstimated ? "，BI ROI 为估算值" : ""), accessibilityValue: metricsDescription(point),
                                onSelect: {
                                    clearHover()
                                    onSelect(point.id)
                                },
                                onHover: { inside in
                                    if inside { showHover(point) }
                                    else if hoveredID == point.id { clearHover() }
                                }
                            )
                            .opacity(hoveredID == nil || hoveredID == point.id ? 1 : WeeklyMarkStyle.dimmedOpacity)
                            .transition(.opacity)
                        }
                        .animation(WeeklyMarkStyle.animation(reduceMotion: reduceMotion), value: hoveredID)
                    }
                }
            }
        }
    }

    private struct ProjectedBubble {
        let point: Point
        let center: CGPoint
        let start: CGPoint?
        let radius: CGFloat
    }

    private func position(_ metrics: Metrics, in plot: CGRect, proxy: ChartProxy,
                          spendAxis: CategoryWeeklyBubbleData.Axis, roiAxis: CategoryWeeklyBubbleData.Axis) -> CGPoint? {
        guard let x = proxy.position(forX: spendAxis.position(of: metrics.dailySpend)),
              let y = proxy.position(forY: roiAxis.position(of: metrics.roi)) else { return nil }
        return CGPoint(x: plot.minX + x, y: plot.minY + y)
    }

    private func area(for point: Point, maxSales: Double) -> Double {
        guard let sales = point.current.dailySales, maxSales > 0 else { return 38 }
        return max(38, 660 * (sales / maxSales))
    }

    private func isFocused(_ point: Point) -> Bool {
        (hoveredID ?? selectedID) == point.id
    }

    private func color(for point: Point) -> Color {
        let index = String(describing: point.id).unicodeScalars.reduce(0) {
            ($0 * 31 + Int($1.value)) % colors.count
        }
        return colors[index]
    }

    private func showHover(_ point: Point) {
        hoveredID = point.id
        TrendHoverPanelController.shared.show(
            id: "weekly-bubble-\(scopeID)-\(point.row.id)-\(String(describing: point.id))",
            at: NSEvent.mouseLocation, content: AnyView(hoverPanel(point))
        )
    }

    private func clearHover() {
        guard hoveredID != nil else { return }
        hoveredID = nil
        TrendHoverPanelController.shared.hide()
    }

    private func hoverPanel(_ point: Point) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            WeeklyMetricTooltip(name: point.name, row: point.row, isEstimated: point.isEstimated, standalone: false)
            Divider()
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    Text("指标").gridColumnAlignment(.leading)
                    Text(weekLabel(data.week))
                    Text(data.previousWeek.map(weekLabel) ?? "上周")
                    Text("变化")
                }
                .foregroundStyle(.secondary)
                metricRow("日均消费", point.current.dailySpend, point.previous?.dailySpend, format: money)
                metricRow(point.isEstimated ? "绩效 ROI（估算）" : "绩效 ROI", point.current.roi, point.previous?.roi, format: roi)
                metricRow("日均 BI 销售额", point.current.dailySales, point.previous?.dailySales, format: money)
            }
            .font(.caption)
            .monospacedDigit()
        }
        .modifier(TrendHoverGlassSurface())
    }

    private func metricRow(_ label: String, _ current: Double?, _ previous: Double?,
                           format: (Double) -> String) -> some View {
        GridRow {
            Text(label)
            Text(current.map(format) ?? "—")
            Text(previous.map(format) ?? "—")
            Text(delta(current, previous, format: format))
        }
    }

    private func delta(_ current: Double?, _ previous: Double?, format: (Double) -> String) -> String {
        guard let current, let previous else { return "—" }
        let change = current - previous
        return (change > 0 ? "+" : "") + format(change)
    }

    private func metricsDescription(_ point: Point) -> String {
        let current = point.current
        let spendChange = delta(current.dailySpend, point.previous?.dailySpend, format: money)
        let roiChange = delta(current.roi, point.previous?.roi, format: roi)
        let salesChange = delta(current.dailySales, point.previous?.dailySales, format: money)
        return "\(weekLabel(data.week))，日均消费 \(money(current.dailySpend))，绩效 ROI \(roi(current.roi))，日均 BI 销售额 \(current.dailySales.map(money) ?? "未知")。较上周变化，消费 \(spendChange)，绩效 ROI \(roiChange)，销售额 \(salesChange)"
    }

    private func weekLabel(_ week: String) -> String {
        "\(week.prefix(4))-W\(week.suffix(2))"
    }

    private func money(_ value: Double) -> String {
        value.formatted(.currency(code: "USD"))
    }

    private func roi(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2...4)))
    }
}

/// Projects the bubble and its trail from the same animated geometry.
private struct AnimatedBubble: View, Animatable {
    var center: CGPoint
    var start: CGPoint
    var radius: CGFloat
    var trailOpacity: Double
    let color: Color
    let focused: Bool
    let hovered: Bool
    let selected: Bool
    let clipped: Bool
    let title: String?
    let accessibilityLabel: String
    let accessibilityValue: String
    let onSelect: () -> Void
    let onHover: (Bool) -> Void

    typealias Coordinates = AnimatablePair<CGFloat, CGFloat>
    typealias Geometry = AnimatablePair<AnimatablePair<Coordinates, Coordinates>, AnimatablePair<CGFloat, Double>>

    var animatableData: Geometry {
        get { .init(.init(.init(center.x, center.y), .init(start.x, start.y)), .init(radius, trailOpacity)) }
        set {
            center = CGPoint(x: newValue.first.first.first, y: newValue.first.first.second)
            start = CGPoint(x: newValue.first.second.first, y: newValue.first.second.second)
            radius = newValue.second.first
            trailOpacity = newValue.second.second
        }
    }

    var body: some View {
        let diameter = max(0, radius * 2)
        Canvas { context, _ in drawTrail(in: context) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        Button(action: onSelect) {
            Group {
                if clipped {
                    Image(systemName: "triangle.fill").resizable().scaledToFit()
                } else {
                    Circle()
                }
            }
            .foregroundStyle(color)
            .opacity(focused ? 1 : 0.8)
            .overlay {
                if focused {
                    Circle().stroke(.primary, lineWidth: 1.5).padding(-2)
                }
            }
            .scaleEffect(hovered ? 1.2 : 1)
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("切换周报筛选")
        .onContinuousHover { phase in
            switch phase {
            case .active: onHover(true)
            case .ended: onHover(false)
            }
        }
        .position(center)
        if let title {
            Text(title)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .frame(maxWidth: 112)
                .position(x: center.x, y: center.y - radius - 8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func drawTrail(in context: GraphicsContext) {
        guard trailOpacity > 0 else { return }
        let dx = center.x - start.x
        let dy = center.y - start.y
        let distance = hypot(dx, dy)
        guard distance > radius + 4 else { return }
        let ink = GraphicsContext.Shading.color(color.opacity(0.68 * min(1, trailOpacity)))
        context.stroke(Path(ellipseIn: CGRect(x: start.x - 3, y: start.y - 3, width: 6, height: 6)),
                       with: ink, lineWidth: 1.2)
        guard distance > radius + 12 else { return }

        let ux = dx / distance
        let uy = dy / distance
        let end = CGPoint(x: center.x - ux * (radius + 1),
                          y: center.y - uy * (radius + 1))
        var line = Path()
        line.move(to: CGPoint(x: start.x + ux * 4, y: start.y + uy * 4))
        line.addLine(to: end)
        context.stroke(line, with: ink, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, dash: [3, 3]))
        var head = Path()
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - ux * 6 - uy * 3, y: end.y - uy * 6 + ux * 3))
        head.addLine(to: CGPoint(x: end.x - ux * 6 + uy * 3, y: end.y - uy * 6 - ux * 3))
        head.closeSubpath()
        context.fill(head, with: ink)
    }

}
