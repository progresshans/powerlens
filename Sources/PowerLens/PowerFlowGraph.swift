import Foundation

/// The flow drawn by `PowerFlowRibbonDiagram`: sources on the left, the places
/// the power goes on the right, and one link per route sized by watts.
///
/// Built from `PowerFlowPresentationModel`, which decides the routes and the
/// value on each end; this type only lays them out as nodes and links.
struct PowerFlowGraph: Equatable, Sendable {
    enum Endpoint: Hashable, Sendable {
        case charger
        case battery
        case mac
        /// The USB-C ports supplying connected devices.
        case devices
        /// Where the charger's and the battery's strands gather, and where the
        /// gathered strand divides among the destinations. Not drawn as nodes.
        case merge
        case split
    }

    struct Node: Equatable, Sendable {
        let endpoint: Endpoint
        let watts: Double?
        let value: String
        let bound: DisplayedPowerMeasurement.Bound?
    }

    var hasPartialUSB: Bool { destinations.contains { $0.endpoint == .devices && $0.bound != nil } }

    struct Link: Equatable, Sendable {
        let from: Endpoint
        let to: Endpoint
        let watts: Double
    }

    /// Which routes are drawn, ignoring the watts on them.
    struct Structure: Equatable, Sendable {
        let state: PowerFlowDiagramState
        let sources: [Endpoint]
        let destinations: [Endpoint]
    }

    let state: PowerFlowDiagramState
    let sources: [Node]
    let destinations: [Node]
    let links: [Link]

    var structure: Structure {
        Structure(state: state, sources: sources.map(\.endpoint), destinations: destinations.map(\.endpoint))
    }

    init(state: PowerFlowDiagramState, sources: [Node], destinations: [Node], links: [Link]) {
        self.state = state
        self.sources = sources
        self.destinations = destinations
        self.links = links
    }

    init(model: PowerFlowPresentationModel) {
        func endpoint(_ role: PowerFlowEndpointRole) -> Endpoint {
            switch role {
            case .input: .charger
            case .battery, .charge: .battery
            case .system: .mac
            case .devices: .devices
            }
        }
        func node(_ model: PowerFlowEndpointModel) -> Node {
            Node(endpoint: endpoint(model.role), watts: model.watts, value: model.value, bound: model.power?.bound)
        }

        var sources: [Node] = []
        var destinations: [Node] = []
        for route in model.routes {
            let source = node(route.source)
            let target = node(route.target)
            if !sources.contains(where: { $0.endpoint == source.endpoint }) {
                sources.append(source)
            }
            if !destinations.contains(where: { $0.endpoint == target.endpoint }) {
                destinations.append(target)
            }
        }

        state = model.state
        self.sources = sources
        self.destinations = destinations
        // Unbalanced readings keep their known values but draw no routes.
        guard model.showsConnections else {
            links = []
            return
        }
        if model.mergesSources {
            // Each source runs into the gathered strand with what it supplies,
            // and each destination leaves it with what it uses. A destination
            // still being measured has no watts and draws no link.
            let into = sources.compactMap { node in
                node.watts.flatMap { $0 > 0 ? Link(from: node.endpoint, to: .merge, watts: $0) : nil }
            }
            let out = destinations.compactMap { node in
                node.watts.flatMap { $0 > 0 ? Link(from: .split, to: node.endpoint, watts: $0) : nil }
            }
            // Displayed values are whole tenths, so their sum is kept to one too.
            let total = (into.reduce(0) { $0 + $1.watts } * 10).rounded() / 10
            links = into + (total > 0 ? [Link(from: .merge, to: .split, watts: total)] : []) + out
            return
        }
        links = model.routes.compactMap { route in
            // A split shares its source and a merge shares its target, so the
            // smaller end is the power carried by this route.
            guard let sourceWatts = route.source.watts, let targetWatts = route.target.watts else {
                return nil
            }
            let watts = min(sourceWatts, targetWatts)
            guard watts > 0 else {
                return nil
            }
            return Link(from: endpoint(route.source.role), to: endpoint(route.target.role), watts: watts)
        }
    }
}

/// The S-curve every strand follows: it leaves its start level, eases across,
/// and arrives level at its end. `PowerFlowRibbonDiagram` strokes it, and the
/// layout samples it to find where strands part.
struct FlowCurveGeometry: Sendable {
    let start: CGPoint
    let end: CGPoint
    let control1: CGPoint
    let control2: CGPoint

    init(start: CGPoint, end: CGPoint) {
        let reach = max(12, (end.x - start.x) * 0.5)
        self.start = start
        self.end = end
        control1 = CGPoint(x: start.x + reach, y: start.y)
        control2 = CGPoint(x: end.x - reach, y: end.y)
    }

    func point(at t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(
            x: a * start.x + b * control1.x + c * control2.x + d * end.x,
            y: a * start.y + b * control1.y + c * control2.y + d * end.y
        )
    }

    /// The curve's height where it crosses `x`, found by bisection: x only
    /// grows along the curve.
    func y(atX x: CGFloat) -> CGFloat {
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if point(at: mid).x < x {
                low = mid
            } else {
                high = mid
            }
        }
        return point(at: (low + high) / 2).y
    }
}

/// Where each label and ribbon sits for a given canvas size. Pure geometry so
/// the widths and anchors can be checked without rendering.
///
/// Ribbons are rounded strokes. Every strand on a side starts or ends on one
/// line, just past the widest label there, so the two strands of a split run
/// the same length whatever their labels say. A label's width is its name and
/// reading; a Dashboard note below them can run on under the strand. Width
/// grows with the square root of watts, so a 40W flow reads heavier than a 5W
/// one without becoming a slab.
struct PowerFlowRibbonLayout: Equatable, Sendable {
    struct Metrics: Equatable, Sendable {
        /// Label width assumed until the real one has been measured.
        let labelWidth: CGFloat
        /// Space between a label and the rounded end of its ribbon.
        let gap: CGFloat
        let minWidth: CGFloat
        let widthPerRootWatt: CGFloat
        let maxWidth: CGFloat

        static let compact = Metrics(labelWidth: 56, gap: 12, minWidth: 3, widthPerRootWatt: 0.9, maxWidth: 9)
        static let large = Metrics(labelWidth: 140, gap: 20, minWidth: 4, widthPerRootWatt: 1.4, maxWidth: 14)

        func width(for watts: Double) -> CGFloat {
            min(maxWidth, minWidth + CGFloat(max(0, watts)).squareRoot() * widthPerRootWatt)
        }
    }

    struct Ribbon: Equatable, Sendable, Identifiable {
        let from: PowerFlowGraph.Endpoint
        let to: PowerFlowGraph.Endpoint
        let start: CGPoint
        let end: CGPoint
        let width: CGFloat
        /// Nothing could be measured on this route yet. Drawn as a quiet
        /// dotted line.
        let isResting: Bool
        /// Where the colour turns from the source hue to the destination hue,
        /// as fractions of the run from `start.x` to `end.x`. Strands that
        /// leave one source together keep its hue until they part, and strands
        /// that meet at one destination arrive in its hue where they join, so
        /// a shared stretch reads as one strand instead of two layers.
        var blendStart: CGFloat = 0
        var blendEnd: CGFloat = 1

        var id: String { "\(from)-\(to)" }

        /// How far along the run from `start.x` to `end.x` the point `x` is.
        func fraction(atX x: CGFloat) -> CGFloat {
            guard end.x > start.x else {
                return 0
            }
            return min(1, max(0, (x - start.x) / (end.x - start.x)))
        }
    }

    static let restingWidth: CGFloat = 2

    let sourceCenters: [CGFloat]
    let destinationCenters: [CGFloat]
    let ribbons: [Ribbon]

    init(
        graph: PowerFlowGraph,
        size: CGSize,
        metrics: Metrics,
        labelWidths: [PowerFlowGraph.Endpoint: CGFloat] = [:]
    ) {
        // Rows sit in equal bands: one in the middle, two at a quarter and
        // three quarters, three at a sixth, a half, and five sixths.
        func centers(_ count: Int) -> [CGFloat] {
            let count = max(1, count)
            return (0..<count).map { size.height * (CGFloat($0) + 0.5) / CGFloat(count) }
        }
        func labelWidth(_ endpoint: PowerFlowGraph.Endpoint) -> CGFloat {
            min(labelWidths[endpoint] ?? metrics.labelWidth, size.width * 0.38)
        }
        // The widest label on each side sets one line for all its strands.
        // Each label keeps its place, so a narrower one sits a little further
        // from its strand.
        let sourceEdge = graph.sources.map { labelWidth($0.endpoint) }.max() ?? metrics.labelWidth
        let destinationEdge = graph.destinations.map { labelWidth($0.endpoint) }.max() ?? metrics.labelWidth

        let sourceCenters = centers(graph.sources.count)
        let destinationCenters = centers(graph.destinations.count)
        self.sourceCenters = sourceCenters
        self.destinationCenters = destinationCenters

        // The gathered strand runs level through the middle third of the run
        // between the two label lines.
        let leftX = sourceEdge + metrics.gap
        let rightX = size.width - destinationEdge - metrics.gap
        let mergePoint = CGPoint(x: leftX + (rightX - leftX) / 3, y: size.height / 2)
        let splitPoint = CGPoint(x: leftX + (rightX - leftX) * 2 / 3, y: size.height / 2)

        func start(_ endpoint: PowerFlowGraph.Endpoint) -> CGPoint? {
            switch endpoint {
            case .merge: return mergePoint
            case .split: return splitPoint
            default:
                return graph.sources.firstIndex { $0.endpoint == endpoint }.map {
                    CGPoint(x: leftX, y: sourceCenters[$0])
                }
            }
        }
        func end(_ endpoint: PowerFlowGraph.Endpoint) -> CGPoint? {
            switch endpoint {
            case .merge: return mergePoint
            case .split: return splitPoint
            default:
                return graph.destinations.firstIndex { $0.endpoint == endpoint }.map {
                    CGPoint(x: rightX, y: destinationCenters[$0])
                }
            }
        }

        var ribbons = Self.blended(graph.links.compactMap { link -> Ribbon? in
            guard let start = start(link.from), let end = end(link.to) else {
                return nil
            }
            return Ribbon(from: link.from, to: link.to, start: start, end: end, width: metrics.width(for: link.watts), isResting: false)
        })

        // A port still being measured rests until its first reading arrives.
        func isMeasuredPort(_ node: PowerFlowGraph.Node) -> Bool {
            node.endpoint == .devices && node.watts == nil
        }
        // Resting strands leave the split when the sources are gathered.
        let supply = graph.sources.first { ($0.watts ?? 0) > 0 } ?? graph.sources.first
        let restingFrom = graph.links.contains { $0.from == .split } ? .split : supply?.endpoint
        if let source = restingFrom, let origin = start(source) {
            for destination in graph.destinations
            where (graph.state == .unknown || isMeasuredPort(destination))
                && !ribbons.contains(where: { $0.to == destination.endpoint }) {
                guard let end = end(destination.endpoint) else {
                    continue
                }
                ribbons.append(Ribbon(
                    from: source,
                    to: destination.endpoint,
                    start: origin,
                    end: end,
                    width: Self.restingWidth,
                    isResting: true
                ))
            }
        }
        self.ribbons = ribbons
    }

    /// Sets where each strand turns colour. Strands from one source keep its
    /// hue until they part, and strands into one destination take its hue
    /// where they join.
    private static func blended(_ ribbons: [Ribbon]) -> [Ribbon] {
        ribbons.map { ribbon in
            var ribbon = ribbon
            for other in ribbons where other.id != ribbon.id {
                if other.from == ribbon.from {
                    let parted = boundary(ribbon, other, apartAfter: true)
                    ribbon.blendStart = max(ribbon.blendStart, ribbon.fraction(atX: parted))
                }
                if other.to == ribbon.to {
                    let joined = boundary(ribbon, other, apartAfter: false)
                    ribbon.blendEnd = min(ribbon.blendEnd, ribbon.fraction(atX: joined))
                }
            }
            ribbon.blendEnd = max(ribbon.blendEnd, ribbon.blendStart)
            return ribbon
        }
    }

    /// The x where two strands' strokes part or meet. They touch while their
    /// centre lines are closer than half their widths added together. A split
    /// starts together and comes apart (`apartAfter`); a merge starts apart and
    /// comes together.
    private static func boundary(_ a: Ribbon, _ b: Ribbon, apartAfter: Bool) -> CGFloat {
        let curveA = FlowCurveGeometry(start: a.start, end: a.end)
        let curveB = FlowCurveGeometry(start: b.start, end: b.end)
        let touching = (a.width + b.width) / 2
        var low = max(a.start.x, b.start.x)
        var high = min(a.end.x, b.end.x)
        guard high > low else {
            return low
        }
        for _ in 0..<24 {
            let mid = (low + high) / 2
            let isApart = abs(curveA.y(atX: mid) - curveB.y(atX: mid)) >= touching
            if isApart == apartAfter {
                high = mid
            } else {
                low = mid
            }
        }
        return (low + high) / 2
    }
}
