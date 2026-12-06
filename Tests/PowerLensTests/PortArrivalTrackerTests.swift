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

    /// A tracker that has already read once with nothing plugged in.
    private func startedTracker(_ clock: FakeClock) -> PortArrivalTracker {
        let tracker = tracker(clock)
        _ = tracker.pendingPorts(deviceNames: [:], reportingPorts: [])
        return tracker
    }

    @Test
    func aNewDeviceIsMeasuredUntilItsPortReports() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        #expect(tracker.pendingPorts(deviceNames: [2: "iPhone"], reportingPorts: []) == [
            PendingPortOutput(portIndex: 2, deviceName: "iPhone"),
        ])
        clock.now += 60
        #expect(tracker.pendingPorts(deviceNames: [2: "iPhone"], reportingPorts: [2]).isEmpty)
        // A device that stops drawing power is not shown as measured again.
        clock.now += 10
        #expect(tracker.pendingPorts(deviceNames: [2: "iPhone"], reportingPorts: []).isEmpty)
    }

    @Test
    func devicesAlreadyPluggedInAtTheFirstReadAreNotNewArrivals() {
        let tracker = tracker(FakeClock())

        #expect(tracker.pendingPorts(deviceNames: [1: "Dock", 3: "USB 2.0 Hub"], reportingPorts: [3]).isEmpty)
        #expect(tracker.pendingPorts(deviceNames: [1: "Dock", 3: "USB 2.0 Hub"], reportingPorts: []).isEmpty)
    }

    @Test
    func aDeviceThatNeverReportsStopsBeingShownAfterTheWindow() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        _ = tracker.pendingPorts(deviceNames: [1: "Dock"], reportingPorts: [])
        clock.now += 89
        #expect(tracker.pendingPorts(deviceNames: [1: "Dock"], reportingPorts: []).count == 1)
        clock.now += 1
        #expect(tracker.pendingPorts(deviceNames: [1: "Dock"], reportingPorts: []).isEmpty)
    }

    @Test
    func aHubWhosePartsRegisterOneByOneKeepsItsArrivalTime() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        _ = tracker.pendingPorts(deviceNames: [1: "USB2.1 Hub"], reportingPorts: [])
        clock.now += 60
        _ = tracker.pendingPorts(deviceNames: [1: "USB2.1 Hub, USB3.2 Hub"], reportingPorts: [])
        clock.now += 30
        #expect(tracker.pendingPorts(deviceNames: [1: "USB2.1 Hub, USB3.2 Hub"], reportingPorts: []).isEmpty)
    }

    @Test
    func aFailedReadKeepsWhatWasKnown() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        _ = tracker.pendingPorts(deviceNames: [2: "iPhone"], reportingPorts: [2])
        #expect(tracker.pendingPorts(deviceNames: nil, reportingPorts: []).isEmpty)
        #expect(tracker.pendingPorts(deviceNames: [2: "iPhone"], reportingPorts: []).isEmpty)
    }

    @Test
    func unpluggingADeviceStartsOver() {
        let clock = FakeClock()
        let tracker = startedTracker(clock)

        _ = tracker.pendingPorts(deviceNames: [2: "iPhone"], reportingPorts: [2])
        _ = tracker.pendingPorts(deviceNames: [:], reportingPorts: [])
        clock.now += 200
        #expect(tracker.pendingPorts(deviceNames: [2: "Apple Watch Magnetic Charging Cable"], reportingPorts: [])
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
        #expect(graph.destinations.map(\.value) == ["18.7W", "1.3W"])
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
