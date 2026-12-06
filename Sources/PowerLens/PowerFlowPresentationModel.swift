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
    let watts: Double?
    /// A device just plugged in whose power macOS has not reported yet.
    var isMeasuring = false
    var value: String {
        if isMeasuring {
            return L10n.text("flow.value.measuring")
        }
        return watts.map(Formatters.power) ?? L10n.text("common.none")
    }

}

struct PowerFlowRouteModel: Equatable, Sendable {
    let source: PowerFlowEndpointModel
    let target: PowerFlowEndpointModel
    let role: PowerFlowEndpointRole
}

/// The power one USB-C port supplies, as drawn in the flow.
struct PowerFlowPortShare: Equatable, Sendable {
    /// The port's `PortIndex`, or a negative position when macOS gave none.
    let id: Int
    let power: DisplayedPowerMeasurement

    var portIndex: Int? { id >= 0 ? id : nil }
}

/// The system reading divided into the Mac's own use and the power going out
/// through each USB-C port to connected devices.
struct PowerFlowDeviceSplit: Equatable, Sendable {
    let mac: DisplayedPowerMeasurement
    let ports: [PowerFlowPortShare]

    /// Everything the ports supply together.
    var devices: DisplayedPowerMeasurement {
        let ticks = ports.reduce(0) { $0 + ($1.power.watts * 10).rounded(.toNearestOrEven) }
        return DisplayedPowerMeasurement(watts: ticks / 10, isApproximate: false)
    }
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
        let deviceSplit = Self.deviceSplit(snapshot: snapshot, readings: readings)
        self.deviceSplit = deviceSplit
        let routes = Self.routes(readings, deviceSplit: deviceSplit, pending: snapshot.pendingPortOutputs ?? [])
        self.routes = routes
        mergesSources = readings.hasBalancedFlow && readings.state == .underpowered
            && routes.contains { $0.target.role == .devices }
    }

    /// The system reading includes power the ports supply, so the Mac's own
    /// share is the system reading minus port output.
    static func deviceSplit(
        snapshot: TelemetrySnapshot,
        readings: PowerFlowReadings
    ) -> PowerFlowDeviceSplit? {
        guard readings.hasBalancedFlow,
              let system = readings.systemPower,
              let outputs = snapshot.portPowerOutputs else {
            return nil
        }
        switch readings.state {
        case .discharging, .charging, .holding, .directPower, .underpowered:
            break
        case .unknown:
            return nil
        }
        // Each port is rounded on its own so the strands add up to the total
        // taken off the Mac. A port that rounds to 0 W draws no strand.
        let portTicks: [(id: Int, ticks: Double)] = outputs.enumerated().compactMap { offset, output in
            let ticks = (output.watts * 10).rounded(.toNearestOrEven)
            guard ticks.isFinite, ticks > 0 else {
                return nil
            }
            return (output.portIndex ?? -(offset + 1), ticks)
        }
        let deviceTicks = portTicks.reduce(0) { $0 + $1.ticks }
        let systemTicks = (system.watts * 10).rounded(.toNearestOrEven)
        // A port can report its last reading for a minute after its device is
        // unplugged, while the system reading has already dropped. Such a
        // reading cannot take the whole system reading.
        guard deviceTicks.isFinite, deviceTicks > 0, deviceTicks < systemTicks else {
            return nil
        }
        return PowerFlowDeviceSplit(
            mac: DisplayedPowerMeasurement(watts: (systemTicks - deviceTicks) / 10, isApproximate: true),
            ports: portTicks.map {
                PowerFlowPortShare(
                    id: $0.id,
                    power: DisplayedPowerMeasurement(watts: $0.ticks / 10, isApproximate: false)
                )
            }
        )
    }

    /// What the Mac itself uses: its share of the flow when connected devices
    /// are drawn separately, otherwise the whole system reading. Live readouts
    /// use it so they agree with the Mac node in the flow.
    static func macPower(
        snapshot: TelemetrySnapshot,
        readings: PowerFlowReadings
    ) -> DisplayedPowerMeasurement? {
        deviceSplit(snapshot: snapshot, readings: readings)?.mac ?? readings.systemPower
    }

    private static func routes(
        _ readings: PowerFlowReadings,
        deviceSplit: PowerFlowDeviceSplit?,
        pending: [PendingPortOutput]
    ) -> [PowerFlowRouteModel] {
        let system = endpoint(deviceSplit?.mac ?? readings.systemPower, role: .system)
        guard readings.hasBalancedFlow else {
            let sourceRole: PowerFlowEndpointRole = readings.isExternalPower ? .input : .battery
            let source = endpoint(nil, role: sourceRole)
            return [PowerFlowRouteModel(source: source, target: system, role: sourceRole)]
        }
        let input = endpoint(readings.inputPower, role: .input)
        let battery = endpoint(readings.batteryPower, role: readings.state == .charging ? .charge : .battery)

        // Every port supplying a device is one destination after the Mac, so
        // the battery keeps the bottom row and the flow stays small however
        // many devices are plugged in; the details list each one. Devices
        // still being measured, with none reporting yet, rest on a strand
        // that takes nothing off the Mac.
        var destinations = [system]
        if let devices = deviceSplit?.devices {
            destinations.append(PowerFlowEndpointModel(role: .devices, watts: devices.watts))
        } else if !pending.isEmpty {
            destinations.append(PowerFlowEndpointModel(role: .devices, watts: nil, isMeasuring: true))
        }

        switch readings.state {
        case .underpowered:
            // Both sources reach every destination. `mergesSources` draws them
            // gathered into one strand when there is more than one destination.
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
        PowerFlowEndpointModel(role: role, watts: power?.watts)
    }
}
