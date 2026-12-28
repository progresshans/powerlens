import Foundation

enum PowerFlowDiagramState: Equatable, Sendable {
    case holding
    case directPower
    case charging
    case underpowered
    case discharging
    case unknown

}

enum PowerFlowEndpointRole: Equatable, Sendable {
    case input
    case system
    case battery
    case charge
    /// The USB-C ports supplying connected devices, drawn as one destination.
    case devices
}

struct PowerFlowEndpointModel: Equatable, Sendable {
    let role: PowerFlowEndpointRole
    let power: DisplayedPowerMeasurement?
    var watts: Double? { power?.watts }

    /// A device just plugged in whose power macOS has not reported yet.
    var isMeasuring = false
    var value: String {
        if isMeasuring {
            return L10n.text("flow.value.measuring")
        }
        return power?.formatted ?? L10n.text("common.none")
    }
}

struct PowerFlowRouteModel: Equatable, Sendable {
    let source: PowerFlowEndpointModel
    let target: PowerFlowEndpointModel
    let role: PowerFlowEndpointRole
}

enum PowerFlowConnectionStyle: Equatable, Sendable {
    case solid
    case hidden
}

/// Which routes the power flow shows and the value on each end. The popover
/// and Dashboard both draw from this model through `PowerFlowGraph`, so the
/// flow tests cover what is on screen.
struct PowerFlowPresentationModel: Equatable, Sendable {
    let state: PowerFlowDiagramState
    let connectionStyle: PowerFlowConnectionStyle
    let routes: [PowerFlowRouteModel]
    /// Set when connected devices are drawn as their own destination.
    let deviceSplit: PowerFlowDeviceSplit?
    /// The charger and the battery both supply the Mac and connected devices.
    /// Which source feeds which destination cannot be measured, so the flow
    /// gathers the sources into one strand and then divides it.
    let mergesSources: Bool

    var showsConnections: Bool {
        connectionStyle != .hidden
    }

    init(snapshot: TelemetrySnapshot) {
        self.init(snapshot: snapshot, readings: PowerFlowReadings(snapshot: snapshot))
    }

    init(snapshot: TelemetrySnapshot, readings: PowerFlowReadings) {
        // A connection requires a complete, balanced set of displayed values.
        state = readings.hasBalancedFlow ? readings.state : .unknown
        connectionStyle = readings.hasBalancedFlow ? .solid : .hidden
        deviceSplit = readings.deviceSplit
        let routes = Self.routes(readings, pending: snapshot.pendingPortOutputs ?? [])
        self.routes = routes
        mergesSources = readings.hasTwoSupplies && routes.contains { $0.target.role == .devices }
    }

    private static func routes(
        _ readings: PowerFlowReadings,
        pending: [PendingPortOutput]
    ) -> [PowerFlowRouteModel] {
        let system = endpoint(readings.macPower, role: .system)
        let input = endpoint(readings.inputPower, role: .input)
        let battery = endpoint(readings.batteryPower, role: readings.state == .charging ? .charge : .battery)

        // Every port supplying a device is one destination after the Mac, so
        // the battery keeps the bottom row and the flow stays small however
        // many devices are plugged in; the details list each one. Devices
        // still being measured, with none reporting yet, rest on a strand
        // that takes nothing off the Mac.
        var destinations = [system]
        if let devices = readings.deviceSplit?.devices {
            destinations.append(endpoint(devices, role: .devices))
        } else if !pending.isEmpty {
            destinations.append(PowerFlowEndpointModel(role: .devices, power: nil, isMeasuring: true))
        }

        guard readings.hasBalancedFlow else {
            let sourceRole: PowerFlowEndpointRole = readings.isExternalPower ? .input : .battery
            let source = endpoint(nil, role: sourceRole)
            return destinations.map { PowerFlowRouteModel(source: source, target: $0, role: sourceRole) }
        }

        switch readings.state {
        case .underpowered:
            // Keep a connected but idle charger visible. Only positive
            // supplies contribute links or take part in a merge.
            return [(input, PowerFlowEndpointRole.input), (battery, .battery)].flatMap { source, role in
                destinations.map { PowerFlowRouteModel(source: source, target: $0, role: role) }
            }
        case .discharging:
            return destinations.map { PowerFlowRouteModel(source: battery, target: $0, role: .battery) }
        case .charging:
            return destinations.map { PowerFlowRouteModel(source: input, target: $0, role: .input) }
                + [PowerFlowRouteModel(source: input, target: battery, role: .charge)]
        case .holding, .directPower, .unknown:
            return destinations.map { PowerFlowRouteModel(source: input, target: $0, role: .input) }
        }
    }

    private static func endpoint(_ power: DisplayedPowerMeasurement?, role: PowerFlowEndpointRole) -> PowerFlowEndpointModel {
        PowerFlowEndpointModel(role: role, power: power)
    }
}
