import Foundation
import IOKit.ps
import Testing
@testable import PowerLens

struct USBPowerTelemetryTests {
    @Test
    func replacingADeviceDoesNotSubtractThePreviousDrawOrConsumeThePendingState() throws {
        let io = Platform()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        _ = try reader.readSnapshot()
        io.devices = [2: .init(devices: [1: "Phone"])]
        io.records = [["PortIndex": 2, "Watts": 11_728, "AccumulatorCount": 119]]
        let phone = try reader.readSnapshot()
        #expect(phone.portPowerOutputs?.first?.deviceName == "Phone")
        #expect(phone.primaryDisplayedPower?.watts == 8.3)

        io.devices = [:]
        let unplugged = try reader.readSnapshot()
        #expect(unplugged.portPowerOutputs == [])
        #expect(unplugged.primaryDisplayedPower?.watts == 20)

        io.devices = [2: .init(devices: [2: "Hub"])]
        let replacement = try reader.readSnapshot()
        #expect(replacement.portPowerOutputs == [])
        #expect(replacement.pendingPortOutputs == [.init(portIndex: 2, deviceName: "Hub")])
        #expect(replacement.primaryDisplayedPower?.watts == 20)
        #expect(RecordedPowerSplit(snapshot: replacement) == nil)

        io.records = nil
        let waiting = try reader.readSnapshot()
        #expect(waiting.pendingPortOutputs == replacement.pendingPortOutputs)
        io.records = [["PortIndex": 2, "Watts": 1271, "AccumulatorCount": 59]]
        let fresh = try reader.readSnapshot()
        #expect(fresh.pendingPortOutputs == [])
        #expect(fresh.portPowerOutputs?.first?.deviceName == "Hub")
        #expect(fresh.primaryDisplayedPower?.watts == 18.7)
    }

    @Test
    func disconnectKeepsTheMacLineWhileAReplacementWaitsForItsOwnReading() throws {
        let io = Platform()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        func read() throws -> RecordedPowerSplit? {
            RecordedPowerSplit(snapshot: try reader.readSnapshot())
        }
        let macOnly = try #require(RecordedPowerSplit(systemW: 20, usbW: 0))
        #expect(try read() == macOnly)
        io.devices = [2: .init(devices: [1: "Phone"])]
        #expect(try read() == nil)
        io.records = [["PortIndex": 2, "Watts": 7800, "AccumulatorCount": 119]]
        #expect(try read() == RecordedPowerSplit(systemW: 20, usbW: 7.8))
        io.devices = [:]
        // macOS still exposes the disconnected phone's last reading.
        #expect(try read() == macOnly)
        io.records = nil
        #expect(try read() == macOnly)

        // Power-only devices can report output without a USB product name.
        io.records = [["PortIndex": 1, "Watts": 1200]]
        #expect(try read() == RecordedPowerSplit(systemW: 20, usbW: 1.2))
    }

    @Test
    func unavailableOrUnresolvedPortsMustNotBecomeZeroWatts() throws {
        let io = Platform()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        io.devices = nil
        #expect(try reader.readSnapshot().portPowerOutputs == nil)
        io.devices = [2: .init(devices: [1: "Dock"])]
        // Already attached at launch, so there is no pending row to guard on.
        let dock = try reader.readSnapshot()
        #expect(dock.pendingPortOutputs == [])
        #expect(RecordedPowerSplit(snapshot: dock) == nil)
        io.devices = [:]
        io.records = "malformed"
        #expect(try reader.readSnapshot().portPowerOutputs == nil)
        io.records = [["PortIndex": 2, "Watts": 500], ["PortIndex": 2, "Watts": 800]]
        #expect(try reader.readSnapshot().portPowerOutputs == nil)
        io.records = [["PortIndex": 2, "Watts": 0]]
        #expect(try RecordedPowerSplit(snapshot: reader.readSnapshot())?.usbW == 0)
    }

    @Test
    func compatibleAndFailedPrecisionReadsDoNotScanUSBOrResetArrivals() throws {
        let io = Platform()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        io.devices = [1: .init(devices: [1: "Dock"])]
        io.records = [["PortIndex": 1, "Watts": 2000]]
        _ = try reader.readSnapshot()
        io.registryAvailable = false
        io.devices = [:]
        #expect(throws: TelemetryReadError.self) { try reader.readSnapshot() }
        let compatible = try CompatibleTelemetryReader(platform: io).readSnapshot()
        #expect(compatible.portPowerOutputs == nil && compatible.pendingPortOutputs == nil)
        #expect(io.scans == 1)

        io.registryAvailable = true
        io.devices = [1: .init(devices: [1: "Dock"])]
        let recovered = try reader.readSnapshot()
        #expect(recovered.portPowerOutputs?.first?.deviceName == "Dock")
        #expect(recovered.pendingPortOutputs == [])
    }

    @Test
    func malformedFieldsCannotClaimAnotherPortsNameOrHideValidOutputs() throws {
        let io = Platform()
        io.devices = [2: .init(devices: [1: "Phone"])]
        io.records = [
            42, ["PortIndex": 2.5, "Watts": 1000], ["PortIndex": true, "Watts": 1000],
            ["PortIndex": 0, "Watts": 1000], ["PortIndex": -1, "Watts": 1000],
            ["PortIndex": UInt64.max, "Watts": 1000], ["PortIndex": 2, "Watts": true],
            ["Watts": Double.infinity], ["Watts": Double.nan], ["Watts": -5], ["Watts": 0],
            ["PortIndex": 2, "Watts": 11_728, "Current": false, "AdapterVoltage": -1],
            ["Watts": 250],
        ] as [Any]
        let sample = try LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC()).readSnapshot()
        #expect(sample.portPowerOutputs == [
            .init(portIndex: 2, watts: 11.728, voltageV: nil, currentA: nil, allocatedW: nil, deviceName: "Phone"),
            .init(portIndex: nil, watts: 0.25, voltageV: nil, currentA: nil, allocatedW: nil),
        ])
    }

    @Test
    func repeatedReportsCountOnceAndConflictingReportsOmitOnlyThatPort() {
        let valid = ["PortIndex": 2, "Watts": 11_728]
        let other = ["PortIndex": 1, "Watts": 1200]
        let conflict = ["PortIndex": 1, "Watts": 1400]
        let report = PortPowerReport([valid, other, valid, conflict, other])
        let ports = PortArrivalTracker().resolve(connections: [:], report: report)
        #expect(ports.outputs.map(\.portIndex) == [2])
        #expect(ports.outputs.first?.watts == 11.728)
        #expect(ports.outputs.first?.deviceName == nil)
    }

    private struct NoSMC: SMCPowerSnapshotReading {
        func readSnapshot() throws -> SMCPowerSnapshot { throw TelemetryReadError.unavailable }
    }

    private final class Platform: TelemetryPlatformAccessing {
        var devices: [Int: USBPortConnection]? = [:]
        var records: Any?
        var registryAvailable = true
        var scans = 0

        func readPowerSourceDescription() -> [String: Any] {
            [kIOPSPowerSourceStateKey: kIOPMBatteryPowerKey]
        }

        func readBatteryRegistry() -> [String: Any] {
            guard registryAvailable else { return [:] }
            var registry: [String: Any] = [
                "ExternalConnected": false, "Voltage": 12_500, "Amperage": -1600,
                "PowerTelemetryData": ["BatteryPower": -20_000, "SystemLoad": 20_000, "SystemPowerIn": 0],
            ]
            registry["PowerOutDetails"] = records
            return registry
        }

        func readUSBConnectionsByPort() -> [Int: USBPortConnection]? {
            scans += 1
            return devices
        }

        func readAdapterDetails() -> [String: Any] { [:] }
        func readEnvironment() -> TelemetryReadEnvironment {
            .init(lowPowerModeEnabled: false, thermalState: .nominal, frontmostApplication: nil)
        }
    }
}
