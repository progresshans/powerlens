import CoreGraphics
import Foundation
import IOKit.ps
import Testing
@testable import PowerLens

struct PowerFlowDeviceOutputTests {
    private func phone(_ watts: Double) -> PortPowerOutput {
        PortPowerOutput(portIndex: 1, watts: watts, voltageV: 5.194, currentA: 2.249, allocatedW: 12)
    }

    private func graph(_ snapshot: TelemetrySnapshot) -> PowerFlowGraph {
        PowerFlowGraph(model: PowerFlowPresentationModel(snapshot: snapshot))
    }

    private func onBattery(systemW: Double, ports: [PortPowerOutput]?) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            powerSource: .battery,
            externalConnected: false,
            batteryCurrentA: -(systemW / 12.25),
            batteryPowerW: systemW,
            adapterInputPowerW: nil,
            systemLoadW: systemW,
            portPowerOutputs: ports
        )
    }

    @Test
    func onBatteryThePortShareLeavesTheBatteryBesideTheMac() {
        let graph = graph(onBattery(systemW: 20, ports: [phone(11.4)]))

        #expect(graph.state == .discharging)
        #expect(graph.sources.map(\.endpoint) == [.battery])
        #expect(graph.destinations.map(\.endpoint) == [.mac, .devices])
        #expect(graph.destinations.map(\.value) == ["8.6W", "11.4W"])
        #expect(graph.links == [
            .init(from: .battery, to: .mac, watts: 8.6),
            .init(from: .battery, to: .devices, watts: 11.4),
        ])
    }

    @Test
    func chargingKeepsTheBatteryOnTheBottomRow() {
        let sample = makeTelemetrySnapshot(
            isCharging: true,
            batteryCurrentA: 3.44,
            batteryPowerW: -46.4,
            adapterInputPowerW: 63.6,
            systemLoadW: 17.2,
            portPowerOutputs: [phone(10)]
        )
        let graph = graph(sample)
        let status = PowerStatusPresentation(snapshot: sample, resolvedState: nil)

        #expect(status.subtitle == L10n.tr("status.subtitle.chargingWithDevices", "7.2W", "10.0W", "46.4W"))
        #expect(graph.state == .charging)
        #expect(graph.destinations.map(\.endpoint) == [.mac, .devices, .battery])
        #expect(graph.destinations.map(\.value) == ["7.2W", "10.0W", "46.4W"])
        #expect(graph.links.map(\.watts) == [7.2, 10, 46.4])
    }

    @Test
    func withChargerAndBatteryBothSupplyingTheSourcesGatherThenDivide() {
        let hub = PortPowerOutput(portIndex: 3, watts: 1.2, voltageV: nil, currentA: nil, allocatedW: nil)
        let snapshot = makeTelemetrySnapshot(
            batteryCurrentA: -0.4,
            batteryPowerW: 3.8,
            adapterInputPowerW: 9.1,
            systemLoadW: 12.9,
            portPowerOutputs: [phone(5), hub]
        )
        let graph = graph(snapshot)
        let layout = PowerFlowRibbonLayout(graph: graph, size: CGSize(width: 400, height: 150), metrics: .compact)
        let tooltip = PowerFlowTooltip.text(snapshot: snapshot)

        #expect(graph.state == .underpowered)
        #expect(graph.sources.map(\.endpoint) == [.charger, .battery])
        #expect(graph.destinations.map(\.endpoint) == [.mac, .devices])
        #expect(graph.destinations.map(\.value) == ["6.7W", "6.2W"])
        // Every strand carries a measured value; nothing is shared out by guess.
        #expect(graph.links == [
            .init(from: .charger, to: .merge, watts: 9.1),
            .init(from: .battery, to: .merge, watts: 3.8),
            .init(from: .merge, to: .split, watts: 12.9),
            .init(from: .split, to: .mac, watts: 6.7),
            .init(from: .split, to: .devices, watts: 6.2),
        ])
        // Sources only gather and destinations only divide, so no strands cross.
        let merge = layout.ribbons.first { $0.from == .merge }
        #expect(merge?.start.y == 75)
        #expect(merge?.end.y == 75)
        #expect(layout.ribbons.filter { $0.to == .merge }.allSatisfy { $0.end == merge?.start })
        #expect(layout.ribbons.filter { $0.from == .split }.allSatisfy { $0.start == merge?.end })
        #expect(tooltip.contains(L10n.text("ui.flow.tooltip.devicesMerged")))
        #expect(tooltip.contains(L10n.tr("ui.flow.tooltip.devicesSplit", "6.7W", "12.9W", "6.2W")))
    }

    @Test
    func withChargerAndBatteryBothSupplyingOnlyTheMacNothingGathers() {
        let graph = graph(makeTelemetrySnapshot(
            batteryCurrentA: -0.4,
            batteryPowerW: 3.8,
            adapterInputPowerW: 9.1,
            systemLoadW: 12.9
        ))

        #expect(graph.links == [
            .init(from: .charger, to: .mac, watts: 9.1),
            .init(from: .battery, to: .mac, watts: 3.8),
        ])
    }

    @Test
    func aPortBeingMeasuredWhileBothSourcesSupplyRestsOnTheSplit() {
        let snapshot = makeTelemetrySnapshot(
            batteryCurrentA: -0.4,
            batteryPowerW: 3.8,
            adapterInputPowerW: 9.1,
            systemLoadW: 12.9,
            pendingPortOutputs: [PendingPortOutput(portIndex: 2, deviceName: "iPhone")]
        )
        let graph = graph(snapshot)
        let layout = PowerFlowRibbonLayout(graph: graph, size: CGSize(width: 400, height: 150), metrics: .compact)

        #expect(graph.destinations.map(\.endpoint) == [.mac, .devices])
        #expect(layout.ribbons.filter(\.isResting).map(\.from) == [.split])
        #expect(!graph.links.contains { $0.to == .devices })
    }

    @Test(arguments: [8.2, 9.0])
    func anIdleOrFlooredChargerDoesNotFeedTheUSBStrand(discharge: Double) {
        func sample(measuring: Bool) -> TelemetrySnapshot {
            makeTelemetrySnapshot(
                batteryCurrentA: -discharge / 12.25, batteryPowerW: discharge, adapterInputPowerW: 0,
                systemLoadW: 8.2, powerMeasurementSetSource: .smc,
                portPowerOutputs: measuring ? [] : [phone(2)],
                pendingPortOutputs: measuring ? [.init(portIndex: 1, deviceName: "Phone")] : []
            )
        }

        let snapshot = sample(measuring: false)
        let model = PowerFlowPresentationModel(snapshot: snapshot)
        let flow = PowerFlowGraph(model: model)
        #expect(flow.sources.map(\.watts) == [0, 8.2])
        #expect(!model.mergesSources)
        #expect(flow.links == [
            .init(from: .battery, to: .mac, watts: 6.2),
            .init(from: .battery, to: .devices, watts: 2),
        ])
        #expect(!PowerFlowTooltip.text(snapshot: snapshot).contains(L10n.text("ui.flow.tooltip.devicesMerged")))

        let pending = graph(sample(measuring: true))
        let layout = PowerFlowRibbonLayout(graph: pending, size: CGSize(width: 400, height: 150), metrics: .compact)
        #expect(layout.ribbons.filter(\.isResting).map(\.from) == [.battery])
    }

    @Test
    func aPendingPortRemainsVisibleWithoutInventingAnUnbalancedFlow() {
        let sample = makeTelemetrySnapshot(
            batteryCurrentA: .nan, systemLoadW: 12,
            pendingPortOutputs: [.init(portIndex: 2, deviceName: "Phone")]
        )
        let flow = graph(sample)
        #expect(flow.state == .unknown)
        #expect(flow.links.isEmpty)
        #expect(flow.destinations.map(\.value) == ["12.0W", L10n.text("flow.value.measuring")])
    }

    @Test(arguments: [true, false])
    func roundingEachPortDownCannotHideAnImpossibleRawTotal(hasSystemSensor: Bool) {
        let second = PortPowerOutput(portIndex: 2, watts: 5.049, voltageV: nil, currentA: nil, allocatedW: nil)
        let snapshot = makeTelemetrySnapshot(
            powerSource: .battery, externalConnected: false, batteryCurrentA: -10.06 / 12.25,
            batteryPowerW: 10.06, adapterInputPowerW: nil, systemLoadW: hasSystemSensor ? 10.06 : nil,
            portPowerOutputs: [phone(5.049), second]
        )
        let readings = PowerFlowReadings(snapshot: snapshot)
        #expect(readings.systemPowerSource == (hasSystemSensor ? .measured : .powerBalance))
        #expect(readings.deviceSplit == nil)
        #expect(graph(snapshot).destinations.map(\.value) == ["10.1W"])
        #expect(snapshot.primaryDisplayedPower?.watts == 10.1)
        #expect(PowerFlowTooltip.text(snapshot: snapshot).contains(
            L10n.tr("ui.flow.tooltip.devicesNotSplit", "10.098W")
        ))
    }

    @Test
    func aPortReadingLeftFromAnUnpluggedDeviceCannotTakeTheWholeSystemReading() {
        let snapshot = onBattery(systemW: 6.1, ports: [phone(11.4)])
        let model = PowerFlowPresentationModel(snapshot: snapshot)

        #expect(model.deviceSplit == nil)
        #expect(graph(snapshot).destinations.map(\.endpoint) == [.mac])
        #expect(graph(snapshot).destinations.first?.value == "6.1W")
        #expect(PowerFlowTooltip.text(snapshot: snapshot).contains(
            L10n.tr("ui.flow.tooltip.devicesNotSplit", "11.4W")
        ))
    }

    @Test(arguments: [nil, [PortPowerOutput]()])
    func withoutPortOutputTheFlowIsUnchanged(_ ports: [PortPowerOutput]?) {
        let snapshot = onBattery(systemW: 20, ports: ports)

        #expect(graph(snapshot).destinations.map(\.endpoint) == [.mac])
        #expect(!PowerFlowTooltip.text(snapshot: snapshot).contains(L10n.text("ui.flow.tooltip.portTiming")))
    }

    @Test
    func theTooltipShowsTheSplitAndEachPort() {
        let tooltip = PowerFlowTooltip.text(snapshot: onBattery(systemW: 20, ports: [phone(11.4)]))

        #expect(tooltip.contains(L10n.tr("ui.flow.tooltip.devicesSplit", "8.6W", "20.0W", "11.4W")))
        #expect(tooltip.contains(L10n.tr("ui.flow.tooltip.port", "1", "11.4W", "5.194V", "2.249A")))
        #expect(tooltip.contains(L10n.text("ui.flow.tooltip.portTiming")))
    }

    @Test
    func threeDestinationsSitInEqualBands() {
        let graph = graph(makeTelemetrySnapshot(
            isCharging: true,
            batteryCurrentA: 3.44,
            batteryPowerW: -46.4,
            adapterInputPowerW: 63.6,
            systemLoadW: 17.2,
            portPowerOutputs: [phone(10)]
        ))
        let layout = PowerFlowRibbonLayout(
            graph: graph,
            size: CGSize(width: 400, height: 150),
            metrics: .compact
        )

        #expect(layout.destinationCenters == [25, 75, 125])
        #expect(layout.sourceCenters == [75])
    }

    @Test @MainActor
    func everyPortIsOneUSBPortsStrandAndEachIsListedInTheDetails() {
        let hub = PortPowerOutput(portIndex: 3, watts: 1.271, voltageV: 5.216, currentA: 0.243, allocatedW: nil, deviceName: "USB 2.0 Hub")
        let iPhone = PortPowerOutput(portIndex: 2, watts: 11.728, voltageV: 5.2, currentA: 2.256, allocatedW: 12, deviceName: "iPhone")
        let unnamed = PortPowerOutput(portIndex: 1, watts: 0.5, voltageV: nil, currentA: nil, allocatedW: nil)
        let snapshot = onBattery(systemW: 30, ports: [iPhone, hub, unnamed])
        let graph = graph(snapshot)

        #expect(graph.destinations.map(\.endpoint) == [.mac, .devices])
        #expect(graph.destinations.map(\.value) == ["16.5W", "13.5W"])
        #expect(PowerFlowRibbonDiagram.title(.devices) == L10n.text("flow.node.devices"))
        #expect(TelemetryDetailRows.popoverUSBPorts(snapshot).map(\.0) == [
            L10n.tr("ui.detail.usbPort", "1"), "iPhone", "USB 2.0 Hub",
        ])
        #expect(TelemetryDetailRows.popoverUSBPorts(snapshot).map(\.1) == [
            "0.5W",
            "\(L10n.tr("ui.detail.usbPort", "2")) · 11.7W",
            "\(L10n.tr("ui.detail.usbPort", "3")) · 1.3W",
        ])
    }

    @Test
    func aPortThatRoundsToNothingAddsNothingToTheStrand() {
        let idle = PortPowerOutput(portIndex: 4, watts: 0.04, voltageV: nil, currentA: nil, allocatedW: nil)
        let graph = graph(onBattery(systemW: 20, ports: [phone(11.4), idle]))

        #expect(graph.destinations.map(\.value) == ["8.6W", "11.4W"])
    }

    @Test
    func noPortSupplyingPowerHidesTheUSBPortsDetails() {
        #expect(TelemetryDetailRows.popoverUSBPorts(onBattery(systemW: 20, ports: nil)).isEmpty)
        #expect(TelemetryDetailRows.popoverUSBPorts(onBattery(systemW: 20, ports: [])).isEmpty)
    }

    @Test
    func theTooltipNamesEachPortsDevice() {
        let named = PortPowerOutput(
            portIndex: 2, watts: 11.7, voltageV: 5.2, currentA: 2.25, allocatedW: 12, deviceName: "iPhone"
        )
        let snapshot = onBattery(systemW: 20, ports: [named])

        #expect(PowerFlowTooltip.text(snapshot: snapshot).contains(L10n.tr(
            "ui.flow.tooltip.port",
            L10n.tr("ui.flow.tooltip.portNamed", "2", "iPhone"),
            "11.7W",
            "5.2V",
            "2.25A"
        )))
    }

    @Test
    func theMapperNamesPortsFromTheUSBDevicesOnThem() {
        let report = PortPowerReport([
            ["PortIndex": 2, "Watts": 11_728],
            ["PortIndex": 3, "Watts": 1_271],
            ["PortIndex": 1, "Watts": 500],
        ])
        let outputs = PortArrivalTracker().resolve(
            connections: [2: .init(devices: [10: "iPhone"]), 3: .init(devices: [20: "USB 2.0 Hub"])],
            report: report
        ).outputs

        #expect(outputs.map(\.deviceName) == ["iPhone", "USB 2.0 Hub", nil])
    }

    @Test
    func deviceTreeValuesTieAUSBControllerToItsPort() {
        #expect(USBPortDeviceNames.isPortController(Data("usb-drd\0".utf8)))
        #expect(USBPortDeviceNames.isPortController(Data("pci-c\0".utf8)))
        #expect(!USBPortDeviceNames.isPortController(Data("usb-drd-port-hs\0".utf8)))
        #expect(!USBPortDeviceNames.isPortController(Data("pci-bridge\0".utf8)))
        #expect(USBPortDeviceNames.portNumber(Data([0x02, 0, 0, 0])) == 2)
        #expect(USBPortDeviceNames.portNumber(Data([0x02])) == nil)
        #expect(USBPortDeviceNames.portNumber(Data([0, 0, 0, 0])) == nil)
        #expect(USBPortDeviceNames.label(["USB3.0 Hub", "USB2.0 Hub", "USB3.0 Hub"]) == "USB2.0 Hub, USB3.0 Hub")
        #expect(USBPortDeviceNames.label(["B", "A"]) == USBPortDeviceNames.label(["A", "B"]))
    }

    @Test
    func liveReadoutsShowTheMacShareThatTheFlowShows() {
        let snapshot = onBattery(systemW: 20, ports: [phone(11.4)])
        let status = PowerStatusPresentation(snapshot: snapshot, resolvedState: nil)

        #expect(PowerFlowReadings(snapshot: snapshot).macPower?.watts == 8.6)
        #expect(status.subtitle == L10n.tr("status.subtitle.macUsing", "8.6W"))
    }

    @Test
    func aStalePortReadingWhileBothSourcesSupplyIsNotCalledPartOfTheMac() {
        let tooltip = PowerFlowTooltip.text(snapshot: makeTelemetrySnapshot(
            batteryCurrentA: -0.4,
            batteryPowerW: 3.8,
            adapterInputPowerW: 2.3,
            systemLoadW: 6.1,
            portPowerOutputs: [phone(11.4)]
        ))

        #expect(tooltip.contains(L10n.tr("ui.flow.tooltip.devicesNotSplit", "11.4W")))
        #expect(!tooltip.contains(L10n.text("ui.flow.tooltip.devicesMerged")))
    }

    @Test
    func aPortTotalThatRoundsToTheSystemReadingExplainsWhyItWasNotSubtracted() {
        let port = PortPowerOutput(portIndex: 1, watts: 5.02, voltageV: nil, currentA: nil, allocatedW: nil)
        let snapshot = onBattery(systemW: 5.04, ports: [port])

        #expect(PowerFlowReadings(snapshot: snapshot).deviceSplit == nil)
        #expect(PowerFlowTooltip.text(snapshot: snapshot).contains(L10n.tr("ui.flow.tooltip.devicesNotSplit", "5.02W")))
    }

    @Test
    func theMenuBarShowsTheMacShare() {
        let snapshot = onBattery(systemW: 20, ports: [phone(11.4)])

        #expect(snapshot.primaryDisplayedPower?.watts == 8.6)
    }

    @Test
    func aPortShareThatRoundsToNothingNeedsNoNote() {
        let tooltip = PowerFlowTooltip.text(snapshot: onBattery(systemW: 20, ports: [phone(0.04)]))

        #expect(!tooltip.contains(L10n.tr("ui.flow.tooltip.devicesNotSplit", "0.04W")))
        #expect(tooltip.contains(L10n.text("ui.flow.tooltip.portTiming")))
    }

    @Test
    func theMapperReadsEachPortThatSuppliesPower() throws {
        let snapshot = try LivePrecisionTelemetrySnapshotMapper(
            powerSourceInfo: [kIOPSPowerSourceStateKey: kIOPMBatteryPowerKey],
            batteryRegistry: [
                "ExternalConnected": false,
                "PowerOutDetails": [
                    [
                        "PortIndex": 1, "Watts": 11_682, "AdapterVoltage": 5_194,
                        "Current": 2_249, "USBWakePoolPowermW": 12_000,
                    ],
                    ["PortIndex": 2, "Watts": 0, "AdapterVoltage": 0, "Current": 0],
                ] as [[String: Any]],
            ],
            adapterDetails: [:],
            smcPower: nil,
            environment: makeEnvironment()
        ).snapshot()

        #expect(snapshot.portPowerOutputs == [
            PortPowerOutput(portIndex: 1, watts: 11.682, voltageV: 5.194, currentA: 2.249, allocatedW: 12),
        ])
    }

    @Test
    func noPowerOutDetailsMeansNoPortSuppliesPower() {
        #expect(PortPowerReport(nil).samples.isEmpty)
        #expect(PortPowerReport("unexpected").samples.isEmpty)
    }
}

private func makeEnvironment() -> TelemetryReadEnvironment {
    TelemetryReadEnvironment(
        lowPowerModeEnabled: false,
        thermalState: .nominal,
        frontmostApplication: FrontmostApplicationInfo(bundleIdentifier: nil, localizedName: nil)
    )
}
