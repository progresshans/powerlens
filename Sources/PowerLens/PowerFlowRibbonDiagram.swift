import SwiftUI

/// Power flow drawn as soft, rounded strands: each starts just past its
/// source label, bends gently to its destination, and fades from the source
/// hue to the destination hue. Width follows watts, but softly.
struct PowerFlowRibbonDiagram: View {
    enum Style {
        case compact
        case large

        var metrics: PowerFlowRibbonLayout.Metrics {
            switch self {
            case .compact: .compact
            case .large: .large
            }
        }
    }

    let graph: PowerFlowGraph
    let style: Style
    var notes: [PowerFlowGraph.Endpoint: String] = [:]
    var batteryLevel: Double?
    var tooltip: String?

    @State private var labelWidths: [PowerFlowGraph.Endpoint: CGFloat] = [:]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.flowLightIsActive) private var flowLightIsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The moving light runs only in a visible popover, and never when the
    /// person asked for less motion.
    private var showsFlowLight: Bool {
        flowLightIsActive && !reduceMotion
    }

    private var height: CGFloat {
        let rows = max(graph.sources.count, graph.destinations.count)
        switch style {
        // Each row past the second adds the same room as the second did.
        case .compact: return rows > 1 ? 104 + CGFloat(rows - 2) * 44 : 60
        case .large: return rows > 1 ? 200 + CGFloat(rows - 2) * 70 : 120
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: style == .large ? 13 : 10) {
            diagram
            if graph.hasPartialUSB {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.text("flow.note.partialUSB"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(style == .large ? .callout : .subheadline)
            }
        }
        .contentShape(Rectangle())
        .modifier(OptionalTooltip(text: tooltip))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var diagram: some View {
        GeometryReader { proxy in
            let layout = PowerFlowRibbonLayout(
                graph: graph,
                size: proxy.size,
                metrics: style.metrics,
                labelWidths: labelWidths
            )

            ZStack(alignment: .topLeading) {
                // Strands glide only when the routes change, like a charger
                // being plugged in. New watts every refresh land without
                // animating: each animated frame redraws the whole window, and
                // a refresh every few seconds would keep it busy. A resize
                // follows the window's own motion so strands and labels stay
                // together.
                ZStack(alignment: .topLeading) {
                    // Two wide, faint passes make the halo. A real blur would
                    // be re-rasterized on the CPU every time the flow updates.
                    let glow = colorScheme == .dark ? 0.38 : 0.22
                    StrandPass(ribbons: layout.ribbons, canvas: proxy.size, widthScale: 2.6)
                        .opacity(glow * 0.45)
                    StrandPass(ribbons: layout.ribbons, canvas: proxy.size, widthScale: 1.7)
                        .opacity(glow * 0.7)
                    StrandPass(ribbons: layout.ribbons, canvas: proxy.size, widthScale: 1)
                }
                // Gradients render on the GPU instead of being re-rasterized
                // on the CPU whenever anything nearby redraws.
                .drawingGroup()
                .animation(reduceMotion ? nil : .smooth(duration: 0.6), value: graph.structure)

                if showsFlowLight {
                    FlowLights(ribbons: layout.ribbons.filter { !$0.isResting })
                }

                ForEach(Array(graph.sources.enumerated()), id: \.element.endpoint) { index, node in
                    measuredLabel(node, alignment: .leading)
                        .frame(width: proxy.size.width, alignment: .leading)
                        .position(x: proxy.size.width / 2, y: layout.sourceCenters[index])
                }

                ForEach(Array(graph.destinations.enumerated()), id: \.element.endpoint) { index, node in
                    measuredLabel(node, alignment: .trailing)
                        .frame(width: proxy.size.width, alignment: .trailing)
                        .position(x: proxy.size.width / 2, y: layout.destinationCenters[index])
                }
            }
        }
        .frame(height: height)
    }

    /// Reports the width of the label's name and reading, so the strand can
    /// start right beside them. A Dashboard note under them may run on past
    /// that line, below the strand, instead of pushing every strand on its
    /// side further away.
    private func measuredLabel(_ node: PowerFlowGraph.Node, alignment: HorizontalAlignment) -> some View {
        let isLarge = style == .large
        return VStack(alignment: alignment, spacing: isLarge ? 4 : 1) {
            endpointHeading(node, alignment: alignment)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    labelWidths[node.endpoint] = width
                }

            if isLarge, let note = notes[node.endpoint] {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .fixedSize()
    }

    /// The name with its icon, and the reading.
    @ViewBuilder
    private func endpointHeading(_ node: PowerFlowGraph.Node, alignment: HorizontalAlignment) -> some View {
        let isLarge = style == .large
        VStack(alignment: alignment, spacing: isLarge ? 4 : 1) {
            HStack(spacing: isLarge ? 6 : 4) {
                if alignment == .leading {
                    icon(for: node)
                    title(for: node)
                } else {
                    title(for: node)
                    icon(for: node)
                }
            }

            if isLarge {
                // The dashboard sets new readings without motion: in its large
                // window even a Core Animation roll tripled measured energy.
                Text(node.value)
                    .font(.title.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                // `.headline`, rolling to each new reading.
                RollingNumberText(node.value, size: 13, weight: .bold)
            }
        }
    }

    private func icon(for node: PowerFlowGraph.Node) -> some View {
        Image(systemName: symbol(for: node.endpoint))
            .font(.system(size: style == .large ? 13 : 11, weight: .semibold))
            .foregroundStyle(Self.tint(node.endpoint))
    }

    private func title(for node: PowerFlowGraph.Node) -> some View {
        Text(Self.title(node.endpoint))
            .font(style == .large ? .callout.weight(.medium) : .subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func symbol(for endpoint: PowerFlowGraph.Endpoint) -> String {
        switch endpoint {
        case .charger:
            "powerplug.fill"
        case .battery:
            BatterySymbol.name(level: batteryLevel, isCharging: graph.state == .charging)
        case .mac:
            "laptopcomputer"
        case .devices:
            "cable.connector"
        case .merge, .split:
            ""
        }
    }

    var accessibilityText: String {
        var parts = [L10n.text("ui.section.flow")]
        for node in graph.sources + graph.destinations {
            parts.append("\(Self.title(node.endpoint)) \(node.bound?.spoken ?? node.value)")
        }
        if graph.hasPartialUSB { parts.append(L10n.text("flow.note.partialUSB")) }
        return parts.joined(separator: ", ")
    }

    static func title(_ endpoint: PowerFlowGraph.Endpoint) -> String {
        switch endpoint {
        case .charger: L10n.text("flow.node.charger")
        case .battery: L10n.text("flow.node.battery")
        case .mac: L10n.text("flow.node.mac")
        case .devices: L10n.text("flow.node.devices")
        case .merge, .split: ""
        }
    }

    static func tint(_ endpoint: PowerFlowGraph.Endpoint) -> Color {
        switch endpoint {
        case .charger: LensPalette.charger
        case .battery: LensPalette.battery
        case .mac: LensPalette.mac
        case .devices: LensPalette.devices
        // The gathered strand carries everything the Mac draws.
        case .merge, .split: LensPalette.mac
        }
    }

    /// A gentle S-curve: leaves the source level, eases across, and arrives
    /// level at the destination.
    nonisolated static func path(from start: CGPoint, to end: CGPoint) -> Path {
        let curve = FlowCurveGeometry(start: start, end: end)
        var path = Path()
        path.move(to: start)
        path.addCurve(to: end, control1: curve.control1, control2: curve.control2)
        return path
    }
}

/// Every strand stroked at one width. Strands are flattened together before
/// the pass's opacity applies, so where they overlap, as a split leaves the
/// charger, the halo reads as one strand's instead of doubling up. Halo passes
/// leave out resting routes.
private struct StrandPass: View {
    let ribbons: [PowerFlowRibbonLayout.Ribbon]
    let canvas: CGSize
    let widthScale: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(widthScale > 1 ? ribbons.filter { !$0.isResting } : ribbons) { ribbon in
                RibbonStrand(ribbon: ribbon, canvas: canvas, widthScale: widthScale)
                    .transition(.opacity)
            }
        }
        .compositingGroup()
    }
}

/// One strand at one width: a rounded stroke fading from the source hue to the
/// destination hue, or a dotted line when the route is resting.
private struct RibbonStrand: View {
    let ribbon: PowerFlowRibbonLayout.Ribbon
    let canvas: CGSize
    let widthScale: CGFloat

    var body: some View {
        let curve = FlowCurve(start: ribbon.start, end: ribbon.end)

        if ribbon.isResting {
            curve.stroke(
                Color.secondary.opacity(0.4),
                style: StrokeStyle(lineWidth: ribbon.width, lineCap: .round, dash: [0.1, ribbon.width * 3.5])
            )
        } else {
            // The hue changes left to right only, so strands that share a
            // stretch have the same colour wherever they overlap.
            let gradient = LinearGradient(
                stops: [
                    .init(color: PowerFlowRibbonDiagram.tint(ribbon.from), location: ribbon.blendStart),
                    .init(color: PowerFlowRibbonDiagram.tint(ribbon.to), location: ribbon.blendEnd),
                ],
                startPoint: UnitPoint(x: unitX(ribbon.start.x), y: 0.5),
                endPoint: UnitPoint(x: unitX(ribbon.end.x), y: 0.5)
            )
            curve.stroke(gradient, style: StrokeStyle(lineWidth: ribbon.width * widthScale, lineCap: .round))
        }
    }

    private func unitX(_ x: CGFloat) -> CGFloat {
        canvas.width > 0 ? x / canvas.width : 0
    }
}

/// Short glints travelling from source to destination. Core Animation runs
/// them in the render server, so the app does no work per frame.
private struct FlowLights: NSViewRepresentable {
    let ribbons: [PowerFlowRibbonLayout.Ribbon]

    func makeNSView(context: Context) -> FlowLightsView {
        FlowLightsView()
    }

    func updateNSView(_ view: FlowLightsView, context: Context) {
        view.update(ribbons: ribbons)
    }
}

/// Each glint is a few stroked copies of its strand's curve sharing one
/// moving head. Longer copies are fainter, so together they fade from tail to
/// head. Every glint runs on one clock, so a split leaves the charger together
/// and a merge reaches the Mac together.
///
/// Each copy is one layer holding that copy of every glint. While strands
/// share a stretch, as a split leaves the charger, each copy is flattened
/// before its opacity applies, so the glints read as one light instead of
/// doubling up. Flattening costs the render server an offscreen pass per copy
/// on every frame, so it stays off when no strands overlap, and the lap's
/// fade multiplies into each copy rather than flattening them all again.
final class FlowLightsView: NSView {
    private static let period: CFTimeInterval = 2.6
    /// Fraction of the curve each copy covers, with its opacity.
    private static let trails: [(length: Double, opacity: Float)] = [(0.26, 0.3), (0.17, 0.35), (0.09, 0.55)]
    private static let haloOpacity: Float = 0.22

    /// Fades every glint in and out over each lap. Attached only while there
    /// are glints, so an empty view runs no animation.
    private let lights = CALayer()
    /// The halo, then one layer per trail copy.
    private let copies: [CALayer]
    /// Each strand's strokes, one per copy.
    private var strokes: [String: [CAShapeLayer]] = [:]

    override var isFlipped: Bool { true }

    init() {
        copies = ([Self.haloOpacity] + Self.trails.map(\.opacity)).map { opacity in
            let layer = CALayer()
            layer.opacity = opacity
            layer.allowsGroupOpacity = false
            return layer
        }
        super.init(frame: .zero)
        wantsLayer = true
        lights.allowsGroupOpacity = false
        copies.forEach(lights.addSublayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The flattened copies are sized to the view, which holds every curve.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lights.frame = CGRect(origin: .zero, size: newSize)
        copies.forEach { $0.frame = lights.bounds }
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        strokes.values.joined().forEach { $0.contentsScale = scale }
    }

    func update(ribbons: [PowerFlowRibbonLayout.Ribbon]) {
        guard let host = layer else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let liveIDs = Set(ribbons.map(\.id))
        for (id, layers) in strokes where !liveIDs.contains(id) {
            layers.forEach { $0.removeFromSuperlayer() }
            strokes[id] = nil
        }

        let lengths = [Self.trails[0].length] + Self.trails.map(\.length)
        for ribbon in ribbons {
            let path = PowerFlowRibbonDiagram.path(from: ribbon.start, to: ribbon.end).cgPath
            let coreWidth = max(1.5, ribbon.width * 0.42)
            let widths = [ribbon.width * 1.3] + Self.trails.map { _ in coreWidth }
            if let existing = strokes[ribbon.id] {
                for (stroke, width) in zip(existing, widths) {
                    stroke.path = path
                    stroke.lineWidth = width
                }
                continue
            }
            strokes[ribbon.id] = copies.indices.map { index in
                let stroke = makeStroke(path: path, width: widths[index], length: lengths[index])
                copies[index].addSublayer(stroke)
                return stroke
            }
        }

        let overlaps = Set(ribbons.map(\.from)).count < ribbons.count
            || Set(ribbons.map(\.to)).count < ribbons.count
        copies.forEach { $0.allowsGroupOpacity = overlaps }

        if strokes.isEmpty {
            lights.removeFromSuperlayer()
        } else if lights.superlayer !== host {
            lights.add(Self.fadeAnimation(), forKey: "fade")
            host.addSublayer(lights)
        }
    }

    private func makeStroke(path: CGPath, width: CGFloat, length: Double) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.path = path
        layer.fillColor = nil
        layer.strokeColor = NSColor.white.cgColor
        layer.lineWidth = width
        layer.lineCap = .round
        layer.strokeStart = 0
        layer.strokeEnd = 0
        layer.contentsScale = window?.backingScaleFactor ?? 2
        layer.add(Self.travelAnimation(length: length), forKey: "travel")
        return layer
    }

    /// The head runs from 0 to 1 + the longest trail, so every copy leaves the
    /// curve before the next lap.
    private static func travelAnimation(length: Double) -> CAAnimation {
        let travel = 1 + trails[0].length

        let end = CAKeyframeAnimation(keyPath: "strokeEnd")
        end.values = [0, 1, 1]
        end.keyTimes = [0, NSNumber(value: 1 / travel), 1]

        let start = CAKeyframeAnimation(keyPath: "strokeStart")
        start.values = [0, 0, 1, 1]
        start.keyTimes = [0, NSNumber(value: length / travel), NSNumber(value: min(1, (1 + length) / travel)), 1]

        return lap([end, start])
    }

    /// Eases in at the source and out at the destination.
    private static func fadeAnimation() -> CAAnimation {
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.2, 0.65, 0.95]
        return lap([fade])
    }

    private static func lap(_ animations: [CAAnimation]) -> CAAnimation {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = period
        group.repeatCount = .infinity
        group.isRemovedOnCompletion = false
        // Every glint starts its lap at the same moment, even ones added later.
        let now = CACurrentMediaTime()
        group.beginTime = now - now.truncatingRemainder(dividingBy: period)
        return group
    }
}

/// Animatable so strands glide to new positions when the flow changes.
private struct FlowCurve: Shape {
    var start: CGPoint
    var end: CGPoint

    var animatableData: AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData> {
        get { AnimatablePair(start.animatableData, end.animatableData) }
        set {
            start.animatableData = newValue.first
            end.animatableData = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        PowerFlowRibbonDiagram.path(from: start, to: end)
    }
}

private struct OptionalTooltip: ViewModifier {
    let text: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let text {
            content.help(text)
        } else {
            content
        }
    }
}
