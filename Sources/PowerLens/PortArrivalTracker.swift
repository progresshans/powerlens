import Foundation

/// A USB device on a USB-C port that macOS has not reported power for yet.
struct PendingPortOutput: Codable, Equatable, Sendable {
    let portIndex: Int
    let deviceName: String
}

/// Remembers when a USB device appeared on each port, so the flow can show it
/// as being measured until macOS reports the port's power.
///
/// macOS publishes a port's first reading after it has averaged about a
/// minute of samples. A device still without a reading after `window` is
/// assumed to draw nothing from the Mac, such as a dock with its own power,
/// and stops being shown. A device that has reported power once is not shown
/// as pending again while it stays plugged in, and devices already plugged in
/// at the first read are not new arrivals. A port's label may change while a
/// hub's parts register, so a port counts as the same arrival until its USB
/// device is gone.
final class PortArrivalTracker: @unchecked Sendable {
    private struct Arrival {
        var deviceName: String
        let firstSeen: TimeInterval
        var hasReported: Bool
    }

    static let defaultWindow: TimeInterval = 90

    private let lock = NSLock()
    private let window: TimeInterval
    private let uptime: @Sendable () -> TimeInterval
    private var arrivals: [Int: Arrival] = [:]
    private var hasRead = false

    init(
        window: TimeInterval = PortArrivalTracker.defaultWindow,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.window = window
        self.uptime = uptime
    }

    /// Updates what is plugged in and returns the ports still being measured,
    /// in port order. Nil device names mean the read failed: what was known
    /// is kept.
    func pendingPorts(deviceNames: [Int: String]?, reportingPorts: Set<Int>) -> [PendingPortOutput] {
        lock.lock()
        defer { lock.unlock() }

        let now = uptime()
        if let deviceNames {
            // A port whose device was unplugged starts over.
            arrivals = arrivals.filter { deviceNames[$0.key] != nil }
            for (port, name) in deviceNames {
                if arrivals[port] == nil {
                    arrivals[port] = Arrival(deviceName: name, firstSeen: now, hasReported: !hasRead)
                } else {
                    arrivals[port]?.deviceName = name
                }
            }
            hasRead = true
        }
        for port in reportingPorts {
            arrivals[port]?.hasReported = true
        }

        return arrivals
            .filter { !$0.value.hasReported && now - $0.value.firstSeen < window }
            .sorted { $0.key < $1.key }
            .map { PendingPortOutput(portIndex: $0.key, deviceName: $0.value.deviceName) }
    }
}
