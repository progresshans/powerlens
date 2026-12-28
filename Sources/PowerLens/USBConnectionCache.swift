import Foundation

/// A successful scan can still include a device whose port could not be
/// resolved. Keep that separate from both a failed scan and an empty bus.
struct USBConnectionScan: Sendable {
    var ports: [Int: USBPortConnection] = [:]
    var hasUnmappedDevices = false
}

/// Reuse only the expensive parent walk and product lookup. Enumerate the
/// current attachment IDs on every refresh, even when no port reports power.
final class USBConnectionCache {
    enum Device {
        case direct(port: Int, name: String?)
        case behindHub

        var needsName: Bool {
            if case .direct(_, nil) = self { return true }
            return false
        }
    }

    /// The lookup runs synchronously while the caller owns the IOKit object.
    typealias Visit = (UInt64, () -> Device?) -> Void

    private struct Entry {
        let device: Device
        let checkedAt: TimeInterval
    }

    private static let recheckInterval: TimeInterval = 60
    private let lock = NSLock()
    private var entries: [UInt64: Entry] = [:]
    private let uptime: () -> TimeInterval

    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    /// A failed enumeration must not turn a partial list into disconnects.
    /// Commit a replacement cache only after the iterator validates.
    func read(_ enumerate: (Visit) -> Bool) -> USBConnectionScan? {
        lock.lock()
        defer { lock.unlock() }

        let now = uptime()
        var next: [UInt64: Entry] = [:]
        var scan = USBConnectionScan()
        let complete = enumerate { id, lookup in
            var entry = entries[id]
            // After 60 seconds, recheck the metadata. While the same ID is
            // present, keep its last known port and name through any number
            // of failures. Leave checkedAt unchanged to retry on every scan.
            // A new ID must resolve its own metadata.
            let fresh = entry.map {
                !$0.device.needsName && (0..<Self.recheckInterval).contains(now - $0.checkedAt)
            } ?? false
            if !fresh, let device = lookup() {
                switch (entry?.device, device) {
                case let (.direct(oldPort, .some), .direct(port, nil)) where oldPort == port:
                    break // A missing name on the same port is a failed recheck.
                default:
                    entry = Entry(device: device, checkedAt: now)
                }
            }
            guard let entry else {
                scan.hasUnmappedDevices = true
                return
            }
            next[id] = entry
            if case let .direct(port, name) = entry.device {
                scan.ports[port, default: USBPortConnection()].devices.updateValue(name, forKey: id)
            }
        }
        guard complete else { return nil }
        entries = next
        return scan
    }
}
