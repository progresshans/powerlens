import Foundation

/// Reuse only the expensive parent walk and product lookup. Enumerate the
/// current attachment IDs on every refresh, even when no port reports power.
final class USBConnectionCache {
    enum Device {
        case direct(port: Int, name: String)
        case behindHub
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
    func read(_ enumerate: (Visit) -> Bool) -> [Int: USBPortConnection]? {
        lock.lock()
        defer { lock.unlock() }

        let now = uptime()
        var next: [UInt64: Entry] = [:]
        var connections: [Int: USBPortConnection] = [:]
        let complete = enumerate { id, lookup in
            var entry = entries[id]
            // After 60 seconds, recheck the metadata. While the same ID is
            // present, keep its last known port and name through any number
            // of failures. Leave checkedAt unchanged to retry on every scan.
            // A new ID must resolve its own metadata.
            let fresh = entry.map { (0..<Self.recheckInterval).contains(now - $0.checkedAt) } ?? false
            if !fresh, let device = lookup() {
                entry = Entry(device: device, checkedAt: now)
            }
            guard let entry else { return }
            next[id] = entry
            if case let .direct(port, name) = entry.device {
                connections[port, default: USBPortConnection()].devices[id] = name
            }
        }
        guard complete else { return nil }
        entries = next
        return connections
    }
}
