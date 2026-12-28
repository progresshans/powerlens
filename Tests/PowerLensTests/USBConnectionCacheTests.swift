import Foundation
import Testing
@testable import PowerLens

struct USBConnectionCacheTests {
    private final class Clock {
        var time: TimeInterval = 0
    }

    @Test
    func stableConnectionsReuseLookupsButRecheckMetadata() {
        let clock = Clock()
        let cache = USBConnectionCache(uptime: { clock.time })
        var lookups = 0
        func read(name: String?) -> String? {
            cache.read { visit in
                visit(10) {
                    lookups += 1
                    return name.map { .direct(port: 2, name: $0) }
                }
                return true
            }?.ports[2]?.label
        }

        #expect(read(name: nil) == nil)
        #expect(read(name: "Phone") == "Phone")
        clock.time += 59
        #expect(read(name: "Phone 2") == "Phone")
        #expect(lookups == 2)
        clock.time += 1
        // A metadata miss for a still-present ID is retried on the next scan.
        #expect(read(name: nil) == "Phone")
        #expect(read(name: "Phone 2") == "Phone 2")
        #expect(lookups == 4)
        clock.time = 1
        #expect(read(name: "Phone 3") == "Phone 3")
        #expect(lookups == 5)
    }

    @Test
    func repeatedLookupFailuresKeepTheLastMappingOnlyForTheSameAttachment() throws {
        let clock = Clock()
        let cache = USBConnectionCache(uptime: { clock.time })
        var lookups = 0
        func read(_ id: UInt64, _ device: USBConnectionCache.Device?) throws -> [Int: USBPortConnection] {
            try #require(cache.read { visit in
                visit(id) {
                    lookups += 1
                    return device
                }
                return true
            }).ports
        }

        #expect(try read(10, .direct(port: 2, name: "Phone"))[2]?.label == "Phone")
        for time: TimeInterval in [60, 120, 600] {
            clock.time = time
            let ports = try read(10, nil)
            #expect(ports.count == 1)
            #expect(ports[2]?.devices == [10: "Phone"])
        }
        #expect(lookups == 4)
        clock.time = 603
        let updated = try read(10, .direct(port: 3, name: "Tablet"))
        #expect(lookups == 5)
        #expect(updated[2] == nil)
        #expect(updated[3]?.devices == [10: "Tablet"])
        #expect(try read(11, nil).isEmpty)
    }

    @Test
    func partialEnumerationCannotEvictOrPublishEntries() {
        let cache = USBConnectionCache(uptime: { 10 })
        let initial = cache.read { visit in
            visit(1) { .direct(port: 1, name: "Phone") }
            return true
        }
        #expect(initial?.ports[1]?.label == "Phone")
        let incomplete = cache.read { visit in
            visit(2) { .direct(port: 2, name: "Incomplete") }
            return false
        }
        #expect(incomplete == nil)
        let recovered = cache.read { visit in
            visit(1) { nil }
            visit(2) { .direct(port: 2, name: "Hub") }
            return true
        }
        #expect(recovered?.ports[1]?.label == "Phone")
        #expect(recovered?.ports[2]?.label == "Hub")
        #expect(cache.read { _ in true }?.ports.isEmpty == true)
        let removed = cache.read { visit in
            visit(1) { nil }
            return true
        }
        #expect(removed?.ports.isEmpty == true)
    }

    @Test
    func hubGrowthAndReplacementTakeEffectWithoutWaitingForExpiry() {
        let cache = USBConnectionCache(uptime: { 10 })
        let tracker = PortArrivalTracker(uptime: { 10 })
        let sample = PortPowerReport([["PortIndex": 2, "Watts": 3100, "AccumulatorCount": 119]])
        let initial = cache.read { visit in
            visit(10) { .direct(port: 2, name: "Hub 2") }
            visit(20) { .behindHub }
            return true
        }
        _ = tracker.resolve(connections: initial?.ports, report: sample)

        let expanded = cache.read { visit in
            visit(20) { .direct(port: 2, name: "Child") }
            visit(11) { .direct(port: 2, name: "Hub 3") }
            visit(10) { nil }
            return true
        }
        #expect(expanded?.ports[2]?.label == "Hub 2, Hub 3")
        #expect(tracker.resolve(connections: expanded?.ports, report: sample).outputs.first?.watts == 3.1)

        let swapped = cache.read { visit in
            visit(30) { .direct(port: 2, name: "Hub 2") }
            return true
        }
        let waiting = tracker.resolve(connections: swapped?.ports, report: sample)
        #expect(waiting.outputs.isEmpty)
        #expect(waiting.pending == [.init(portIndex: 2, deviceName: "Hub 2")])
        let fresh = PortPowerReport([["PortIndex": 2, "Watts": 1200, "AccumulatorCount": 59]])
        #expect(tracker.resolve(connections: swapped?.ports, report: fresh).outputs.first?.watts == 1.2)
    }

    @Test
    func oneDayAtTheInteractiveCadenceChecksEveryIDWithoutRetainingDepartedEntries() {
        let clock = Clock()
        let cache = USBConnectionCache(uptime: { clock.time })
        var scans = 0
        var stableLookups = 0
        var newLookups = 0
        var failures = 0
        // Port 1 stays attached. Rotate 10 IDs on port 2 to verify that the
        // last complete scan alone determines which lookups can be reused.
        for tick in 0..<(24 * 60 * 20) {
            clock.time = TimeInterval(tick * 3)
            let id = UInt64(2 + tick % 10)
            let scan = cache.read { visit in
                scans += 1
                visit(1) {
                    stableLookups += 1
                    return .direct(port: 1, name: "Stable")
                }
                visit(id) {
                    newLookups += 1
                    return .direct(port: 2, name: "New")
                }
                return true
            }
            if scan?.ports.count != 2 || scan?.ports[2]?.devices[id] != "New" { failures += 1 }
        }
        #expect(failures == 0)
        #expect(scans == 28_800)
        #expect(stableLookups == 1_440)
        #expect(newLookups == scans)
    }
}
