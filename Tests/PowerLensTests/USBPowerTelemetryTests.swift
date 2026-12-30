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

    @Test
    func everyAttachedPortMustReportEvenAfterTheMeasuringWindow() async throws {
        let io = Platform()
        let clock = Clock()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC(),
                                                 portArrivals: PortArrivalTracker(uptime: { clock.now }))
        let phone = ["PortIndex": 1, "Watts": 7800]
        let hub = ["PortIndex": 2, "Watts": 1200]
        io.devices = [1: .init(devices: [11: "Phone"]), 2: .init(devices: [12: "Hub"])]
        io.records = [phone]
        let preattached = try reader.readSnapshot()
        #expect(preattached.pendingPortOutputs == [])
        #expect(preattached.portPowerOutputs?.first?.watts == 7.8)
        #expect(preattached.recordedUSBOutputW == nil)
        io.devices?[2] = nil
        #expect(try reader.readSnapshot().recordedUSBOutputW == 7.8)
        io.devices?[2] = .init(devices: [13: "Hub"])
        #expect(try reader.readSnapshot().recordedUSBOutputW == nil)
        clock.now = 91
        let expired = try reader.readSnapshot()
        #expect(expired.pendingPortOutputs == [])
        #expect(expired.recordedUSBOutputW == nil)
        for s in [preattached, expired] {
            let graph = PowerFlowGraph(model: .init(snapshot: s))
            #expect(graph.destinations.map(\.value) == ["≤\u{2009}12.2W", "≥\u{2009}7.8W"])
        }
        io.records = [phone, hub]
        let known = try reader.readSnapshot()
        #expect(known.recordedUSBOutputW == 9)
        io.records = [phone]
        let dropped = try reader.readSnapshot()
        #expect(dropped.recordedUSBOutputW == nil)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        for s in [preattached, expired, known, dropped] { try await store.append(s) }
        let rows = try await store.loadRecentRecords(since: .distantPast)
        #expect(rows.map(\.usbOutputW) == [nil, nil, 9, nil])
    }

    @Test
    func zeroIsAReportButNeverAddsARowToTheLiveDiagram() throws {
        let io = Platform()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        _ = try reader.readSnapshot()
        io.devices = [1: .init(devices: [11: "Dock"])]
        io.records = [["PortIndex": 1, "Watts": 0]]
        let zero = try reader.readSnapshot()
        #expect(zero.recordedUSBOutputW == 0)
        #expect(zero.portPowerOutputs == [])
        #expect(zero.pendingPortOutputs == [])
        io.records = nil
        #expect(try reader.readSnapshot().recordedUSBOutputW == nil)
        io.records = [["PortIndex": 1, "Watts": 0], ["PortIndex": 3, "Watts": 4500]]
        let mixed = try reader.readSnapshot()
        #expect(mixed.recordedUSBOutputW == 4.5)
        #expect(mixed.portPowerOutputs?.map(\.portIndex) == [3])
    }

    @Test
    func anIncompletePowerReportOrScanCanNeverProduceASavedTotal() throws {
        let io = Platform()
        let phone = ["PortIndex": 1, "Watts": 7800]
        let dock = ["PortIndex": 2, "Watts": 1200]
        for reports in [[phone, phone], [phone, dock, ["PortIndex": 2, "Watts": 1500]],
                        [phone, ["PortIndex": 2, "Watts": -1]]] {
            io.records = reports
            let s = try LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC()).readSnapshot()
            #expect(s.portPowerOutputs?.map(\.watts) == [7.8])
            #expect(s.recordedUSBOutputW == nil)
        }
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        io.devices = [1: .init(devices: [11: "Phone"])]
        io.records = [phone]
        #expect(try reader.readSnapshot().recordedUSBOutputW == 7.8)
        io.devices = nil
        let failed = try reader.readSnapshot()
        #expect(failed.recordedUSBOutputW == nil)
        #expect(!PowerFlowGraph(model: .init(snapshot: failed)).hasPartialUSB)
        io.devices = [1: .init(devices: [12: "Replacement"])]
        #expect(try reader.readSnapshot().recordedUSBOutputW == nil)
    }

    @Test
    func unnumberedReadingsCannotCertifyATotalOrInflateTheKnownMinimum() throws {
        let io = Platform()
        io.powered = true
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        let unnumbered = ["Watts": 3900]
        let original = L10n.tr("diag.powerDeliveryShortfall.message", "19.0W", "24.3W")
        for records in [[unnumbered], [unnumbered, unnumbered], [["Watts": 0]]] {
            io.records = records
            let s = try reader.readSnapshot()
            #expect(s.recordedUSBOutputW == nil)
            #expect(s.diagnostics.first { $0.kind == .powerDeliveryShortfall }?.message == original)
        }

        for known in [3900, 7800] {
            let numbered = ["PortIndex": 1, "Watts": known]
            io.records = [numbered, unnumbered]
            let s = try reader.readSnapshot()
            #expect(s.portPowerOutputs?.count == 2)
            #expect(s.recordedUSBOutputW == nil)
            let graph = PowerFlowGraph(model: .init(snapshot: s))
            #expect(graph.destinations.map(\.value) == (known == 3900
                ? ["≤\u{2009}20.4W", "≥\u{2009}3.9W"]
                : ["≤\u{2009}16.5W", "≥\u{2009}7.8W"]))
            let minimum = L10n.tr("diag.powerDeliveryShortfall.partialUSB", "19.0W", "24.3W",
                                  known == 3900 ? "3.9W" : "7.8W")
            let suggestion = known == 3900 ? "" : " " + L10n.text("diag.powerDeliveryShortfall.usbAdvice")
            #expect(s.diagnostics.first { $0.kind == .powerDeliveryShortfall }?.message == minimum + suggestion)
            io.records = [numbered]
            #expect(try reader.readSnapshot().recordedUSBOutputW == Double(known) / 1000)
        }
    }

    @Test
    func onlyAnAttachedDeviceWithoutAReadingLimitsTheMac() throws {
        let io = Platform()
        // A new reader treats every device as already attached at launch.
        func shown() throws -> (mac: String?, partial: Bool, saved: Double?) {
            let s = try LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC()).readSnapshot()
            let graph = PowerFlowGraph(model: .init(snapshot: s))
            return (graph.destinations.first?.value, graph.hasPartialUSB, s.recordedUSBOutputW)
        }
        // Nothing is attached, so an unreadable report has no device to explain.
        for records in ["malformed", [["Watts": 0]], [["PortIndex": 1, "Watts": -1]]] as [Any] {
            io.records = records
            let empty = try shown()
            #expect(empty.mac == "20.0W" && !empty.partial && empty.saved == nil)
        }
        let phone = ["PortIndex": 3, "Watts": 76]
        io.devices = [2: .init(devices: [1: "Hub"])]
        for records in [nil, [phone]] as [Any?] {
            io.records = records
            let hub = try shown()
            #expect(hub.mac == "≤\u{2009}20.0W" && hub.partial && hub.saved == nil)
        }
        io.scan = .init(hasUnmappedDevices: true)
        io.records = nil
        let tunneled = try shown()
        #expect(tunneled.mac == "≤\u{2009}20.0W" && tunneled.partial && tunneled.saved == nil)
        io.scan = .init(ports: [3: .init(devices: [2: "Phone"])])
        io.records = [phone]
        let measured = try shown()
        #expect(measured.mac == "19.9W" && !measured.partial && measured.saved == 0.076)
    }

    @Test
    func aFailedPortWalkIsDifferentFromAnEmptyBus() throws {
        let io = Platform()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        let cache = USBConnectionCache()
        io.scan = cache.read { visit in
            visit(1) { nil }
            return true
        }
        #expect(try reader.readSnapshot().recordedUSBOutputW == nil)
        io.records = [["PortIndex": 1, "Watts": 4250]]
        #expect(try reader.readSnapshot().recordedUSBOutputW == nil)
    }

    @Test
    func aKnownPortWithoutANameStillNeedsAReportAndHubChildrenDoNot() throws {
        let io = Platform()
        let cache = USBConnectionCache()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        io.scan = cache.read { visit in
            visit(1) { .direct(port: 2, name: nil) }
            visit(2) { .behindHub }
            return true
        }
        #expect(io.scan?.ports.count == 1)
        #expect(try reader.readSnapshot().recordedUSBOutputW == nil)
        io.records = [["PortIndex": 2, "Watts": 2200]]
        let before = try reader.readSnapshot()
        #expect(before.portPowerOutputs?.first?.deviceName == nil)
        #expect(before.recordedUSBOutputW == 2.2)
        io.scan = cache.read { visit in
            visit(1) { .direct(port: 2, name: "Hub") }
            visit(2) { .behindHub }
            return true
        }
        let named = try reader.readSnapshot()
        #expect(named.recordedUSBOutputW == 2.2)
        #expect(named.portPowerOutputs?.first?.deviceName == "Hub")
        #expect(named.historySnapshot.usbPowerCoverage == nil)
    }

    @Test
    func recheckingAStillPresentIDKeepsCoverageWhenOnlyTheNameFails() throws {
        let io = Platform()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        let clock = Clock()
        let cache = USBConnectionCache(uptime: { clock.now })
        io.records = [["PortIndex": 1, "Watts": 7800]]
        for t: TimeInterval in [0, 60, 120, 600] {
            clock.now = t
            io.scan = cache.read { visit in
                visit(1) { t == 120 ? nil : .direct(port: 1, name: t == 0 ? "Phone" : nil) }
                return true
            }
            let s = try reader.readSnapshot()
            #expect(s.recordedUSBOutputW == 7.8)
            #expect(s.portPowerOutputs?.first?.deviceName == "Phone")
        }
    }

    @Test
    func shortfallUsesTheSamePortCoverageAsStorage() throws {
        let io = Platform()
        io.powered = true
        io.devices = [1: .init(devices: [11: "Phone"]), 2: .init(devices: [12: "Hub"])]
        let phone = ["PortIndex": 1, "Watts": 7800]
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        var tracker = PowerStateTracker(configuration: .init(transientAssistGrace: 0, shortfallEvidenceConfirmation: 0))
        func warning() throws -> String {
            let s = try reader.readSnapshot()
            let state = tracker.resolve(s)
            return try #require(s.diagnostics(resolvedState: state).first { $0.kind == .powerDeliveryShortfall }).message
        }

        io.records = [phone]
        let suggestion = L10n.text("diag.powerDeliveryShortfall.usbAdvice")
        let minimum = L10n.tr("diag.powerDeliveryShortfall.partialUSB", "19.0W", "24.3W", "7.8W")
        #expect(try warning() == minimum + " " + suggestion)
        io.records = [phone, ["PortIndex": 2, "Watts": -1]]
        #expect(try warning() == minimum + " " + suggestion)
        io.records = [phone, ["PortIndex": 2, "Watts": 0]]
        #expect(try warning() == L10n.tr("diag.powerDeliveryShortfall.withUSB", "19.0W", "24.3W", "7.8W")
            + " " + suggestion)
        io.devices = nil
        #expect(try warning() == L10n.tr("diag.powerDeliveryShortfall.message", "19.0W", "24.3W"))
    }

    @Test
    func aPortSensorShowsANewDeviceBeforeMacOSReportsIt() throws {
        let io = Platform()
        let sensors = Sensors()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: sensors)
        #expect(try reader.readSnapshot().recordedUSBOutputW == 0)

        io.devices = [2: .init(devices: [1: "Phone"])]
        sensors.set(2, 5.19, 1.5)
        let s = try reader.readSnapshot()
        #expect(s.pendingPortOutputs == [])
        #expect(s.portPowerOutputs == [.init(
            portIndex: 2, watts: 7.785, voltageV: 5.19, currentA: 1.5,
            allocatedW: nil, deviceName: "Phone", isLive: true
        )])
        #expect(s.recordedUSBOutputW == 7.785)
        #expect(!PowerFlowTooltip.text(snapshot: s).contains(L10n.text("ui.flow.tooltip.portTiming")))
    }

    @Test
    func aPortSensorReplacesMacOSsOlderReadingInsteadOfAddingToIt() throws {
        let io = Platform()
        let sensors = Sensors()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: sensors)
        io.devices = [2: .init(devices: [1: "Phone"])]
        io.records = [["PortIndex": 2, "Watts": 11_728]]
        sensors.set(2, 5.19, 1.5)
        #expect(try reader.readSnapshot().portPowerOutputs?.map(\.watts) == [7.785])

        // A port this Mac has no sensor for still uses macOS's report.
        sensors.ports[1] = nil
        io.records = [["PortIndex": 2, "Watts": 11_728], ["PortIndex": 1, "Watts": 1200]]
        let mixed = try reader.readSnapshot()
        #expect(mixed.portPowerOutputs?.map(\.isLive) == [false, true])
        #expect(mixed.recordedUSBOutputW == 8.985)
        #expect(PowerFlowTooltip.text(snapshot: mixed).contains(L10n.text("ui.flow.tooltip.portTiming")))

        // So does every port when the sensors cannot be read.
        sensors.ports = [:]
        #expect(try reader.readSnapshot().portPowerOutputs?.map(\.watts) == [11.728, 1.2])
    }

    @Test
    func anUnpluggedDeviceDisappearsWhileMacOSStillListsIt() throws {
        let io = Platform()
        let sensors = Sensors()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: sensors)
        // A device that only draws power has no USB entry to disappear.
        io.records = [["PortIndex": 1, "Watts": 2600]]
        sensors.set(1, 5.2, 0.5)
        #expect(try reader.readSnapshot().recordedUSBOutputW == 2.6)
        sensors.set(1, 0, 0)
        let unplugged = try reader.readSnapshot()
        #expect(unplugged.portPowerOutputs == [])
        #expect(unplugged.recordedUSBOutputW == 0)
    }

    @Test
    func zeroVoltsForAnAttachedDeviceIsUnknownInsteadOfZeroWatts() throws {
        let io = Platform()
        let sensors = Sensors()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: sensors)
        _ = try reader.readSnapshot()
        io.devices = [2: .init(devices: [1: "Hub"])]
        let waiting = try reader.readSnapshot()
        #expect(waiting.pendingPortOutputs == [.init(portIndex: 2, deviceName: "Hub")])
        #expect(waiting.recordedUSBOutputW == nil)

        // No sensor has worked yet, so macOS's report is the better evidence.
        io.records = [["PortIndex": 2, "Watts": 1200]]
        #expect(try reader.readSnapshot().recordedUSBOutputW == 1.2)

        // Once one has, a record for a port that reads 0 V is out of date.
        sensors.set(1, 5.2, 0.5)
        let proven = try reader.readSnapshot()
        #expect(proven.portPowerOutputs?.map(\.portIndex) == [1])
        #expect(proven.usbPowerCoverage == .partial)
        #expect(proven.recordedUSBOutputW == nil)
    }

    @Test
    func aPoweredPortWithoutAnyCurrentIsAnExplicitZero() throws {
        let io = Platform()
        let sensors = Sensors()
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: sensors)
        _ = try reader.readSnapshot()
        io.devices = [1: .init(devices: [1: "Dock"])]
        sensors.set(1, 5.2, 0)
        let s = try reader.readSnapshot()
        #expect(s.recordedUSBOutputW == 0)
        #expect(s.portPowerOutputs == [])
        #expect(s.pendingPortOutputs == [])
    }

    @Test
    func aPortReadingMustBeOneThatAMacCanSupply() {
        // A charger feeding the Mac, a negative flow, and unusable numbers.
        for (volts, amps) in [(20, 3), (5.2, -0.1), (-5, 1), (5.2, 9), (.nan, 1), (5.2, .infinity)] {
            #expect(LivePortReading(voltageV: volts, currentA: amps) == nil)
        }
        #expect(LivePortReading(voltageV: 0.8, currentA: 0)?.isSupplying == false)
        let phone = LivePortReading(voltageV: 5.1868, currentA: 2.3168)
        #expect(phone?.isSupplying == true)
        #expect(phone?.output(port: 1, named: nil).watts == 12.017)
    }

    @Test
    func aDockThatChargesTheMacTakesNothingFromIt() throws {
        let io = Platform()
        io.powered = true
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: Sensors())
        _ = try reader.readSnapshot()
        io.devices = [1: .init(devices: [1: "Dock"])]
        io.controllers = Platform.chargers(65_000, 0, 0, 0)
        let dock = try reader.readSnapshot()
        #expect(dock.pendingPortOutputs == [])
        #expect(dock.portPowerOutputs == [])
        #expect(dock.recordedUSBOutputW == 0)
        let graph = PowerFlowGraph(model: .init(snapshot: dock))
        #expect(graph.destinations.map(\.value) == ["24.3W"] && !graph.hasPartialUSB)

        // The dock says nothing about a device on another port.
        io.devices?[2] = .init(devices: [2: "Hub"])
        #expect(try reader.readSnapshot().usbPowerCoverage == .partial)
        // Nor about the next device on its own port.
        io.devices = [1: .init(devices: [3: "Hub"])]
        io.controllers = Platform.chargers(0, 0, 0, 0)
        #expect(try reader.readSnapshot().usbPowerCoverage == .partial)
    }

    @Test
    func aDockThatChargesTheMacNeedsNoPortSensor() throws {
        let io = Platform()
        io.powered = true
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: NoSMC())
        io.devices = [1: .init(devices: [1: "Phone"])]
        io.records = [["PortIndex": 1, "Watts": 7800, "AccumulatorCount": 119]]
        #expect(try reader.readSnapshot().recordedUSBOutputW == 7.8)
        // macOS still lists the phone that the dock replaced.
        io.devices = [1: .init(devices: [2: "Dock"])]
        io.controllers = Platform.chargers(65_000, 0, 0, 0)
        #expect(try reader.readSnapshot().recordedUSBOutputW == 0)
        // A phone on another port still counts.
        io.devices?[2] = .init(devices: [3: "Phone"])
        io.records = [["PortIndex": 2, "Watts": 4200]]
        #expect(try reader.readSnapshot().recordedUSBOutputW == 4.2)
    }

    @Test
    func onlyALiveReadingOutweighsAPortThatTakesPowerIn() throws {
        let io = Platform()
        let sensors = Sensors()
        sensors.ports[1] = nil
        let reader = LivePrecisionTelemetryReader(platform: io, smcPowerReader: sensors)
        _ = try reader.readSnapshot()
        // macOS took its reading just before a dock replaced the phone, and
        // both show up in the same refresh.
        io.devices = [1: .init(devices: [1: "Dock"]), 2: .init(devices: [2: "Watch"])]
        io.controllers = Platform.chargers(65_000, 4500, 0, 0)
        io.records = [["PortIndex": 1, "Watts": 4200, "AccumulatorCount": 59]]
        sensors.set(2, 5, 1)
        let s = try reader.readSnapshot()
        #expect(s.portPowerOutputs?.map(\.portIndex) == [2])
        #expect(s.recordedUSBOutputW == 5)
    }

    @Test
    func onlyAnExpectedListOfPortsSaysWhichOnesTakePowerIn() {
        #expect(PortPowerReport.portsTakingPowerIn(Platform.chargers(0, 100_000, 0, 4500)) == [2, 4])
        // The position is the port number, so one bad entry spoils the list.
        let key = "PortControllerMaxPower"
        let unusable: [Any?] = [
            nil, "text", [], [[key: 65_000], 42],
            [[key: true], [key: -5], [key: Double.nan], [key: "65000"], [:]] as [[String: Any]],
        ]
        for value in unusable { #expect(PortPowerReport.portsTakingPowerIn(value).isEmpty) }
    }

    private final class Clock: @unchecked Sendable {
        var now: TimeInterval = 0
    }

    private struct NoSMC: SMCPowerSnapshotReading {
        func readSnapshot() throws -> SMCPowerSnapshot { throw TelemetryReadError.unavailable }
    }

    /// Four idle ports. System power still comes from the platform.
    private final class Sensors: SMCPowerSnapshotReading {
        var ports: [Int: LivePortReading] = [:]

        init() { for port in 1...4 { set(port, 0, 0) } }

        func set(_ port: Int, _ voltageV: Double, _ currentA: Double) {
            ports[port] = LivePortReading(voltageV: voltageV, currentA: currentA)
        }

        func readSnapshot() throws -> SMCPowerSnapshot {
            SMCPowerSnapshot(batteryPowerW: nil, externalPowerW: nil, systemPowerW: nil, portReadings: ports)
        }
    }

    private final class Platform: TelemetryPlatformAccessing {
        var devices: [Int: USBPortConnection]? = [:]
        var scan: USBConnectionScan?
        var records: Any?
        var controllers: Any?
        var registryAvailable = true
        var powered = false
        var scans = 0

        func readPowerSourceDescription() -> [String: Any] {
            [kIOPSPowerSourceStateKey: powered ? kIOPMACPowerKey : kIOPMBatteryPowerKey]
        }

        func readBatteryRegistry() -> [String: Any] {
            guard registryAvailable else { return [:] }
            var registry: [String: Any] = [
                "ExternalConnected": false, "Voltage": 12_500, "Amperage": -1600,
                "PowerTelemetryData": ["BatteryPower": -20_000, "SystemLoad": 20_000, "SystemPowerIn": 0],
            ]
            if powered {
                registry["ExternalConnected"] = true
                registry["Amperage"] = -424
                registry["PowerTelemetryData"] = ["BatteryPower": -5300, "SystemLoad": 24_300, "SystemPowerIn": 19_000]
            }
            registry["PowerOutDetails"] = records
            registry["PortControllerInfo"] = controllers
            return registry
        }

        /// The most that a source on each port offers, in mW.
        static func chargers(_ maxPowerMW: Int...) -> [[String: Any]] {
            maxPowerMW.map { ["PortControllerMaxPower": $0, "PortControllerNPDOs": 5] }
        }

        func readUSBConnectionsByPort() -> USBConnectionScan? {
            scans += 1
            return scan ?? devices.map { USBConnectionScan(ports: $0) }
        }

        func readAdapterDetails() -> [String: Any] { powered ? ["Watts": 20] : [:] }
        func readEnvironment() -> TelemetryReadEnvironment {
            .init(lowPowerModeEnabled: false, thermalState: .nominal, frontmostApplication: nil)
        }
    }
}
