import Foundation
import Testing
@testable import PowerLens

struct USBPowerBoundsTests {
    private func sample(
        total: Double = 24.3, outputs: [Double] = [7.8], pending: Bool = true,
        battery: Double = 0, connected: Bool = true, coverage: USBPowerCoverage? = nil
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            powerSource: connected ? .ac : .battery, isCharging: battery < 0, externalConnected: connected,
            batteryCurrentA: -battery / 12.25, batteryPowerW: battery,
            adapterInputPowerW: connected ? total - battery : nil, systemLoadW: total,
            portPowerOutputs: outputs.enumerated().map { index, watts in
                .init(portIndex: index + 1, watts: watts, voltageV: nil, currentA: nil, allocatedW: nil)
            },
            pendingPortOutputs: pending ? [.init(portIndex: 4, deviceName: "Hub")] : [],
            usbPowerCoverage: coverage
        )
    }

    @Test
    func livePowerChangesFromBoundsToOrdinaryValuesWhenCoverageRecovers() {
        for partial in [true, false] {
            let s = sample(pending: partial, battery: -10)
            let live = LivePowerPresentation(snapshot: s, resolvedState: nil, diagnostics: [], isAwaitingSource: false)
            let mac = partial ? "≤\u{2009}16.5W" : "16.5W"
            let usb = partial ? "≥\u{2009}7.8W" : "7.8W"
            #expect(live.graph.destinations.map(\.value) == [mac, usb, "10.0W"])
            #expect(live.graph.sources.map(\.value) == ["34.3W"])
            #expect(live.graph.links.map(\.watts) == [16.5, 7.8, 10])
            #expect(live.macPower?.formatted == mac)
            #expect(live.status.subtitle == L10n.tr("status.subtitle.chargingWithDevices", mac, usb, "10.0W"))
            #expect(live.tooltip.contains(L10n.text("flow.note.partialUSB")) == partial)
            let exact = L10n.tr("ui.flow.tooltip.devicesSplit", "16.5W", "24.3W", "7.8W")
            #expect(live.tooltip.contains(exact) == !partial)
            #expect(live.tooltip.contains(mac) && live.tooltip.contains(usb))
            #expect(s.recordedUSBOutputW == (partial ? nil : 7.8))
        }
    }

    @Test(arguments: [
        (24.24, [2.651, 2.489], "19.1W", "5.1W"),
        (24.3, [7.899], "16.5W", "7.8W"),
        (24.3, [7.7999], "16.6W", "7.7W"),
        (24.301, [7.8], "16.6W", "7.8W"),
        (24.3004, [7.8], "16.6W", "7.8W"),
        (24.3, [4.4, 3.4], "16.5W", "7.8W"),
    ])
    func partialReadingsRoundOutwardAfterSummingTheKnownPorts(
        total: Double, outputs: [Double], maximum: String, minimum: String
    ) {
        let s = sample(total: total, outputs: outputs)
        let graph = PowerFlowGraph(model: .init(snapshot: s))
        #expect(graph.destinations.map(\.value) == ["≤\u{2009}" + maximum, "≥\u{2009}" + minimum])
        #expect(s.portPowerOutputs?.map(\.watts) == outputs)
        #expect(s.recordedUSBOutputW == nil)
    }

    @Test
    func boundsAreLimitedToTheTwoDestinationsOnBatteryOrDuringAssist() {
        for connected in [false, true] {
            let s = sample(battery: connected ? 5.3 : 24.3, connected: connected)
            let live = LivePowerPresentation(snapshot: s, resolvedState: nil, diagnostics: [], isAwaitingSource: false)
            #expect(live.graph.destinations.map(\.value) == ["≤\u{2009}16.5W", "≥\u{2009}7.8W"])
            #expect(live.graph.sources.map(\.value) == (connected ? ["19.0W", "5.3W"] : ["24.3W"]))
            if connected {
                #expect(live.tooltip.contains(L10n.text("ui.flow.tooltip.devicesMerged")))
                #expect(ConfirmedPowerDeliveryShortfall(snapshot: s)?.usbOutput?.watts == 7.8)
            } else {
                #expect(live.status.subtitle.contains("≤\u{2009}16.5W"))
            }
        }
    }

    @Test
    func displayBoundsLeaveTheBalancedRibbonWeightsAlone() {
        let s = sample(total: 24.24, outputs: [2.651, 2.489])
        let complete = sample(total: 24.24, outputs: [2.651, 2.489], pending: false)
        let graph = PowerFlowGraph(model: .init(snapshot: s))
        let previous = PowerFlowGraph(model: .init(snapshot: complete))
        #expect(graph.links == previous.links)
        #expect(graph.structure == previous.structure)
        #expect(graph.destinations.map(\.value) == ["≤\u{2009}19.1W", "≥\u{2009}5.1W"])
        #expect(previous.destinations.map(\.value) == ["19.0W", "5.2W"])
        #expect(s.menuBarTitle == "80% · 19.1W")
        #expect(complete.menuBarTitle == "80% · 19.0W")
    }

    @Test(arguments: [USBPowerCoverage.complete, .partial, .unverified, .scanFailed])
    func theMenuBarRepeatsTheDiagramsNumberForTheMac(coverage: USBPowerCoverage) throws {
        for total in stride(from: 6.0, through: 30, by: 0.537) {
            for outputs in [[], [0.03], [0.076], [0.1], [2.651, 2.489]] as [[Double]] {
                for pending in [false, true] {
                    let s = sample(total: total, outputs: outputs, pending: pending, coverage: coverage)
                    let mac = try #require(PowerFlowGraph(model: .init(snapshot: s)).destinations.first?.value)
                    #expect(s.menuBarTitle == "80% · " + mac.replacingOccurrences(of: "≤\u{2009}", with: ""))
                }
            }
        }
    }

    /// A hub that reports nothing, alone or beside a device that draws less
    /// than the display can show.
    @MainActor
    @Test(arguments: [[], [0.076]] as [[Double]])
    func anUnmeasuredDeviceStillLimitsTheMac(outputs: [Double]) throws {
        let note = L10n.text("flow.note.partialUSB")
        for connected in [true, false] {
            let s = sample(outputs: outputs, pending: false, battery: connected ? 0 : 24.3,
                           connected: connected, coverage: .partial)
            let live = LivePowerPresentation(snapshot: s, resolvedState: nil, diagnostics: [], isAwaitingSource: false)
            #expect(live.graph.destinations.map(\.value) == ["≤\u{2009}24.3W"])
            #expect(live.graph.sources.map(\.value) == ["24.3W"])
            #expect(live.graph.hasPartialUSB)
            #expect(live.macPower?.formatted == "≤\u{2009}24.3W")
            #expect(live.tooltip.components(separatedBy: note).count == 2)
            let spoken = PowerFlowRibbonDiagram(graph: live.graph, style: .compact).accessibilityText
            #expect(spoken.contains(L10n.tr("flow.value.atMost", "24.3W")) && spoken.contains(note))
            #expect(s.recordedUSBOutputW == nil)
            if !connected {
                #expect(live.status.subtitle == L10n.tr("status.subtitle.macUsing", L10n.tr("flow.value.atMost", "24.3W")))
            }
        }
        let charging = LivePowerPresentation(
            snapshot: sample(outputs: outputs, pending: false, battery: -10, coverage: .partial),
            resolvedState: nil, diagnostics: [], isAwaitingSource: false
        )
        #expect(charging.graph.destinations.map(\.value) == ["≤\u{2009}24.3W", "10.0W"])
        #expect(charging.status.subtitle == L10n.tr("status.subtitle.chargingPartial", "≤\u{2009}24.3W", "10.0W"))
        #expect(charging.status.spokenSubtitle
            == L10n.tr("status.subtitle.chargingPartial", L10n.tr("flow.value.atMost", "24.3W"), "10.0W"))
    }

    @Test
    func aMissingOrRejectedSplitCannotInventANumericUSBMinimum() {
        for outputs in [[], [0.01], [0.06], [24.3], [26]] as [[Double]] {
            let s = sample(outputs: outputs)
            #expect(s.menuBarTitle == "80% · 24.3W")
            let graph = PowerFlowGraph(model: .init(snapshot: s))
            #expect(graph.destinations.map(\.value) == ["24.3W", L10n.text("flow.value.measuring")])
            #expect(!PowerFlowTooltip.text(snapshot: s).contains(L10n.text("flow.note.partialUSB")))
        }
    }

    @MainActor
    @Test
    func bothDiagramsReadTheLimitsAndTheReasonOnce() throws {
        let mac = L10n.tr("flow.value.atMost", "16.5W")
        let usb = L10n.tr("flow.value.atLeast", "7.8W")
        let note = L10n.text("flow.note.partialUSB")
        var state = LiveTelemetryState()
        var tracker = PowerStateTracker()
        for partial in [true, false, true] {
            let s = sample(pending: partial, battery: -10)
            state.accept(.init(snapshot: s, activeEngine: .livePrecision),
                         resolvedState: tracker.resolve(s), attemptedAt: s.timestamp)
            let live = try #require(state.presentation)
            #expect(live.graph.hasPartialUSB == partial)
            let spoken = L10n.tr("status.subtitle.chargingWithDevices", mac, usb, "10.0W")
            #expect(live.status.spokenSubtitle == (partial ? spoken : nil))
            for style in [PowerFlowRibbonDiagram.Style.compact, .large] {
                let diagram = PowerFlowRibbonDiagram(graph: live.graph, style: style)
                let label = diagram.accessibilityText
                #expect(label.contains(mac) == partial)
                #expect(label.contains(usb) == partial)
                #expect(label.components(separatedBy: note).count == (partial ? 2 : 1))
                #expect(!label.contains("≤") && !label.contains("≥"))
            }
        }
    }

    @Test(arguments: [AppLanguage.english, .korean])
    func explanationAndSpokenBoundsAreLocalized(language: AppLanguage) {
        for key in ["flow.note.partialUSB", "flow.value.atMost", "flow.value.atLeast"] {
            let text = language.bundle.localizedString(forKey: key, value: nil, table: "Localizable")
            #expect(text != key && !text.isEmpty)
            if key.hasPrefix("flow.value") { #expect(text.contains("%@")) }
        }
    }
}
