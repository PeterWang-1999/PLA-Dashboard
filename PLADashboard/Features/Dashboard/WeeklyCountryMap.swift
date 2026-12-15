import CoreGraphics
import Foundation
import SwiftUI

struct WeeklyWorldGeometry {
    let paths: [String: Path]
    private let bounds: [String: CGRect]

    static let bundled: WeeklyWorldGeometry? = {
        guard let url = Bundle.main.url(forResource: "WeeklyWorld", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return WeeklyWorldGeometry(data: data)
    }()

    init?(data: Data) {
        guard let regions = try? JSONDecoder().decode([String: [[CGPoint]]].self, from: data),
              !regions.isEmpty else { return nil }
        var result: [String: Path] = [:]
        for (code, rings) in regions {
            guard code.utf8.count == 2, code.utf8.allSatisfy({ (65...90).contains($0) }),
                  !rings.isEmpty else { return nil }
            var path = Path()
            for ring in rings {
                guard ring.count >= 3, ring.allSatisfy({
                    (0...1).contains($0.x) && (0...1).contains($0.y)
                }) else { return nil }
                path.move(to: ring[0])
                path.addLines(ring)
                path.closeSubpath()
            }
            result[code] = path
        }
        paths = result
        bounds = result.mapValues(\.boundingRect)
    }

    func countryCode(at point: CGPoint) -> String? {
        bounds.first { code, box in
            box.contains(point) && paths[code]?.contains(point, eoFill: true) == true
        }?.key
    }
}

struct WeeklyMapViewport {
    let transform: CGAffineTransform
    let offset: CGSize

    init(size: CGSize, zoom: CGFloat, offset: CGSize) {
        let width = min(size.width, size.height * 2) * zoom
        let height = width / 2
        let dx = max(0, (width - size.width) / 2)
        let dy = max(0, (height - size.height) / 2)
        self.offset = CGSize(width: min(dx, max(-dx, offset.width)),
                             height: min(dy, max(-dy, offset.height)))
        transform = CGAffineTransform(a: width, b: 0, c: 0, d: height,
                                      tx: (size.width - width) / 2 + self.offset.width,
                                      ty: (size.height - height) / 2 + self.offset.height)
    }
}

enum WeeklyMapBand {
    case missing, neutral, below, met

    init(spend: Double?, roi: Double?, baseline: Double?) {
        guard let spend, spend > 0, let roi, roi.isFinite else { self = .missing; return }
        guard let baseline, baseline.isFinite else { self = .neutral; return }
        self = roi >= baseline ? .met : .below
    }

    var color: Color {
        switch self {
        case .missing: .gray.opacity(0.28)
        case .neutral: .blue
        case .below: .orange
        case .met: .teal
        }
    }
}

struct WeeklyCountryMap: View {
    let rows: [String: CategoryWeek]
    let estimatedCodes: Set<String>
    let baseline: Double?
    let selectedCode: String?
    let onSelect: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var canvasSize: CGSize = .zero
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var drag: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @State private var hovered: String?
    @State private var pointer: CGPoint = .zero

    var body: some View {
        if let world = WeeklyWorldGeometry.bundled {
            GeometryReader { proxy in
                plot(world, size: proxy.size)
            }
            .overlay(alignment: .bottomTrailing) {
                controls
                    .font(.caption)
                    .padding(6)
                    .onHover { isHovered in
                        if isHovered { hovered = nil }
                    }
            }
            .onChange(of: rows) { hovered = nil }
        }
    }

    private func band(_ code: String) -> WeeklyMapBand {
        WeeklyMapBand(spend: rows[code]?.spend, roi: rows[code]?.roi, baseline: baseline)
    }

    private func plot(_ world: WeeklyWorldGeometry, size: CGSize) -> some View {
        let scale = clamped(zoom * pinch)
        let viewport = WeeklyMapViewport(size: size, zoom: scale, offset: CGSize(
            width: offset.width * scale / zoom + drag.width,
            height: offset.height * scale / zoom + drag.height
        ))
        let active = hovered ?? selectedCode.flatMap { world.paths[$0] == nil ? nil : $0 }
        return ZStack {
            Canvas { context, _ in
                context.concatenate(viewport.transform)
                for (code, path) in world.paths {
                    context.fill(path, with: .color(band(code).color), style: FillStyle(eoFill: true))
                    context.stroke(path, with: .color(.primary.opacity(contrast == .increased ? 0.8 : 0.25)),
                                   lineWidth: 0.5 / max(1, viewport.transform.a))
                }
            }
            .opacity(active == nil ? 1 : (hovered == nil ? 0.55 : WeeklyMarkStyle.dimmedOpacity))
            if let active, let path = world.paths[active] {
                let shape = path.applying(viewport.transform)
                let anchor = UnitPoint(x: pointer.x / max(1, size.width),
                                       y: pointer.y / max(1, size.height))
                shape.fill(band(active).color, style: FillStyle(eoFill: true))
                    .overlay(shape.stroke(.primary, lineWidth: 1.5))
                    .scaleEffect(hovered == nil || reduceMotion ? 1 : 1.05,
                                 anchor: anchor)
                    .offset(y: hovered == nil || reduceMotion ? 0 : -2)
                    .id(active)
                    .transition(reduceMotion ? .identity : .scale(scale: 1 / 1.05, anchor: anchor))
            }
        }
        .animation(WeeklyMarkStyle.animation(reduceMotion: reduceMotion), value: hovered)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case let .active(point) = phase, drag == .zero, pinch == 1 {
                pointer = point
                hovered = hit(point, world, viewport)
            } else {
                hovered = nil
            }
        }
        .onChange(of: size, initial: true) { _, newSize in
            canvasSize = newSize
            offset = WeeklyMapViewport(size: newSize, zoom: zoom, offset: offset).offset
            hovered = nil
        }
        .gesture(pan(size).exclusively(before: SpatialTapGesture().onEnded { tap in
            if let code = hit(tap.location, world, viewport) { onSelect(code) }
        }))
        .simultaneousGesture(MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onChanged { _ in hovered = nil }
            .onEnded { value in setZoom(zoom * value.magnification) })
        .overlay(alignment: pointer.x < size.width / 2 ? .topTrailing : .topLeading) {
            if let hovered, let row = rows[hovered] {
                WeeklyMetricTooltip(name: WeeklyCountryCard.name(for: hovered), row: row,
                                    isEstimated: estimatedCodes.contains(hovered))
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .accessibilityRepresentation {
            ForEach(rows.keys.sorted(), id: \.self) { code in
                Button(WeeklyCountryCard.name(for: code)) { onSelect(code) }
                    .accessibilityValue("BI ROI \(rows[code]?.roi?.formatted() ?? "—")")
                    .accessibilityAddTraits(code == selectedCode ? .isSelected : [])
            }
        }
    }

    private func hit(_ point: CGPoint, _ world: WeeklyWorldGeometry, _ viewport: WeeklyMapViewport) -> String? {
        guard let code = world.countryCode(at: point.applying(viewport.transform.inverted())),
              rows[code] != nil else { return nil }
        return code
    }

    private func pan(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($drag) { value, state, _ in state = value.translation }
            .onChanged { _ in hovered = nil }
            .onEnded { value in
                offset = WeeklyMapViewport(size: size, zoom: zoom, offset: CGSize(
                    width: offset.width + value.translation.width,
                    height: offset.height + value.translation.height
                )).offset
            }
    }

    private func clamped(_ value: CGFloat) -> CGFloat { min(14, max(1, value)) }

    private func setZoom(_ value: CGFloat) {
        hovered = nil
        let next = clamped(value)
        let target = CGSize(width: offset.width * next / zoom, height: offset.height * next / zoom)
        offset = WeeklyMapViewport(size: canvasSize, zoom: next, offset: target).offset
        zoom = next
    }

    private var controls: some View {
        HStack(spacing: 6) {
            zoomControl
            resetZoomButton
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
    }

    @ViewBuilder
    private var zoomControl: some View {
        if #available(macOS 26, *) {
            HStack(spacing: 0) {
                glassZoomButton("缩小", systemImage: "minus", isEnabled: zoom > 1) {
                    setZoom(zoom / 1.5)
                }
                Divider()
                    .frame(height: 12)
                    .accessibilityHidden(true)
                glassZoomButton("放大", systemImage: "plus", isEnabled: zoom < 14) {
                    setZoom(zoom * 1.5)
                }
            }
            .glassEffect(.regular.interactive(), in: Capsule())
        } else {
            ControlGroup {
                Button("缩小", systemImage: "minus") { setZoom(zoom / 1.5) }
                    .disabled(zoom <= 1)
                    .help("缩小")
                Button("放大", systemImage: "plus") { setZoom(zoom * 1.5) }
                    .disabled(zoom >= 14)
                    .help("放大")
            }
            .controlGroupStyle(.navigation)
        }
    }

    private func glassZoomButton(_ title: String, systemImage: String, isEnabled: Bool,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.primary.opacity(isEnabled ? 1 : 0.3))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
        .help(title)
    }

    @ViewBuilder
    private var resetZoomButton: some View {
        if #available(macOS 26, *) {
            glassZoomButton("复位", systemImage: "arrow.counterclockwise", isEnabled: true) {
                setZoom(1)
            }
            .glassEffect(.regular.interactive(), in: Circle())
        } else {
            Button("复位", systemImage: "arrow.counterclockwise") { setZoom(1) }
                .buttonBorderShape(.circle)
                .buttonStyle(.bordered)
                .help("复位")
        }
    }
}

struct WeeklyCountryMapLegend: View {
    let baseline: Double?

    var body: some View {
        HStack(spacing: 10) {
            if let baseline {
                let threshold = baseline.formatted(.number.precision(.fractionLength(0...4)))
                key(.below, "< \(threshold)")
                key(.met, "≥ \(threshold)")
            } else {
                key(.neutral, "无 ROI 基准")
            }
            key(.missing, "缺值或无消费")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func key(_ band: WeeklyMapBand, _ label: String) -> some View {
        HStack(spacing: 3) {
            Circle().fill(band.color).frame(width: 8, height: 8)
            Text(label)
        }
    }
}
