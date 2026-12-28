import CoreGraphics
import Foundation
import Testing
@testable import PowerLens

private final class FakeClock: @unchecked Sendable {
    var now: TimeInterval = 1_000
}

struct PortArrivalTrackerTests {
    private func tracker(_ clock: FakeClock) -> PortArrivalTracker {
        PortArrivalTracker(window: 90, uptime: { clock.now })
    }

    private func pending(
        _ tracker: PortArrivalTracker, _ names: [Int: String]?, reportingPorts: [Int] = []
    ) -> [PendingPortOutput] {
        tracker.resolve(
            connections: names?.mapValues { USBPortConnection(devices: [1: $0]) },
            report: PortPowerReport(reportingPorts.map { ["PortIndex": $0, "Watts": 1000] })
        ).pending
    }

    /// A tracker that has already read once with nothing plugged in.
    private func startedTracker(_ clock: FakeClock) -> PortArrivalTracker {
        let tracker = tracker(clock)
        _ = pending(tracker, [:])
        return tracker
    }

    @Test
    func aNewDeviceIsMeasuredUntilItsPortReports() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        #expect(pending(tracker, [2: "iPhone"]) == [
            PendingPortOutput(portIndex: 2, deviceName: "iPhone"),
        ])
        clock.now += 60
        #expect(pending(tracker, [2: "iPhone"], reportingPorts: [2]).isEmpty)
        // A device that stops drawing power is not shown as measured again.
        clock.now += 10
        #expect(pending(tracker, [2: "iPhone"]).isEmpty)
    }

    @Test
    func devicesAlreadyPluggedInAtTheFirstReadAreNotNewArrivals() {
        let tracker = tracker(FakeClock())

        #expect(pending(tracker, [1: "Dock", 3: "USB 2.0 Hub"], reportingPorts: [3]).isEmpty)
        #expect(pending(tracker, [1: "Dock", 3: "USB 2.0 Hub"]).isEmpty)
    }

    @Test
    func aDeviceThatNeverReportsStopsBeingShownAfterTheWindow() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        _ = pending(tracker, [1: "Dock"])
        clock.now += 89
        #expect(pending(tracker, [1: "Dock"]).count == 1)
        clock.now += 1
        #expect(pending(tracker, [1: "Dock"]).isEmpty)
    }

    @Test
    func aHubWhosePartsRegisterOneByOneKeepsItsArrivalTime() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        let first = USBPortConnection(devices: [10: "USB2.1 Hub"])
        let both = USBPortConnection(devices: [10: "USB2.1 Hub", 11: "USB3.2 Hub"])
        _ = tracker.resolve(connections: [1: first], report: PortPowerReport(nil))
        clock.now += 60
        let updated = tracker.resolve(connections: [1: both], report: PortPowerReport(nil))
        #expect(updated.pending.map(\.deviceName) == ["USB2.1 Hub, USB3.2 Hub"])
        clock.now += 30
        #expect(tracker.resolve(connections: [1: both], report: PortPowerReport(nil)).pending.isEmpty)
    }

    @Test(arguments: [59, 179])
    func reconnectingBetweenReadsWithTheSameNameWaitsForANewSample(counter: Int) {
        let tracker = startedTracker(FakeClock())
        let old = USBPortConnection(devices: [10: "Phone"])
        let new = USBPortConnection(devices: [11: "Phone"])
        let original = PortPowerReport([["PortIndex": 1, "Watts": 114, "AccumulatorCount": 119]])
        _ = tracker.resolve(connections: [1: old], report: original)
        let replaced = tracker.resolve(connections: [1: new], report: original)
        #expect(replaced.outputs.isEmpty)
        #expect(replaced.pending.map(\.deviceName) == ["Phone"])

        // The measured wattage can be identical even after a counter reset.
        let next = PortPowerReport([["PortIndex": 1, "Watts": 114, "AccumulatorCount": counter]])
        let fresh = tracker.resolve(connections: [1: new], report: next)
        #expect(fresh.outputs.map(\.watts) == [0.114])
        #expect(fresh.pending.isEmpty)
    }

    @Test
    func timingOutOrReadingMalformedDataDoesNotReviveAnOldSample() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)
        let a = USBPortConnection(devices: [1: "A"])
        let b = USBPortConnection(devices: [2: "B"])
        let original = PortPowerReport([["PortIndex": 2, "Watts": 3000, "USBWakePoolPowermW": 5000]])
        _ = tracker.resolve(connections: [2: a], report: original)
        _ = tracker.resolve(connections: [:], report: PortPowerReport("malformed"))
        let changedAllocation = PortPowerReport([["PortIndex": 2, "Watts": 3000, "USBWakePoolPowermW": 9000]])
        #expect(tracker.resolve(connections: [2: b], report: changedAllocation).outputs.isEmpty)
        clock.now += 91
        let timedOut = tracker.resolve(connections: [2: b], report: original)
        #expect(timedOut.pending.isEmpty)
        #expect(timedOut.outputs.isEmpty)

        let changed = PortPowerReport([["PortIndex": 2, "Watts": 3500]])
        #expect(tracker.resolve(connections: [2: b], report: changed).outputs.first?.deviceName == "B")
    }

    @Test
    func aFailedReadKeepsWhatWasKnown() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        _ = pending(tracker, [2: "iPhone"], reportingPorts: [2])
        #expect(pending(tracker, nil).isEmpty)
        #expect(pending(tracker, [2: "iPhone"]).isEmpty)
    }

    @Test
    func unpluggingADeviceStartsOver() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        _ = pending(tracker, [2: "iPhone"], reportingPorts: [2])
        _ = pending(tracker, [:])
        clock.now += 200
        #expect(pending(tracker, [2: "Apple Watch Magnetic Charging Cable"])
            .map(\.deviceName) == ["Apple Watch Magnetic Charging Cable"])
    }

    @Test
    func aMeasuredDeviceJoinsReportingPortsInTheDetailsAndTakesNothingOffTheMac() {
        let hub = PortPowerOutput(portIndex: 3, watts: 1.3, voltageV: nil, currentA: nil, allocatedW: nil, deviceName: "USB 2.0 Hub")
        let snapshot = makeTelemetrySnapshot(
            powerSource: .battery,
            externalConnected: false,
            batteryCurrentA: -20 / 12.25,
            batteryPowerW: 20,
            adapterInputPowerW: nil,
            systemLoadW: 20,
            portPowerOutputs: [hub],
            pendingPortOutputs: [PendingPortOutput(portIndex: 2, deviceName: "iPhone")]
        )
        let graph = PowerFlowGraph(model: PowerFlowPresentationModel(snapshot: snapshot))
        let layout = PowerFlowRibbonLayout(graph: graph, size: CGSize(width: 400, height: 150), metrics: .compact)

        #expect(graph.destinations.map(\.endpoint) == [.mac, .devices])
        #expect(graph.destinations.map(\.value) == ["≤\u{2009}18.7W", "≥\u{2009}1.3W"])
        #expect(layout.ribbons.filter(\.isResting).isEmpty)
        #expect(TelemetryDetailRows.popoverUSBPorts(snapshot).map(\.0) == ["iPhone", "USB 2.0 Hub"])
        #expect(TelemetryDetailRows.popoverUSBPorts(snapshot).map(\.1) == [
            "\(L10n.tr("ui.detail.usbPort", "2")) · \(L10n.text("flow.value.measuring"))",
            "\(L10n.tr("ui.detail.usbPort", "3")) · 1.3W",
        ])
        #expect(PowerFlowTooltip.text(snapshot: snapshot).contains(
            L10n.tr("ui.flow.tooltip.portMeasuring", L10n.tr("ui.flow.tooltip.portNamed", "2", "iPhone"))
        ))
    }

    @Test
    func aMeasuredDeviceRestsOnTheUSBPortsStrandBeforeAnyPortReports() {
        let snapshot = makeTelemetrySnapshot(
            powerSource: .battery,
            externalConnected: false,
            batteryCurrentA: -20 / 12.25,
            batteryPowerW: 20,
            adapterInputPowerW: nil,
            systemLoadW: 20,
            pendingPortOutputs: [PendingPortOutput(portIndex: 2, deviceName: "iPhone")]
        )
        let graph = PowerFlowGraph(model: PowerFlowPresentationModel(snapshot: snapshot))
        let layout = PowerFlowRibbonLayout(graph: graph, size: CGSize(width: 400, height: 150), metrics: .compact)

        #expect(graph.destinations.map(\.endpoint) == [.mac, .devices])
        #expect(graph.destinations.map(\.value) == ["20.0W", L10n.text("flow.value.measuring")])
        #expect(layout.ribbons.filter(\.isResting).map(\.to) == [.devices])
    }
}
