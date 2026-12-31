import Combine
import Foundation
import Testing
@testable import PowerLens

struct PowerLensStoreTests {

    @Test
    func aReadThatNeverStartsReportsATimeout() async {
        let reader = CountingTelemetryReader(snapshot: makeTelemetrySnapshot())
        await #expect(throws: StoreTestWaitError.timedOut("telemetry read count >= 1")) {
            try await reader.waitForReadCount(1, timeout: .milliseconds(20))
        }
        #expect(await reader.readCount() == 0)
    }

    @Test
    func anAlreadyObservedReadCanBeAwaitedAgain() async throws {
        let reader = CountingTelemetryReader(snapshot: makeTelemetrySnapshot())
        _ = try await reader.readSnapshot(preference: .compatible)
        try await waitForReadCount(1, in: reader)
        try await waitForReadCount(1, in: reader)
        #expect(await reader.readCount() == 1)
    }

    @Test
    @MainActor
    func stableDiagnosticIdentityStillDeliversEachAcceptedSampleToNotifications() async {
        let first = makeTelemetrySnapshot(batteryTemperatureC: 40)
        let second = makeTelemetrySnapshot(batteryTemperatureC: 40)
        let store = PowerLensStore(telemetryReader: SequenceTelemetryReader(snapshots: [first, second]),
                                  historyStore: StubHistoryStore(), startsAutomatically: false)
        var events: [[DiagnosticItem]] = []
        let subscription = store.diagnosticUpdates.sink { events.append($0) }
        await store.refreshOnce()
        await store.refreshOnce()
        #expect(events.count == 2)
        #expect(events.first == events.last)
        store.refreshMenuBarLocalization()
        #expect(events.count == 2)
        store.receivePowerSourceObservation(.init(externalConnected: false, observedAt: .now), reason: .powerSourceChanged)
        await store.refreshOnce()
        #expect(events.count == 2)
        withExtendedLifetime(subscription) {}
    }

    @Test(arguments: [PowerSourceObservationReason.powerSourceChanged, .wake])
    @MainActor
    func sourceChangesCancelOnlyPendingPowerAlerts(reason: PowerSourceObservationReason) async throws {
        let snapshot = makeTelemetrySnapshot(
            batteryCurrentA: -0.6, batteryPowerW: 7.35, adapterInputPowerW: 19, systemLoadW: 26.35,
            adapterMaxPowerW: 20, fullChargeCapacityMah: 4_000, batteryTemperatureC: 41
        )
        let store = PowerLensStore(
            telemetryReader: SequenceTelemetryReader(snapshots: [snapshot]), historyStore: StubHistoryStore(),
            energyModeReader: StubEnergyModeReader([.standard]), startsAutomatically: false,
            powerStateConfiguration: .init(transientAssistGrace: 0, shortfallEvidenceConfirmation: 0)
        )
        let center = DiagnosticsNotifierTests.Center()
        let notifier = DiagnosticsNotifier(center: center, enabled: { true })
        let subscription = notifier.observe(store)
        defer { subscription.cancel() }
        await store.refreshOnce()
        let original = store.diagnostics
        let warning = try #require(original.first { $0.kind == .powerDeliveryShortfall })
        let otherTitles = original.filter { $0.kind == .temperatureHigh || $0.kind == .batteryHealthWear }.map(\.title)
        #expect(otherTitles.count == 2)
        try #require(center.checks.count == 1)
        store.receivePowerSourceObservation(.init(externalConnected: reason == .wake, observedAt: .now), reason: reason)
        center.respond()
        #expect(center.sent.map(\.content.title) == otherTitles)

        // A cancelled submission cannot start the quiet period.
        notifier.process(diagnostics: original)
        center.respond()
        #expect(center.sent.map(\.content.title) == otherTitles + [warning.title])

        // A successful submission survives subsequent power changes.
        notifier.process(diagnostics: original)
        store.receivePowerSourceObservation(.init(externalConnected: true, observedAt: .now), reason: .wake)
        center.respond()
        notifier.process(diagnostics: original)
        center.respond()
        #expect(center.sent.map(\.content.title) == otherTitles + [warning.title])
    }

    @Test
    @MainActor
    func repeatedMetadataEventsCoalesceAndCannotPublishAnOlderMode() async {
        let reader = ControlledEnergyModeReader()
        var starts = reader.starts.makeAsyncIterator()
        let store = PowerLensStore(historyStore: StubHistoryStore(), energyModeReader: reader,
                                   startsAutomatically: false)
        store.presentationDidBecomeActive()
        _ = await starts.next()
        for _ in 0..<12 { store.presentationDidBecomeActive() }
        #expect(await reader.readCount == 1)
        await reader.finish(.highPower)
        _ = await starts.next()
        #expect(store.energyMode == nil)
        await reader.finish(.automatic)
        await store.energyModeTask?.value
        #expect(store.energyMode == .automatic)
        #expect(await reader.readCount == 2)
        #expect(await reader.maximumConcurrentReads == 1)
    }

    @Test
    @MainActor
    func failedHistoryReadsArePropagatedToEveryConsumer() async {
        let store = PowerLensStore(historyStore: StubHistoryStore(failRead: true), startsAutomatically: false)
        await #expect(throws: (any Error).self) { _ = try await store.recentPowerHistory() }
        await #expect(throws: (any Error).self) { _ = try await store.loadInsights(for: .all) }
        await #expect(throws: (any Error).self) { _ = try await store.exportSnapshots(for: .all) }
        #expect(store.historyHealth == .degraded)
    }

    @Test
    @MainActor
    func reopeningAnotherSurfaceRefreshesMetadataWithoutChangingCadence() async {
        let modes = StubEnergyModeReader([.highPower, .automatic])
        let store = PowerLensStore(telemetryReader: CountingTelemetryReader(snapshot: makeTelemetrySnapshot()),
            historyStore: StubHistoryStore(), energySampler: EmptyEnergySampler(),
            energyModeReader: modes, startsAutomatically: false)
        store.updatePresentationActivity(popover: false, dashboard: true, settings: false)
        store.presentationDidBecomeActive()
        await store.energyModeTask?.value
        #expect(store.energyMode == .highPower)
        store.updatePresentationActivity(popover: true, dashboard: true, settings: false)
        store.presentationDidBecomeActive()
        await store.energyModeTask?.value
        #expect(store.energyMode == .automatic)
        #expect(await modes.readCount == 2)
    }

    @Test
    @MainActor
    func settingsAndHistoryDoNotStartProcessEnergySampling() async {
        let sampler = CountingEnergySampler()
        let store = PowerLensStore(telemetryReader: CountingTelemetryReader(snapshot: makeTelemetrySnapshot()),
            historyStore: StubHistoryStore(), energySampler: sampler,
            energyModeReader: StubEnergyModeReader([.standard]), startsAutomatically: false)
        store.updatePresentationActivity(popover: false, dashboard: false, settings: true)
        await store.refreshOnce()
        #expect(await sampler.sampleCount == 0)
        store.setDashboardEnergyDemand(false)
        store.updatePresentationActivity(popover: false, dashboard: true, settings: true)
        await store.refreshOnce()
        #expect(await sampler.sampleCount == 0)
        store.updatePresentationActivity(popover: true, dashboard: true, settings: true)
        await store.refreshOnce()
        await waitForEnergyApps(in: store)
        #expect(await sampler.sampleCount == 1)
        store.updatePresentationActivity(popover: false, dashboard: true, settings: true)
        #expect(store.topEnergyApps.isEmpty)
        await store.refreshOnce()
        #expect(await sampler.sampleCount == 1)
    }

    @Test
    @MainActor
    func sampleAndInterpretationArePublishedInTheSameState() async {
        let snapshot = makeTelemetrySnapshot(isCharging: true, batteryCurrentA: 1, batteryPowerW: -12)
        let store = PowerLensStore(telemetryReader: CountingTelemetryReader(snapshot: snapshot),
            historyStore: StubHistoryStore(), energySampler: EmptyEnergySampler(), startsAutomatically: false)
        var frames: [LiveTelemetryState] = []
        let subscription = store.$live.sink { frames.append($0) }
        await store.refreshOnce()
        for frame in frames where frame.snapshot != nil {
            #expect(frame.resolvedState?.externalPowerState == .charging)
            #expect(frame.health == .live)
            #expect(frame.presentation?.status.tone == .charging)
            #expect(frame.menuBar.batteryBadge == .chargingBolt)
        }
        #expect(frames.filter { $0.snapshot != nil }.count == 1)
        withExtendedLifetime(subscription) {}
    }
    @Test
    @MainActor
    func energyModeIsReadAgainWhenThePowerSourceChanges() async {
        // High Power on the charger and Automatic on battery leave Low Power
        // Mode off in both states, so only the source change can trigger this.
        let start = Date(timeIntervalSince1970: 1_775_000_000)
        let charger = makeTelemetrySnapshot(timestamp: start)
        let reader = StubEnergyModeReader([.highPower, .automatic])
        let store = PowerLensStore(
            telemetryReader: CountingTelemetryReader(snapshot: charger),
            historyStore: StubHistoryStore(),
            energySampler: EmptyEnergySampler(),
            energyModeReader: reader,
            startsAutomatically: false,
            now: { start }
        )
        await store.refreshOnce()

        store.setRefreshCadence(.interactive)
        await store.energyModeTask?.value
        #expect(store.energyMode == .highPower)

        store.receivePowerSourceObservation(
            .init(externalConnected: false, observedAt: start.addingTimeInterval(1)),
            reason: .powerSourceChanged
        )
        await store.energyModeTask?.value
        #expect(store.energyMode == .automatic)
    }

    @Test
    @MainActor
    func energyModeIsReadOnLowPowerChangesAndManualRefreshOnly() async {
        let start = Date(timeIntervalSince1970: 1_775_000_000)
        let normal = makeTelemetrySnapshot(timestamp: start)
        let lowPower = makeTelemetrySnapshot(timestamp: start.addingTimeInterval(3), lowPowerModeEnabled: true)
        let reader = StubEnergyModeReader([.lowPower])
        let store = PowerLensStore(
            telemetryReader: SequenceTelemetryReader(snapshots: [normal, normal, normal, lowPower]),
            historyStore: StubHistoryStore(),
            energySampler: EmptyEnergySampler(),
            energyModeReader: reader,
            startsAutomatically: false,
            now: { start }
        )

        // Ordinary telemetry ticks do not run pmset.
        await store.refreshOnce()
        await store.refreshOnce()
        await store.refreshOnce()
        #expect(await reader.readCount == 0)

        await store.refreshOnce()
        await store.energyModeTask?.value
        #expect(await reader.readCount == 1)
        #expect(store.energyMode == .lowPower)

        store.refreshNow()
        await store.energyModeTask?.value
        #expect(await reader.readCount == 2)
    }

    @Test
    @MainActor
    func recentPowerHistoryReadsSavedHistoryAsBalancedReadings() async throws {
        let now = Date(timeIntervalSince1970: 1_775_000_000)
        let charging = makeTelemetrySnapshot(
            timestamp: now.addingTimeInterval(-120),
            isCharging: true,
            batteryCurrentA: 3.44,
            batteryPowerW: -46.4,
            adapterInputPowerW: 53.6,
            systemLoadW: 7.2
        )
        let onBattery = makeTelemetrySnapshot(
            timestamp: now.addingTimeInterval(-60),
            powerSource: .battery,
            externalConnected: false,
            timeToEmptyMinutes: 240,
            batteryCurrentA: -0.82,
            batteryPowerW: 9.1,
            adapterInputPowerW: 0,
            systemLoadW: 9.1,
            adapterMaxPowerW: nil
        )
        let store = PowerLensStore(
            telemetryReader: CountingTelemetryReader(snapshot: onBattery),
            historyStore: StubHistoryStore(loadedSnapshots: [charging, onBattery]),
            energySampler: EmptyEnergySampler(),
            startsAutomatically: false,
            now: { now }
        )

        let samples = try await store.recentPowerHistory()

        #expect(samples.map(\.date) == [charging.timestamp, onBattery.timestamp])
        #expect(abs((samples.first?.inputW ?? 0) - 53.6) < 0.05)
        #expect(abs((samples.first?.systemW ?? 0) - 7.2) < 0.05)
        // On battery the charger contributes nothing, not "unknown".
        #expect(samples.last?.inputW == 0)
        #expect(abs((samples.last?.systemW ?? 0) - 9.1) < 0.05)
    }

    @Test
    @MainActor
    func insightsAreInvalidatedAfterPersistenceCompletesButNotAfterReads() async throws {
        let snapshot = makeTelemetrySnapshot()
        let gate = HistoryAppendGate()
        var appends = gate.arrivals.makeAsyncIterator()
        let historyStore = StubHistoryStore(appendGate: gate)
        let store = PowerLensStore(
            telemetryReader: CountingTelemetryReader(snapshot: snapshot),
            historyStore: historyStore,
            energySampler: EmptyEnergySampler(),
            startsAutomatically: false,
            now: { snapshot.timestamp }
        )

        let refresh = Task { await store.refreshOnce() }
        _ = await appends.next()
        #expect(store.latest == snapshot)
        #expect(store.historyRevision == 0)

        await gate.finish()
        await refresh.value
        #expect(store.historyRevision == 1)

        _ = try await store.loadInsights(for: .all)
        await store.refreshOnce(persistImmediately: false)
        #expect(store.historyRevision == 1)
    }

    @Test
    @MainActor
    func aCancelledInsightsReadDoesNotReportAHistoryFailure() async {
        let snapshot = makeTelemetrySnapshot()
        let store = PowerLensStore(
            telemetryReader: CountingTelemetryReader(snapshot: snapshot),
            historyStore: StubHistoryStore(),
            energySampler: EmptyEnergySampler(),
            startsAutomatically: false,
            now: { snapshot.timestamp }
        )
        await store.refreshOnce()
        let revision = store.historyRevision

        let read = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.loadInsights(for: .all)
        }
        _ = try? await read.value

        #expect(store.historyHealth == .available)
        #expect(store.historyRevision == revision)
    }

    @Test
    @MainActor
    func insightsQueriesAllStoredDataRegardlessOfRetentionPreferences() async throws {
        let historyStore = StubHistoryStore()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let store = PowerLensStore(
            historyStore: historyStore,
            startsAutomatically: false,
            now: { now }
        )

        _ = try await store.loadInsights(for: .all)

        let interval = HistoryRange.all.interval(now: now)
        #expect(await historyStore.aggregatedRanges() == [interval])
        #expect(await historyStore.rollupRanges() == [interval])
    }

    @Test
    @MainActor
    func manualRefreshDuringHistoryPreparationDoesNotPersist() async throws {
        let snapshot = makeTelemetrySnapshot()
        let reader = CountingTelemetryReader(snapshot: snapshot)
        let historyStore = StubHistoryStore(blocksLoad: true)
        let store = PowerLensStore(
            telemetryReader: reader,
            historyStore: historyStore,
            energySampler: EmptyEnergySampler(),
            systemCompatibilityRecorder: StubSystemCompatibilityRecorder(),
            startsAutomatically: true,
            interactiveRefreshInterval: .seconds(60),
            backgroundRefreshInterval: .seconds(60)
        )

        await historyStore.waitUntilLoadStarts()
        await store.refreshOnce(persistImmediately: true)
        let earlyAppends = await historyStore.appendedSnapshots()

        await historyStore.finishLoading()
        try await waitForAppendCount(1, in: historyStore)

        #expect(earlyAppends.isEmpty)
        #expect(store.latest == snapshot)
        #expect(await historyStore.appendedSnapshots() == [snapshot.withChargingPolicyStatus(nil)])
        withExtendedLifetime(store) {}
    }

    @Test(arguments: [true, false])
    @MainActor
    func refreshOnceUpdatesStateAndPersistsWhenRequested(pending: Bool) async {
        let snapshot = makeTelemetrySnapshot(
            batteryCurrentA: -4.2 / 12.25,
            batteryPowerW: 4.2,
            adapterInputPowerW: 12.5,
            systemLoadW: 16.7,
            chargingPolicyStatus: .manualLimit(targetPercent: 87),
            portPowerOutputs: [
                .init(portIndex: 1, watts: 3.8, voltageV: 5, currentA: 0.76, allocatedW: 5, deviceName: "Phone"),
            ],
            pendingPortOutputs: pending ? [.init(portIndex: 2, deviceName: "Hub")] : []
        )
        let historicalSnapshot = snapshot.historySnapshot
        #expect(historicalSnapshot.portPowerOutputs == nil)
        #expect(historicalSnapshot.pendingPortOutputs == nil)
        #expect(historicalSnapshot.chargingPolicyStatus == nil)
        #expect(historicalSnapshot.systemLoadW == 16.7)
        let historyStore = StubHistoryStore()
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(result: TelemetryReadResult(snapshot: snapshot, activeEngine: .livePrecision)),
            historyStore: historyStore,
            startsAutomatically: false,
            now: { snapshot.timestamp.addingTimeInterval(60) }
        )

        await store.refreshOnce(persistImmediately: true)

        #expect(store.latest == snapshot)
        #expect(store.activeTelemetryEngine == .livePrecision)
        #expect(store.lastRefreshAt == snapshot.timestamp)
        #expect(store.lastRefreshAttemptAt == snapshot.timestamp.addingTimeInterval(60))
        #expect(store.telemetryHealth == .live)
        #expect(store.historyHealth == .available)
        let split = await historyStore.lastPowerSplit
        #expect(split == (pending ? nil : RecordedPowerSplit(systemW: 16.7, usbW: 3.8)))
        #expect(await historyStore.appendedSnapshots() == [historicalSnapshot])
    }

    @Test
    @MainActor
    func refreshFailureKeepsExistingState() async {
        let historyStore = StubHistoryStore()
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(error: TelemetryReadError.unavailable),
            historyStore: historyStore,
            startsAutomatically: false
        )

        await store.refreshOnce(persistImmediately: true)

        #expect(store.latest == nil)
        #expect(store.telemetryHealth == .unavailable(failedAttempts: 1))
        #expect(await historyStore.appendedSnapshots().isEmpty)
    }

    @Test
    @MainActor
    func staleRefreshResultDoesNotOverwriteNewerSnapshot() async {
        let olderSnapshot = makeTelemetrySnapshot(
            batteryPowerW: 1,
            adapterInputPowerW: 10,
            systemLoadW: 11
        )
        let newerSnapshot = makeTelemetrySnapshot(
            batteryPowerW: 2,
            adapterInputPowerW: 20,
            systemLoadW: 22
        )
        let telemetryReader = ControlledTelemetryReader()
        let historyStore = StubHistoryStore()
        let store = PowerLensStore(
            telemetryReader: telemetryReader,
            historyStore: historyStore,
            startsAutomatically: false,
            now: { newerSnapshot.timestamp.addingTimeInterval(60) }
        )

        let firstRefresh = Task { @MainActor in
            await store.refreshOnce(persistImmediately: true)
        }
        await waitForPendingReads(1, in: telemetryReader)

        store.refreshNow()
        #expect(await telemetryReader.pendingReadCount() == 1)
        await telemetryReader.resumeFirst(with: TelemetryReadResult(
            snapshot: olderSnapshot,
            activeEngine: .compatible
        ))
        await waitForControlledReadCount(2, in: telemetryReader)
        #expect(store.latest == nil)

        await telemetryReader.resumeFirst(with: TelemetryReadResult(
            snapshot: newerSnapshot,
            activeEngine: .livePrecision
        ))
        await firstRefresh.value

        #expect(store.latest == newerSnapshot)
        #expect(store.telemetryHealth == .live)
        #expect(store.activeTelemetryEngine == .livePrecision)
        #expect(await historyStore.appendedSnapshots() == [newerSnapshot])
    }

    @Test
    @MainActor
    func menuBarBatteryBadgeShowsPlugImmediatelyWhenExternalPowerIsConnected() async {
        let connectedSnapshot = makeTelemetrySnapshot(
            batteryLevel: 80,
            batteryCurrentA: -0.4,
            batteryPowerW: 3.8,
            adapterInputPowerW: 12,
            systemLoadW: 15.8
        )
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(result: TelemetryReadResult(
                snapshot: connectedSnapshot,
                activeEngine: .livePrecision
            )),
            historyStore: StubHistoryStore(),
            startsAutomatically: false
        )

        await store.refreshOnce(persistImmediately: false)

        #expect(store.menuBarBatteryBadge == .pluggedHolding)
    }

    @Test
    @MainActor
    func refreshExplainsChargingPastAConfiguredLimitEndToEnd() async {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 99,
            isCharging: true,
            timeToFullMinutes: 0,
            batteryCurrentA: 0.74,
            batteryPowerW: -9.4,
            adapterInputPowerW: 20.5,
            systemLoadW: 10.4,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(result: .init(
                snapshot: snapshot,
                activeEngine: .livePrecision
            )),
            historyStore: StubHistoryStore(),
            startsAutomatically: false
        )

        await store.refreshOnce(persistImmediately: false)

        #expect(
            store.resolvedPowerState?.managedChargingState
                == .chargingBeyondLimit(targetPercent: 80)
        )
        #expect(store.resolvedPowerState?.externalPowerState == .charging)
        #expect(store.menuBarBatteryBadge == .chargingBolt)
        #expect(
            store.latest?.statusHeadline(
                resolvedState: store.resolvedPowerState
            ) == L10n.tr(
                "status.manualLimit.chargingBeyond",
                Formatters.percent(80)
            )
        )
        #expect(
            store.diagnostics.contains {
                $0.title == L10n.tr(
                    "status.manualLimit.chargingBeyond",
                    Formatters.percent(80)
                )
                    && $0.message == L10n.text(
                        "diag.manualLimit.chargingBeyond.message"
                    )
            }
        )
        #expect(
            store.latest.map(PowerFlowPresentationModel.init)?.state
                == .charging
        )
    }

    @Test
    @MainActor
    func managedHoldSurvivesTransientAssistButReportsSustainedShortfall() async {
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        let calm = { (seconds: TimeInterval) in
            makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(seconds),
                batteryLevel: 80,
                isCharging: false,
                batteryCurrentA: 0,
                batteryPowerW: 0,
                adapterInputPowerW: 20,
                systemLoadW: 20,
                adapterMaxPowerW: 96,
                chargingPolicyStatus: .manualLimit(targetPercent: 80)
            )
        }
        let assist = { (seconds: TimeInterval) in
            makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(seconds),
                batteryLevel: 80,
                isCharging: true,
                batteryCurrentA: -1.5,
                batteryPowerW: 18,
                adapterInputPowerW: 20,
                systemLoadW: 38,
                adapterMaxPowerW: 96,
                chargingPolicyStatus: .manualLimit(targetPercent: 80)
            )
        }
        let reader = SequenceTelemetryReader(
            snapshots: [
                calm(0),
                calm(12),
                assist(15),
                assist(24),
                assist(30),
            ]
        )
        let store = PowerLensStore(
            telemetryReader: reader,
            historyStore: StubHistoryStore(),
            startsAutomatically: false
        )

        await store.refreshOnce(persistImmediately: false)
        await store.refreshOnce(persistImmediately: false)

        #expect(
            store.resolvedPowerState?.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(store.resolvedPowerState?.externalPowerState == .holding)

        await store.refreshOnce(persistImmediately: false)

        #expect(store.resolvedPowerState?.batteryFlowEvidence == .discharging)
        #expect(
            store.resolvedPowerState?.powerDeliveryState
                == .transientBatteryAssist
        )
        #expect(
            store.resolvedPowerState?.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(store.resolvedPowerState?.externalPowerState == .holding)
        #expect(store.menuBarBatteryBadge == .pluggedHolding)
        #expect(store.menuBarSymbolName == "pause.circle.fill")
        #expect(
            store.latest?.statusSubheadline(
                resolvedState: store.resolvedPowerState
            ) == L10n.text(
                "status.subheadline.manualLimit.transientAssist"
            )
        )
        #expect(
            !store.diagnostics.contains {
                $0.kind == .powerDeliveryShortfall
            }
        )
        #expect(
            store.latest.map(PowerFlowPresentationModel.init)?.state
                == .underpowered
        )

        await store.refreshOnce(persistImmediately: false)
        await store.refreshOnce(persistImmediately: false)

        #expect(
            store.resolvedPowerState?.powerDeliveryState
                == .sustainedShortfall
        )
        #expect(
            store.resolvedPowerState?.managedChargingState
                == .limitConfigured(targetPercent: 80)
        )
        #expect(store.resolvedPowerState?.externalPowerState == .connected)
        #expect(store.menuBarSymbolName == "exclamationmark.triangle.fill")
        #expect(
            store.diagnostics.contains {
                $0.title
                    == L10n.text("diag.powerDeliveryShortfall.title")
            }
        )
    }

    @Test
    @MainActor
    func startupPurgesHistoryOnce() async {
        let historyStore = StubHistoryStore()
        let snapshot = makeTelemetrySnapshot(
            batteryPowerW: 1,
            adapterInputPowerW: 10,
            systemLoadW: 11
        )
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(result: TelemetryReadResult(snapshot: snapshot, activeEngine: .compatible)),
            historyStore: historyStore,
            startsAutomatically: true
        )

        for _ in 0..<200 {
            // Backup cleanup follows the purge in the same pass.
            if await historyStore.backupCleanupCount() >= 1 {
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }

        #expect(await historyStore.purgedCutoffDates().count == 1)
        #expect(await historyStore.backupCleanupCount() == 1)
        withExtendedLifetime(store) {}
    }

    @Test
    @MainActor
    func becomingInteractiveRefreshesImmediatelyAndRestartsTheLoop() async throws {
        let snapshot = makeTelemetrySnapshot()
        let reader = CountingTelemetryReader(snapshot: snapshot)
        let historicalSnapshot = snapshot.withChargingPolicyStatus(nil)
        let store = PowerLensStore(
            telemetryReader: reader,
            historyStore: StubHistoryStore(
                loadedSnapshots: [historicalSnapshot]
            ),
            energySampler: EmptyEnergySampler(),
            startsAutomatically: true,
            interactiveRefreshInterval: .seconds(60),
            backgroundRefreshInterval: .seconds(60)
        )

        try await waitForSuccessfulRefresh(in: store)
        #expect(await reader.readCount() == 1)

        store.setRefreshCadence(.interactive)
        try await waitForReadCount(2, in: reader)
        #expect(await reader.readCount() == 2)

        store.setRefreshCadence(.interactive)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await reader.readCount() == 2)
        withExtendedLifetime(store) {}
    }

    @Test(arguments: [Duration.zero, .seconds(1)])
    @MainActor
    func becomingInteractiveDuringStartupRefreshesBeforeHistoryIsReady(readDelay: Duration) async throws {
        let snapshot = makeTelemetrySnapshot()
        let historicalSnapshot = snapshot.withChargingPolicyStatus(nil)
        let reader = CountingTelemetryReader(snapshot: snapshot, readDelay: readDelay)
        let historyStore = StubHistoryStore(blocksLoad: true)
        let store = PowerLensStore(
            telemetryReader: reader,
            historyStore: historyStore,
            energySampler: EmptyEnergySampler(),
            systemCompatibilityRecorder: StubSystemCompatibilityRecorder(),
            startsAutomatically: true,
            interactiveRefreshInterval: .seconds(60),
            backgroundRefreshInterval: .seconds(60)
        )

        await historyStore.waitUntilLoadStarts()
        store.setRefreshCadence(.interactive)
        do {
            try await waitForReadCount(1, in: reader)
            #expect(await reader.readCount() == 1)
            #expect(await historyStore.appendedSnapshots().isEmpty)
        } catch {
            // Always release the startup task, including when the read times out.
            await historyStore.finishLoading()
            throw error
        }

        await historyStore.finishLoading()
        try await waitForReadCount(2, in: reader)
        try await waitForAppendCount(1, in: historyStore)

        #expect(await reader.readCount() == 2)
        #expect(
            await historyStore.appendedSnapshots()
                == [historicalSnapshot]
        )
        withExtendedLifetime(store) {}
    }

    @Test
    @MainActor
    func becomingInteractiveDoesNotSupersedeAStartupReadInFlight() async throws {
        let snapshot = makeTelemetrySnapshot()
        let historicalSnapshot = snapshot.withChargingPolicyStatus(nil)
        let reader = ControlledTelemetryReader()
        let historyStore = StubHistoryStore()
        let store = PowerLensStore(
            telemetryReader: reader,
            historyStore: historyStore,
            energySampler: EmptyEnergySampler(),
            systemCompatibilityRecorder: StubSystemCompatibilityRecorder(),
            startsAutomatically: true,
            interactiveRefreshInterval: .seconds(60),
            backgroundRefreshInterval: .seconds(60)
        )

        await waitForPendingReads(1, in: reader)
        store.setRefreshCadence(.interactive)
        try? await Task.sleep(for: .milliseconds(20))

        let pendingReadCount = await reader.pendingReadCount()
        let result = TelemetryReadResult(
            snapshot: snapshot,
            activeEngine: .livePrecision
        )
        if pendingReadCount > 1 {
            await reader.resumeLast(with: result)
        }
        await reader.resumeFirst(with: result)
        try await waitForAppendCount(1, in: historyStore)

        #expect(pendingReadCount == 1)
        #expect(
            await historyStore.appendedSnapshots()
                == [historicalSnapshot]
        )
        withExtendedLifetime(store) {}
    }

    @Test
    @MainActor
    func retentionPreferenceChangeRequestsANewPurge() async {
        let historyStore = StubHistoryStore()
        let snapshot = makeTelemetrySnapshot()
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(
                result: TelemetryReadResult(
                    snapshot: snapshot,
                    activeEngine: .compatible
                )
            ),
            historyStore: historyStore,
            startsAutomatically: true
        )

        for _ in 0..<200 {
            if await historyStore.purgedCutoffDates().count >= 1 {
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }

        store.historyRetentionPreferencesChanged()

        for _ in 0..<200 {
            if await historyStore.purgedCutoffDates().count >= 2 {
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }

        #expect(await historyStore.purgedCutoffDates().count == 2)
        withExtendedLifetime(store) {}
    }

    @Test
    @MainActor
    func telemetryUnavailableSetWhenReadFailsWithNoData() async {
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(error: TelemetryReadError.unavailable),
            historyStore: StubHistoryStore(),
            startsAutomatically: false
        )

        await store.refreshOnce(persistImmediately: true)

        #expect(store.telemetryUnavailable)
        #expect(store.telemetryHealth == .unavailable(failedAttempts: 1))
        #expect(store.latest == nil)
    }

    @Test
    @MainActor
    func telemetryUnavailableClearsAfterSuccessfulRead() async {
        let snapshot = makeTelemetrySnapshot()
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(result: TelemetryReadResult(snapshot: snapshot, activeEngine: .compatible)),
            historyStore: StubHistoryStore(),
            startsAutomatically: false
        )

        await store.refreshOnce(persistImmediately: true)

        #expect(store.telemetryUnavailable == false)
        #expect(store.telemetryHealth == .live)
        #expect(store.latest == snapshot)
    }

    @Test
    @MainActor
    func failedRefreshAfterSuccessMarksDataDelayedAndPreservesSnapshot() async {
        let snapshot = makeTelemetrySnapshot()
        let reader = SequenceTelemetryReader(snapshots: [snapshot])
        let store = PowerLensStore(
            telemetryReader: reader,
            historyStore: StubHistoryStore(),
            startsAutomatically: false
        )

        await store.refreshOnce(persistImmediately: false)
        await store.refreshOnce(persistImmediately: false)

        #expect(store.latest == snapshot)
        #expect(store.telemetryUnavailable == false)
        #expect(store.telemetryHealth == .delayed(failedAttempts: 1))

        await store.refreshOnce(persistImmediately: false)

        #expect(store.telemetryHealth == .delayed(failedAttempts: 2))
    }

    @Test
    @MainActor
    func successfulRefreshRecoversFromUnavailableState() async {
        let snapshot = makeTelemetrySnapshot()
        let reader = OutcomeTelemetryReader(
            outcomes: [
                .unavailable,
                .success(
                    TelemetryReadResult(
                        snapshot: snapshot,
                        activeEngine: .compatible
                    )
                ),
            ]
        )
        let store = PowerLensStore(
            telemetryReader: reader,
            historyStore: StubHistoryStore(),
            startsAutomatically: false
        )

        await store.refreshOnce(persistImmediately: false)
        #expect(store.telemetryHealth == .unavailable(failedAttempts: 1))

        await store.refreshOnce(persistImmediately: false)

        #expect(store.telemetryHealth == .live)
        #expect(store.latest == snapshot)
    }

    @Test
    @MainActor
    func staleFailedRefreshDoesNotOverrideNewerSuccess() async {
        let snapshot = makeTelemetrySnapshot()
        let reader = ControlledTelemetryReader()
        let store = PowerLensStore(
            telemetryReader: reader,
            historyStore: StubHistoryStore(),
            startsAutomatically: false
        )

        let firstRefresh = Task { @MainActor in
            await store.refreshOnce(persistImmediately: false)
        }
        await waitForPendingReads(1, in: reader)
        store.refreshNow()
        #expect(await reader.pendingReadCount() == 1)
        await reader.failFirst()
        await waitForControlledReadCount(2, in: reader)
        #expect(store.telemetryHealth == .waiting)
        await reader.resumeFirst(with: TelemetryReadResult(
            snapshot: snapshot,
            activeEngine: .livePrecision
        ))
        await firstRefresh.value

        #expect(store.telemetryHealth == .live)
        #expect(store.latest == snapshot)
    }

    @Test
    @MainActor
    func historyAppendFailureIsVisibleWithoutInterruptingLiveTelemetry() async {
        let snapshot = makeTelemetrySnapshot()
        let historyStore = StubHistoryStore(failAppend: true)
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(
                result: TelemetryReadResult(
                    snapshot: snapshot,
                    activeEngine: .compatible
                )
            ),
            historyStore: historyStore,
            startsAutomatically: false
        )

        await store.refreshOnce(persistImmediately: true)

        #expect(store.latest == snapshot)
        #expect(store.telemetryHealth == .live)
        #expect(store.historyHealth == .degraded)
        #expect(store.historyRevision == 0)
    }

    @Test
    @MainActor
    func compatibilityDiagnosticsStaySeparateFromSnapshotHistory() async {
        let snapshot = makeTelemetrySnapshot(
            chargingPolicyStatus: .unavailable
        )
        let diagnostic = SystemCompatibilityDiagnostic(
            subsystem: .powerUI,
            classification: .contractMismatch,
            reason: .methodMissing,
            component: "isOBCEngaged:"
        )
        let recorder = StubSystemCompatibilityRecorder()
        let historyStore = StubHistoryStore()
        let observedAt = snapshot.timestamp.addingTimeInterval(30)
        let store = PowerLensStore(
            telemetryReader: StubTelemetryReader(
                result: TelemetryReadResult(
                    snapshot: snapshot,
                    activeEngine: .compatible,
                    systemCompatibilityDiagnostics: [diagnostic]
                )
            ),
            historyStore: historyStore,
            systemCompatibilityRecorder: recorder,
            startsAutomatically: false,
            now: { observedAt }
        )

        await store.refreshOnce(persistImmediately: true)

        #expect(store.systemCompatibilityDiagnostics == [diagnostic])
        #expect(
            await recorder.recordedDiagnostics()
                == [.init(diagnostic: diagnostic, observedAt: observedAt)]
        )
        #expect(
            await historyStore.appendedSnapshots()
                == [snapshot.withChargingPolicyStatus(nil)]
        )
    }

    @Test
    @MainActor
    func sourceEventPublishesImmediatelyWithoutInventingFreshMeasurements() async {
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        let battery = makeTelemetrySnapshot(
            timestamp: start, powerSource: .battery, externalConnected: false,
            batteryCurrentA: -1.49, batteryPowerW: 15.2,
            adapterInputPowerW: 0, systemLoadW: 13.5
        )
        let connected = makeTelemetrySnapshot(
            timestamp: start.addingTimeInterval(2), batteryCurrentA: -1,
            batteryPowerW: 12, adapterInputPowerW: 5, systemLoadW: 17
        )
        let reader = ControlledTelemetryReader()
        let history = StubHistoryStore()
        let sampler = CountingEnergySampler()
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: history, energySampler: sampler,
            systemCompatibilityRecorder: StubSystemCompatibilityRecorder(),
            startsAutomatically: false, now: { start }
        )
        let initial = Task { await store.refreshOnce(persistImmediately: false) }
        await waitForPendingReads(1, in: reader)
        await reader.resumeFirst(with: .init(snapshot: battery, activeEngine: .livePrecision))
        await initial.value
        let oldDiagnostics = store.diagnostics
        let oldResolvedState = store.resolvedPowerState
        let oldRefreshAttempt = store.lastRefreshAttemptAt
        var presentations: [MenuBarPresentation] = []
        let subscription = store.$live.map(\.menuBar).removeDuplicates().sink { presentations.append($0) }

        store.receivePowerSourceObservation(
            .init(externalConnected: true, observedAt: start.addingTimeInterval(1)),
            reason: .powerSourceChanged
        )
        #expect(presentations.last?.batteryBadge == .pluggedHolding)
        #expect(store.menuBarBatteryBadge == .pluggedHolding)
        #expect(store.latest == battery)
        #expect(store.menuBarPresentation.snapshot == battery)
        #expect(store.lastRefreshAt == start)
        #expect(store.lastRefreshAttemptAt == oldRefreshAttempt)
        #expect(store.telemetryHealth == .delayed(failedAttempts: 0))
        #expect(store.telemetryStatusText == L10n.text("telemetry.status.sourceTransition"))
        #expect(TelemetryFreshness(
            refreshDate: store.lastRefreshAt, health: store.telemetryHealth,
            now: start.addingTimeInterval(1)
        ).state == .delayed)
        #expect(store.diagnostics == oldDiagnostics)
        #expect(store.resolvedPowerState == oldResolvedState)
        #expect(await history.appendedSnapshots() == [battery])
        #expect(await sampler.sampleCount == 0)

        await waitForControlledReadCount(2, in: reader)
        await reader.resumeFirst(with: .init(snapshot: connected, activeEngine: .livePrecision))
        await waitForSnapshot(connected, in: store)
        #expect(store.telemetryHealth == .live)
        #expect(store.menuBarBatteryBadge == .pluggedHolding)
        #expect(await history.appendedSnapshots() == [battery])
        withExtendedLifetime(subscription) {}
    }

    @Test(arguments: [PowerSourceObservationReason.powerSourceChanged, .wake])
    @MainActor
    func unplugInvalidatesAnInFlightReadAndPreservesManualPersistence(reason: PowerSourceObservationReason) async {
        let charging = makeTelemetrySnapshot(isCharging: true, batteryCurrentA: 1, batteryPowerW: -12)
        let battery = makeTelemetrySnapshot(
            timestamp: charging.timestamp.addingTimeInterval(1), powerSource: .battery,
            externalConnected: false, batteryCurrentA: -1, batteryPowerW: 12,
            adapterInputPowerW: 0, systemLoadW: 11
        )
        let reader = ControlledTelemetryReader()
        let history = StubHistoryStore()
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: history, energySampler: EmptyEnergySampler(),
            startsAutomatically: false
        )
        let initial = Task { await store.refreshOnce() }
        await waitForPendingReads(1, in: reader)
        await reader.resumeFirst(with: .init(snapshot: charging, activeEngine: .livePrecision))
        await initial.value
        #expect(store.menuBarBatteryBadge == .chargingBolt)

        let manual = Task { await store.refreshOnce() }
        await waitForControlledReadCount(2, in: reader)
        store.receivePowerSourceObservation(
            .init(externalConnected: false, observedAt: battery.timestamp), reason: reason
        )
        #expect(store.menuBarBatteryBadge == .none)
        #expect(store.latest == charging)
        #expect(store.telemetryHealth == .delayed(failedAttempts: 0))
        await reader.resumeFirst(with: .init(snapshot: charging, activeEngine: .livePrecision))
        await waitForControlledReadCount(3, in: reader)
        #expect(store.menuBarBatteryBadge == .none)
        #expect(await history.appendedSnapshots() == [charging])
        await reader.resumeFirst(with: .init(snapshot: battery, activeEngine: .livePrecision))
        await manual.value
        #expect(store.latest == battery)
        #expect(store.telemetryHealth == .live)
        #expect(await history.appendedSnapshots() == [charging, battery])
    }

    @Test
    @MainActor
    func sourceEventBurstHasOnlyOneReadAndOnePendingRead() async {
        let reader = ControlledTelemetryReader()
        let battery = makeTelemetrySnapshot(powerSource: .battery, externalConnected: false)
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: StubHistoryStore(),
            energySampler: EmptyEnergySampler(), startsAutomatically: false
        )
        let first = Task { await store.refreshOnce(persistImmediately: false) }
        await waitForPendingReads(1, in: reader)
        for i in 0..<20 {
            store.receivePowerSourceObservation(
                .init(externalConnected: i.isMultiple(of: 2), observedAt: battery.timestamp),
                reason: .powerSourceChanged
            )
        }
        #expect(store.menuBarBatteryBadge == .none)
        #expect(store.telemetryHealth == .waiting)
        #expect(await reader.readCount() == 1)
        await reader.resumeFirst(with: .init(snapshot: makeTelemetrySnapshot(), activeEngine: .livePrecision))
        await waitForControlledReadCount(2, in: reader)
        #expect(store.latest == nil)
        await reader.resumeFirst(with: .init(snapshot: battery, activeEngine: .livePrecision))
        await first.value
        #expect(store.latest == battery)
        #expect(await reader.readCount() == 2)
    }

    @Test
    @MainActor
    func laggingRegistryDoesNotUndoEventAndGetsOneBoundedRetry() async {
        let battery = makeTelemetrySnapshot(powerSource: .battery, externalConnected: false)
        let connected = makeTelemetrySnapshot(timestamp: battery.timestamp.addingTimeInterval(1))
        let reader = ControlledTelemetryReader()
        let history = StubHistoryStore()
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: history, energySampler: EmptyEnergySampler(),
            startsAutomatically: false,
            powerSourceReader: { .init(externalConnected: true, observedAt: connected.timestamp) }
        )
        store.receivePowerSourceObservation(
            .init(externalConnected: true, observedAt: connected.timestamp), reason: .initial
        )
        #expect(store.menuBarBatteryBadge == .pluggedHolding)
        #expect(store.menuBarPresentation.snapshot == nil)
        #expect(store.telemetryHealth == .waiting)
        await waitForControlledReadCount(1, in: reader)
        await reader.resumeFirst(with: .init(snapshot: battery, activeEngine: .livePrecision))
        await waitForControlledReadCount(2, in: reader)
        #expect(store.latest == nil)
        #expect(store.lastRefreshAt == nil)
        #expect(store.telemetryHealth == .unavailable(failedAttempts: 1))
        #expect(store.menuBarBatteryBadge == .pluggedHolding)
        #expect(await history.appendedSnapshots().isEmpty)
        await reader.resumeFirst(with: .init(snapshot: connected, activeEngine: .livePrecision))
        await waitForSnapshot(connected, in: store)
        #expect(await reader.readCount() == 2)
    }

    @Test
    @MainActor
    func repeatedSourceMismatchesMarkRecentTelemetryDelayedUntilRecovery() async {
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        let battery = makeTelemetrySnapshot(
            timestamp: start, powerSource: .battery, externalConnected: false
        )
        let connected = makeTelemetrySnapshot(timestamp: start.addingTimeInterval(2))
        let reader = ControlledTelemetryReader()
        let history = StubHistoryStore()
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: history, energySampler: EmptyEnergySampler(),
            startsAutomatically: false, now: { start.addingTimeInterval(2) },
            powerSourceReader: { .init(externalConnected: true, observedAt: connected.timestamp) }
        )
        let initial = Task { await store.refreshOnce(persistImmediately: false) }
        await waitForPendingReads(1, in: reader)
        await reader.resumeFirst(with: .init(snapshot: battery, activeEngine: .livePrecision))
        await initial.value
        #expect(store.telemetryHealth == .live)

        store.receivePowerSourceObservation(
            .init(externalConnected: true, observedAt: connected.timestamp), reason: .powerSourceChanged
        )
        await waitForControlledReadCount(2, in: reader)
        await reader.resumeFirst(with: .init(snapshot: battery, activeEngine: .livePrecision))
        await waitForControlledReadCount(3, in: reader)
        #expect(store.telemetryHealth == .delayed(failedAttempts: 1))
        await reader.resumeFirst(with: .init(snapshot: battery, activeEngine: .livePrecision))
        await waitForTelemetryHealth(.delayed(failedAttempts: 2), in: store)

        #expect(store.telemetryHealth == .delayed(failedAttempts: 2))
        #expect(store.latest == battery)
        #expect(store.lastRefreshAt == start)
        #expect(store.lastRefreshAttemptAt == start.addingTimeInterval(2))
        #expect(TelemetryFreshness(
            refreshDate: store.lastRefreshAt, health: store.telemetryHealth,
            now: start.addingTimeInterval(2)
        ).state == .delayed)
        #expect(await history.appendedSnapshots() == [battery])

        let recovery = Task { await store.refreshOnce(persistImmediately: false) }
        await waitForControlledReadCount(4, in: reader)
        await reader.resumeFirst(with: .init(snapshot: connected, activeEngine: .livePrecision))
        await recovery.value
        #expect(store.telemetryHealth == .live)
        #expect(store.latest == connected)
        #expect(store.lastRefreshAt == connected.timestamp)
    }

    @Test
    @MainActor
    func sourceTransitionPreservesExistingFailureCountUntilMatchingTelemetryArrives() async {
        let connected = makeTelemetrySnapshot()
        let battery = makeTelemetrySnapshot(
            timestamp: connected.timestamp.addingTimeInterval(1),
            powerSource: .battery, externalConnected: false
        )
        let reader = OutcomeTelemetryReader(outcomes: [
            .success(.init(snapshot: connected, activeEngine: .livePrecision)),
            .unavailable,
            .success(.init(snapshot: battery, activeEngine: .livePrecision)),
        ])
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: StubHistoryStore(), energySampler: EmptyEnergySampler(),
            startsAutomatically: false
        )
        await store.refreshOnce(persistImmediately: false)
        await store.refreshOnce(persistImmediately: false)
        let lastAttempt = store.lastRefreshAttemptAt
        #expect(store.telemetryHealth == .delayed(failedAttempts: 1))

        store.receivePowerSourceObservation(
            .init(externalConnected: false, observedAt: battery.timestamp), reason: .powerSourceChanged
        )
        #expect(store.telemetryHealth == .delayed(failedAttempts: 1))
        #expect(store.lastRefreshAttemptAt == lastAttempt)
        #expect(store.latest == connected)

        await waitForSnapshot(battery, in: store)
        #expect(store.telemetryHealth == .live)
        #expect(store.telemetryHealth.failedAttempts == 0)
    }

    @Test
    @MainActor
    func pollingReconcilesAMissedNotificationUsingFreshPowerSourceState() async {
        let connected = makeTelemetrySnapshot()
        let battery = makeTelemetrySnapshot(
            timestamp: connected.timestamp.addingTimeInterval(1), powerSource: .battery,
            externalConnected: false, batteryCurrentA: -1, batteryPowerW: 12,
            adapterInputPowerW: 0, systemLoadW: 12
        )
        let reader = SequenceTelemetryReader(snapshots: [connected, battery])
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: StubHistoryStore(), energySampler: EmptyEnergySampler(),
            startsAutomatically: false,
            powerSourceReader: { .init(externalConnected: false, observedAt: battery.timestamp) }
        )
        store.receivePowerSourceObservation(
            .init(externalConnected: true, observedAt: connected.timestamp), reason: .initial
        )
        await waitForSnapshot(connected, in: store)
        await store.refreshOnce(persistImmediately: false)
        #expect(store.latest == battery)
        #expect(store.menuBarBatteryBadge == .none)
        #expect(store.resolvedPowerState?.externalPowerState == .onBattery)
    }

    @Test
    @MainActor
    func wakeRefreshesEvenWhenThePowerSourceIsUnchanged() async throws {
        let snapshot = makeTelemetrySnapshot()
        let reader = CountingTelemetryReader(snapshot: snapshot)
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: StubHistoryStore(), energySampler: EmptyEnergySampler(),
            startsAutomatically: false
        )
        await store.refreshOnce(persistImmediately: false)
        store.receivePowerSourceObservation(
            .init(externalConnected: true, observedAt: snapshot.timestamp), reason: .wake
        )
        try await waitForReadCount(2, in: reader)
        #expect(await reader.readCount() == 2)
    }

    @Test(arguments: [false, true])
    @MainActor
    func unchangedWakePreservesResolvedMenuStateWhenRefreshesFail(shortfall: Bool) async {
        let snapshot = makeTelemetrySnapshot(
            isCharging: !shortfall,
            batteryCurrentA: shortfall ? -1.5 : 1,
            batteryPowerW: shortfall ? 18 : -12,
            adapterInputPowerW: shortfall ? 20 : 22,
            systemLoadW: shortfall ? 38 : 10
        )
        let reader = OutcomeTelemetryReader(outcomes: [
            .success(.init(snapshot: snapshot, activeEngine: .livePrecision)),
            .unavailable, .unavailable,
        ])
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: StubHistoryStore(), energySampler: EmptyEnergySampler(),
            startsAutomatically: false,
            powerStateConfiguration: .init(transientAssistGrace: 0, shortfallEvidenceConfirmation: 0)
        )
        await store.refreshOnce(persistImmediately: false)
        let presentation = store.menuBarPresentation
        let resolvedState = store.resolvedPowerState
        #expect(presentation.symbolName == (shortfall ? "exclamationmark.triangle.fill" : "bolt.fill"))

        store.receivePowerSourceObservation(
            .init(externalConnected: true, observedAt: snapshot.timestamp), reason: .wake
        )
        #expect(store.menuBarPresentation == presentation)
        #expect(store.telemetryHealth == .live)
        store.refreshMenuBarLocalization()
        #expect(store.menuBarPresentation == presentation)

        await waitForTelemetryHealth(.delayed(failedAttempts: 2), in: store)
        #expect(store.telemetryHealth == .delayed(failedAttempts: 2))
        #expect(store.menuBarPresentation == presentation)
        #expect(store.latest == snapshot)
        #expect(store.resolvedPowerState == resolvedState)
    }

    @Test
    @MainActor
    func processSamplingIsPausedInBackgroundAndResetAcrossVisibilityChanges() async {
        let snapshot = makeTelemetrySnapshot()
        let sampler = CountingEnergySampler()
        let store = PowerLensStore(
            telemetryReader: CountingTelemetryReader(snapshot: snapshot), historyStore: StubHistoryStore(),
            energySampler: sampler, startsAutomatically: false
        )
        await store.refreshOnce(persistImmediately: false)
        #expect(await sampler.sampleCount == 0)
        store.setRefreshCadence(.interactive)
        await store.refreshOnce(persistImmediately: false)
        await waitForEnergyApps(in: store)
        #expect(await sampler.sampleCount == 1)
        #expect(!store.topEnergyApps.isEmpty)
        store.setRefreshCadence(.background)
        #expect(store.topEnergyApps.isEmpty)
        await store.refreshOnce(persistImmediately: false)
        #expect(await sampler.sampleCount == 1)
        store.setRefreshCadence(.interactive)
        await store.refreshOnce(persistImmediately: false)
        await waitForEnergyApps(in: store)
        #expect(await sampler.sampleCount == 2)
        #expect(await sampler.resetCount == 3)
    }

    @Test
    @MainActor
    func slowEnergySamplingDoesNotDelayTelemetryOrSourceIconAndCannotPublishAfterHiding() async {
        let snapshot = makeTelemetrySnapshot()
        let battery = makeTelemetrySnapshot(
            timestamp: snapshot.timestamp.addingTimeInterval(1),
            powerSource: .battery, externalConnected: false
        )
        let gate = HistoryAppendGate()
        var arrivals = gate.arrivals.makeAsyncIterator()
        let sampler = CountingEnergySampler(gate: gate)
        let store = PowerLensStore(
            telemetryReader: SequenceTelemetryReader(snapshots: [snapshot, battery]), historyStore: StubHistoryStore(),
            energySampler: sampler, startsAutomatically: false
        )
        store.setRefreshCadence(.interactive)
        let refresh = Task { await store.refreshOnce(persistImmediately: false) }
        _ = await arrivals.next()
        #expect(store.latest == snapshot)
        #expect(store.menuBarPresentation.snapshot == snapshot)
        store.setRefreshCadence(.background)
        store.receivePowerSourceObservation(
            .init(externalConnected: false, observedAt: battery.timestamp), reason: .powerSourceChanged
        )
        #expect(store.menuBarBatteryBadge == .none)
        await waitForSnapshot(battery, in: store)
        #expect(store.latest == battery)
        #expect(await sampler.sampleCount == 1)
        await gate.finish()
        await refresh.value
        #expect(store.topEnergyApps.isEmpty)
        #expect(store.latest == battery)
    }

    @Test
    @MainActor
    func blockedEnergyScanDoesNotBlockManualReadsOrStartOverlappingScans() async throws {
        let snapshot = makeTelemetrySnapshot()
        let gate = HistoryAppendGate()
        var arrivals = gate.arrivals.makeAsyncIterator()
        let sampler = CountingEnergySampler(gate: gate)
        let reader = CountingTelemetryReader(snapshot: snapshot)
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: StubHistoryStore(),
            energySampler: sampler, startsAutomatically: false
        )
        store.setRefreshCadence(.interactive)
        let initial = Task { await store.refreshOnce(persistImmediately: false) }
        _ = await arrivals.next()

        for expectedReads in 2...4 {
            store.refreshNow()
            try await waitForReadCount(expectedReads, in: reader)
            #expect(await reader.readCount() == expectedReads)
        }
        #expect(await sampler.sampleCount == 1)
        #expect(store.topEnergyApps.isEmpty)

        await gate.finish()
        await initial.value
        await waitForEnergyApps(in: store)
        #expect(!store.topEnergyApps.isEmpty)
    }

    @Test
    @MainActor
    func wakeDiscardsAnOldEnergyScanBeforePublishingTheNextScan() async throws {
        let snapshot = makeTelemetrySnapshot()
        let gate = HistoryAppendGate()
        var arrivals = gate.arrivals.makeAsyncIterator()
        let sampler = CountingEnergySampler(gate: gate)
        let reader = CountingTelemetryReader(snapshot: snapshot)
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: StubHistoryStore(),
            energySampler: sampler, startsAutomatically: false
        )
        var publishedWatts: [Double] = []
        let subscription = store.$topEnergyApps.sink { apps in
            publishedWatts += apps.map(\.watts)
        }
        store.setRefreshCadence(.interactive)
        let initial = Task { await store.refreshOnce(persistImmediately: false) }
        _ = await arrivals.next()
        store.receivePowerSourceObservation(
            .init(externalConnected: true, observedAt: snapshot.timestamp), reason: .wake
        )
        try await waitForReadCount(2, in: reader)
        #expect(await reader.readCount() == 2)
        #expect(await sampler.sampleCount == 1)

        await gate.finish()
        await initial.value
        // Wait for the canceled scan to release its slot, then request a new
        // sample through the normal telemetry path without overlapping scans.
        for _ in 0..<200 {
            await store.refreshOnce(persistImmediately: false)
            if await sampler.sampleCount >= 2 { break }
            await Task.yield()
        }
        await waitForEnergyApps(in: store)
        #expect(await sampler.sampleCount == 2)
        #expect(publishedWatts == [2])
        withExtendedLifetime(subscription) {}
    }

    @Test
    @MainActor
    func startupReadsOnlyTheLatestTimestampAndRetainsMinutePersistenceCadence() async {
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        let first = makeTelemetrySnapshot(timestamp: start)
        let second = makeTelemetrySnapshot(timestamp: start.addingTimeInterval(30))
        let third = makeTelemetrySnapshot(timestamp: start.addingTimeInterval(60))
        let reader = SequenceTelemetryReader(snapshots: [first, second, third])
        let history = StubHistoryStore(loadedSnapshots: [first])
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: history, energySampler: EmptyEnergySampler(),
            startsAutomatically: true, interactiveRefreshInterval: .seconds(60),
            backgroundRefreshInterval: .seconds(60), now: { start }
        )
        await waitForSnapshot(first, in: store)
        await store.refreshOnce(persistImmediately: false)
        await store.refreshOnce(persistImmediately: false)
        #expect(await history.recentLoadCount == 0)
        #expect(await history.appendedSnapshots() == [third])
    }


    @Test
    @MainActor
    func anEventDuringAppendDoesNotInheritAlreadyCommittedManualPersistence() async {
        let snapshot = makeTelemetrySnapshot()
        let gate = HistoryAppendGate()
        var appends = gate.arrivals.makeAsyncIterator()
        let history = StubHistoryStore(appendGate: gate)
        let reader = CountingTelemetryReader(snapshot: snapshot)
        let store = PowerLensStore(
            telemetryReader: reader, historyStore: history, energySampler: EmptyEnergySampler(),
            startsAutomatically: false
        )
        let manual = Task { await store.refreshOnce() }
        _ = await appends.next()
        store.receivePowerSourceObservation(
            .init(externalConnected: true, observedAt: snapshot.timestamp), reason: .wake
        )
        await gate.finish()
        await manual.value
        #expect(await reader.readCount() == 2)
        #expect(await history.appendedSnapshots() == [snapshot])
    }

}

private enum TelemetryOutcome: Sendable {
    case success(TelemetryReadResult)
    case unavailable
}

private actor OutcomeTelemetryReader: TelemetryReading {
    private let outcomes: [TelemetryOutcome]
    private var nextIndex = 0

    init(outcomes: [TelemetryOutcome]) {
        self.outcomes = outcomes
    }

    func readSnapshot(
        preference: TelemetryEnginePreference
    ) async throws -> TelemetryReadResult {
        guard nextIndex < outcomes.count else {
            throw TelemetryReadError.unavailable
        }

        defer { nextIndex += 1 }
        switch outcomes[nextIndex] {
        case let .success(result):
            return result
        case .unavailable:
            throw TelemetryReadError.unavailable
        }
    }
}

private actor SequenceTelemetryReader: TelemetryReading {
    private let snapshots: [TelemetrySnapshot]
    private var nextIndex = 0

    init(snapshots: [TelemetrySnapshot]) {
        self.snapshots = snapshots
    }

    func readSnapshot(
        preference: TelemetryEnginePreference
    ) async throws -> TelemetryReadResult {
        guard nextIndex < snapshots.count else {
            throw TelemetryReadError.unavailable
        }

        defer { nextIndex += 1 }
        return TelemetryReadResult(
            snapshot: snapshots[nextIndex],
            activeEngine: .livePrecision
        )
    }
}

private func waitForPendingReads(_ expectedCount: Int, in reader: ControlledTelemetryReader) async {
    for _ in 0..<1_000 {
        if await reader.pendingReadCount() >= expectedCount {
            return
        }

        try? await Task.sleep(for: .milliseconds(1))
    }
}

@MainActor
private func waitForSuccessfulRefresh(in store: PowerLensStore) async throws {
    let (values, continuation) = AsyncStream.makeStream(of: TelemetryHealth.self, bufferingPolicy: .bufferingNewest(1))
    let subscription = store.$live.sink { continuation.yield($0.health) }
    defer {
        subscription.cancel()
        continuation.finish()
    }
    try await waitForTestEvent(values, matching: { $0 == .live }, description: "live telemetry")
}

private func waitForReadCount(
    _ expectedCount: Int,
    in reader: CountingTelemetryReader
) async throws {
    try await reader.waitForReadCount(expectedCount)
}

private func waitForAppendCount(
    _ expectedCount: Int,
    in historyStore: StubHistoryStore
) async throws {
    try await historyStore.waitForAppendCount(expectedCount)
}

private enum StoreTestWaitError: Error, Equatable {
    case timedOut(String)
    case streamEnded(String)
}

/// Each subscriber receives the current value and future updates. Its owner
/// keeps this value actor-isolated, so observing cannot miss an intervening event.
private struct ObservedTestValue<Value: Sendable> {
    private(set) var value: Value
    private var observers: [UUID: AsyncStream<Value>.Continuation] = [:]

    init(_ value: Value) { self.value = value }

    mutating func update(_ value: Value) {
        self.value = value
        for observer in observers.values { observer.yield(value) }
    }

    mutating func observe() -> (id: UUID, values: AsyncStream<Value>) {
        let id = UUID()
        let (values, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.yield(value)
        return (id, values)
    }

    mutating func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)?.finish()
    }
}

/// Await the event rather than assuming a number of executor turns is enough.
/// AsyncStream iteration is cancellable, so a timeout also drains the losing
/// task; a successful event cancels the timeout instead of leaving a timer alive.
private func waitForTestEvent<Value: Sendable>(
    _ values: AsyncStream<Value>,
    matching predicate: @escaping @Sendable (Value) -> Bool,
    description: String,
    timeout: Duration = .seconds(5)
) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            for await value in values {
                try Task.checkCancellation()
                if predicate(value) { return }
            }
            try Task.checkCancellation()
            throw StoreTestWaitError.streamEnded(description)
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw StoreTestWaitError.timedOut(description)
        }
        defer { group.cancelAll() }
        _ = try await group.next()
    }
}

private actor StubTelemetryReader: TelemetryReading {
    let result: TelemetryReadResult?
    let error: Error?

    init(result: TelemetryReadResult) {
        self.result = result
        self.error = nil
    }

    init(error: Error) {
        self.result = nil
        self.error = error
    }

    func readSnapshot(preference: TelemetryEnginePreference) async throws -> TelemetryReadResult {
        if let error {
            throw error
        }

        guard let result else {
            throw TelemetryReadError.unavailable
        }

        return result
    }
}

private actor CountingTelemetryReader: TelemetryReading {
    private let snapshot: TelemetrySnapshot
    private let readDelay: Duration
    private var reads = ObservedTestValue(0)

    init(snapshot: TelemetrySnapshot, readDelay: Duration = .zero) {
        self.snapshot = snapshot
        self.readDelay = readDelay
    }

    func readSnapshot(
        preference: TelemetryEnginePreference
    ) async throws -> TelemetryReadResult {
        if readDelay > .zero { try await Task.sleep(for: readDelay) }
        reads.update(reads.value + 1)
        return TelemetryReadResult(
            snapshot: snapshot,
            activeEngine: .livePrecision
        )
    }

    func readCount() -> Int {
        reads.value
    }

    func waitForReadCount(_ expectedCount: Int, timeout: Duration = .seconds(5)) async throws {
        let observation = reads.observe()
        defer { reads.removeObserver(observation.id) }
        try await waitForTestEvent(observation.values, matching: { $0 >= expectedCount },
                                   description: "telemetry read count >= \(expectedCount)", timeout: timeout)
    }
}

private actor EmptyEnergySampler: ProcessEnergySampling {
    func sample(now: Date) async -> [AppEnergyUsage] {
        []
    }
}

/// Returns the queued modes in order, then repeats the last one.
private actor StubEnergyModeReader: EnergyModeReading {
    private var modes: [EnergyMode]
    private(set) var readCount = 0

    init(_ modes: [EnergyMode]) {
        self.modes = modes
    }

    func read(lowPowerFallback: Bool) async -> EnergyMode {
        readCount += 1
        return modes.count > 1 ? modes.removeFirst() : modes.first ?? .standard
    }
}

private actor ControlledEnergyModeReader: EnergyModeReading {
    let starts: AsyncStream<Void>
    private let arrivals: AsyncStream<Void>.Continuation
    private var pending: CheckedContinuation<EnergyMode, Never>?
    private var activeReads = 0
    private(set) var readCount = 0
    private(set) var maximumConcurrentReads = 0

    init() { (starts, arrivals) = AsyncStream.makeStream(of: Void.self) }

    func read(lowPowerFallback: Bool) async -> EnergyMode {
        readCount += 1
        activeReads += 1
        maximumConcurrentReads = max(maximumConcurrentReads, activeReads)
        defer { activeReads -= 1 }
        return await withCheckedContinuation {
            pending = $0
            arrivals.yield(())
        }
    }

    func finish(_ mode: EnergyMode) {
        pending?.resume(returning: mode)
        pending = nil
    }
}

private actor ControlledTelemetryReader: TelemetryReading {
    private var continuations: [CheckedContinuation<TelemetryReadResult, any Error>] = []
    private var startedReads = 0

    func readSnapshot(preference: TelemetryEnginePreference) async throws -> TelemetryReadResult {
        startedReads += 1
        return try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func readCount() -> Int { startedReads }

    func pendingReadCount() -> Int {
        continuations.count
    }

    func resumeFirst(with result: TelemetryReadResult) {
        continuations.removeFirst().resume(returning: result)
    }

    func resumeLast(with result: TelemetryReadResult) {
        continuations.removeLast().resume(returning: result)
    }

    func failFirst() {
        continuations.removeFirst().resume(
            throwing: TelemetryReadError.unavailable
        )
    }
}

private actor StubHistoryStore: HistoryStoring {
    private var appended: [TelemetrySnapshot] = []
    private var appendCount = ObservedTestValue(0)
    private var purgedCutoffs: [Date] = []
    private var backupCleanups = 0
    private var requestedAggregatedRanges: [DateInterval] = []
    private var requestedRollupRanges: [DateInterval] = []
    private let failAppend: Bool
    private let failRead: Bool
    private let loadedSnapshots: [TelemetrySnapshot]
    private let blocksLoad: Bool
    private let appendGate: HistoryAppendGate?
    private var loadStarted = false
    private var loadStartWaiters: [CheckedContinuation<Void, Never>] = []
    private var loadContinuation: CheckedContinuation<Void, Never>?

    init(
        failAppend: Bool = false,
        failRead: Bool = false,
        loadedSnapshots: [TelemetrySnapshot] = [],
        blocksLoad: Bool = false,
        appendGate: HistoryAppendGate? = nil
    ) {
        self.failAppend = failAppend
        self.failRead = failRead
        self.loadedSnapshots = loadedSnapshots
        self.blocksLoad = blocksLoad
        self.appendGate = appendGate
    }

    func latestSampleTimestamp() async throws -> Date? {
        if blocksLoad {
            loadStarted = true
            loadStartWaiters.forEach { $0.resume() }
            loadStartWaiters.removeAll()
            await withCheckedContinuation { continuation in
                loadContinuation = continuation
            }
        }
        return loadedSnapshots.map(\.timestamp).max()
    }

    func loadRecent(since cutoffDate: Date) async throws -> [TelemetrySnapshot] {
        recentLoadCount += 1
        if failRead { throw StubHistoryError.writeFailed }
        return loadedSnapshots
    }

    private(set) var recentLoadCount = 0

    private(set) var lastPowerSplit: RecordedPowerSplit?

    func append(record: StoredTelemetrySample) async throws {
        if let appendGate {
            await appendGate.suspend()
        }
        if failAppend {
            throw StubHistoryError.writeFailed
        }
        appended.append(record.snapshot)
        lastPowerSplit = record.powerSplit
        appendCount.update(appended.count)
    }

    func purge(
        olderThan cutoffDate: Date,
        rollupBucketSeconds: Int?
    ) async throws {
        purgedCutoffs.append(cutoffDate)
    }

    func removeExpiredBackups(now: Date, discardingAll: Bool) async throws {
        backupCleanups += 1
    }

    func summary(for range: DateInterval) async throws -> HistorySummary {
        .empty(range: range)
    }

    func aggregatedSeries(
        for range: DateInterval,
        bucketSeconds: Int
    ) async throws -> [AggregatedTelemetryPoint] {
        if failRead { throw StubHistoryError.writeFailed }
        requestedAggregatedRanges.append(range)
        return []
    }

    func rollupSeries(
        for range: DateInterval
    ) async throws -> [AggregatedTelemetryPoint] {
        requestedRollupRanges.append(range)
        return []
    }

    func batteryHealthTrend(
        since cutoffDate: Date
    ) async throws -> [BatteryHealthPoint] {
        []
    }

    func appendedSnapshots() -> [TelemetrySnapshot] {
        appended
    }

    func waitForAppendCount(_ expectedCount: Int) async throws {
        let observation = appendCount.observe()
        defer { appendCount.removeObserver(observation.id) }
        try await waitForTestEvent(observation.values, matching: { $0 >= expectedCount },
                                   description: "history append count >= \(expectedCount)")
    }

    func purgedCutoffDates() -> [Date] {
        purgedCutoffs
    }

    func backupCleanupCount() -> Int {
        backupCleanups
    }

    func aggregatedRanges() -> [DateInterval] {
        requestedAggregatedRanges
    }

    func rollupRanges() -> [DateInterval] {
        requestedRollupRanges
    }

    func waitUntilLoadStarts() async {
        guard !loadStarted else {
            return
        }

        await withCheckedContinuation { continuation in
            loadStartWaiters.append(continuation)
        }
    }

    func finishLoading() {
        loadContinuation?.resume()
        loadContinuation = nil
    }
}

private actor HistoryAppendGate {
    let arrivals: AsyncStream<Void>
    private let arrived: AsyncStream<Void>.Continuation
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    init() {
        (arrivals, arrived) = AsyncStream.makeStream(of: Void.self)
    }

    func suspend() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            arrived.yield(())
        }
    }

    func finish() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private enum StubHistoryError: Error {
    case writeFailed
}

private actor StubSystemCompatibilityRecorder: SystemCompatibilityRecording {
    struct Entry: Equatable, Sendable {
        let diagnostic: SystemCompatibilityDiagnostic
        let observedAt: Date
    }

    private var entries: [Entry] = []

    func record(
        _ diagnostic: SystemCompatibilityDiagnostic,
        observedAt: Date
    ) async {
        entries.append(Entry(diagnostic: diagnostic, observedAt: observedAt))
    }

    func recordedDiagnostics() -> [Entry] {
        entries
    }
}

private func waitForControlledReadCount(_ count: Int, in reader: ControlledTelemetryReader) async {
    for _ in 0..<1_000 {
        if await reader.readCount() >= count { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

@MainActor
private func waitForSnapshot(_ snapshot: TelemetrySnapshot, in store: PowerLensStore) async {
    for _ in 0..<1_000 {
        if store.latest == snapshot { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

@MainActor
private func waitForTelemetryHealth(_ health: TelemetryHealth, in store: PowerLensStore) async {
    for _ in 0..<1_000 {
        if store.telemetryHealth == health { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

@MainActor
private func waitForEnergyApps(in store: PowerLensStore) async {
    for _ in 0..<1_000 {
        if !store.topEnergyApps.isEmpty { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

private actor CountingEnergySampler: ProcessEnergySampling {
    private(set) var sampleCount = 0
    private(set) var resetCount = 0
    private let gate: HistoryAppendGate?

    init(gate: HistoryAppendGate? = nil) { self.gate = gate }

    func reset() async { resetCount += 1 }

    func sample(now: Date) async -> [AppEnergyUsage] {
        sampleCount += 1
        let sampleNumber = sampleCount
        if let gate { await gate.suspend() }
        return [.init(appPath: "/Test.app", name: "Test", watts: Double(sampleNumber))]
    }
}
