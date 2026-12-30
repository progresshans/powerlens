import Foundation

/// A USB device on a USB-C port that macOS has not reported power for yet.
struct PendingPortOutput: Codable, Equatable, Sendable {
    let portIndex: Int
    let deviceName: String
}

/// USB enumeration updates before macOS's once-a-minute power report, so a new
/// connection must not inherit the previous connection's measurement. A port's
/// own sensor is always current and takes the place of that report.
final class PortArrivalTracker: @unchecked Sendable {
    private struct Arrival {
        var connection: USBPortConnection
        let firstSeen: TimeInterval
        var hasReported: Bool
    }

    static let defaultWindow: TimeInterval = 90

    private let lock = NSLock()
    private let window: TimeInterval
    private let uptime: @Sendable () -> TimeInterval
    private var arrivals: [Int: Arrival] = [:]
    private var lastSamples: [Int: PortPowerReport.Sample] = [:]
    private var stalePorts: Set<Int> = []
    private var hasRead = false
    /// Set once any port's sensor has read a voltage on this Mac. Until then,
    /// 0 V cannot tell an idle port from a sensor that does not work.
    private var trustsSensors = false

    init(
        window: TimeInterval = PortArrivalTracker.defaultWindow,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.window = window
        self.uptime = uptime
    }

    func resolve(
        connections: [Int: USBPortConnection]?,
        report: PortPowerReport,
        live: [Int: LivePortReading] = [:],
        portsTakingPowerIn: Set<Int> = []
    ) -> (outputs: [PortPowerOutput], pending: [PendingPortOutput], reportedPorts: Set<Int>) {
        lock.lock()
        defer { lock.unlock() }

        let now = uptime()
        if let connections {
            updateConnections(connections, now: now)
        }

        if report.isComplete {
            let present = Set(report.samples.compactMap(\.portIndex))
            lastSamples = lastSamples.filter { present.contains($0.key) }
            stalePorts.formIntersection(present)
        }
        var reportedPorts = Set<Int>()
        var outputs = report.samples.compactMap { sample -> PortPowerOutput? in
            guard let port = sample.portIndex else {
                return sample.watts > 0 ? sample.output(named: nil) : nil
            }
            if stalePorts.contains(port), let previous = lastSamples[port], sample.isSameMeasurement(as: previous) {
                return nil
            }
            stalePorts.remove(port)
            lastSamples[port] = sample
            arrivals[port]?.hasReported = true
            // An explicit zero completes the measurement without adding a
            // device row or a strand to the live power diagram.
            reportedPorts.insert(port)
            guard sample.watts > 0 else { return nil }
            return sample.output(named: connections?[port]?.label)
        }

        if live.values.contains(where: \.isSupplying) { trustsSensors = true }
        if trustsSensors {
            // macOS can still list a device that was just unplugged.
            outputs.removeAll { $0.portIndex.map { live[$0] != nil } ?? false }
            reportedPorts.subtract(live.keys)
        }
        for (port, reading) in live.sorted(by: { $0.key < $1.key }) where reading.isSupplying {
            arrivals[port]?.hasReported = true
            reportedPorts.insert(port)
            let output = reading.output(port: port, named: connections?[port]?.label)
            if output.watts > 0 { outputs.append(output) }
        }
        // A port that takes power in sends nothing out. macOS's report for it
        // can only describe the device that was there before.
        for port in portsTakingPowerIn where live[port]?.isSupplying != true {
            outputs.removeAll { $0.portIndex == port }
            arrivals[port]?.hasReported = true
            reportedPorts.insert(port)
        }

        let pending = arrivals
            .filter { !$0.value.hasReported && now - $0.value.firstSeen < window }
            .sorted { $0.key < $1.key }
            .compactMap { port, arrival in
                arrival.connection.label.map { PendingPortOutput(portIndex: port, deviceName: $0) }
            }
        return (outputs, pending, reportedPorts)
    }

    private func updateConnections(_ connections: [Int: USBPortConnection], now: TimeInterval) {
        for (port, arrival) in arrivals where connections[port]?.sharesDevice(with: arrival.connection) != true {
            arrivals[port] = nil
            if lastSamples[port] != nil { stalePorts.insert(port) }
        }
        for (port, connection) in connections {
            if arrivals[port] != nil {
                arrivals[port]?.connection = connection
            } else {
                // Power-only devices can leave a record without a USB name.
                if hasRead, lastSamples[port] != nil { stalePorts.insert(port) }
                arrivals[port] = Arrival(connection: connection, firstSeen: now, hasReported: !hasRead)
            }
        }
        hasRead = true
    }
}
