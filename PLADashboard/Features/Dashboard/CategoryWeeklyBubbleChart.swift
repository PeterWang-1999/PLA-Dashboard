import AppKit
import Charts
import SwiftUI

struct CategoryWeeklyBubbleChart: View {
    private typealias Point = CategoryWeeklyBubbleData.Point
    private typealias Metrics = CategoryWeeklyBubbleData.Metrics

    let data: CategoryWeeklyBubbleData
    let baseline: Double?
    let isCustomBaseline: Bool
    let selectedCategory: [String]
    let onSelect: (CategoryWeek) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: [String]?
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
        .animation(DashboardTrendStyle.transition(reduceMotion: reduceMotion), value: data.week)
        .animation(DashboardTrendStyle.transition(reduceMotion: reduceMotion), value: selectedCategory)
        .onChange(of: data.week) { clearHover() }
        .onChange(of: data.points.map(\.id)) { clearHover() }
        .onChange(of: data.points.map(\.current)) { clearHover() }
        .onChange(of: data.points.map(\.previous)) { clearHover() }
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
                                clipped: !spendAxis.bounds.contains(point.current.dailySpend)
                                    || !roiAxis.bounds.contains(point.current.roi),
                                title: data.points.count <= 6 || isFocused(point) ? point.name : nil,
                                accessibilityLabel: point.name, accessibilityValue: metricsDescription(point),
                                onSelect: {
                                    clearHover()
                                    onSelect(point.row)
                                },
                                onHover: { inside in
                                    if inside { showHover(point) }
                                    else if hoveredID == point.id { clearHover() }
                                }
                            )
                            .opacity(hoveredID == nil || hoveredID == point.id ? 1 : 0.28)
                            .transition(.opacity)
                        }
                        .animation(DashboardTrendStyle.transition(reduceMotion: reduceMotion), value: hoveredID)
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
        (hoveredID ?? selectedCategory) == point.id
    }

    private func color(for point: Point) -> Color {
        let index = point.id.joined(separator: "/").unicodeScalars.reduce(0) {
            ($0 * 31 + Int($1.value)) % colors.count
        }
        return colors[index]
    }

    private func showHover(_ point: Point) {
        hoveredID = point.id
        TrendHoverPanelController.shared.show(
            id: "weekly-bubble-\(data.week)-\(point.id.joined(separator: "/"))",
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
            Text(point.name).font(.headline)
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
                metricRow("绩效 ROI", point.current.roi, point.previous?.roi, format: roi)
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
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("查看类目周趋势")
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
