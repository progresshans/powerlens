import Foundation
import SQLite3
import Testing
@testable import PowerLens

struct HistoricalMeasurementTests {
    @Test
    func newObservationRecordsAReturnMissingFromLegacyHistory() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        for (offset, capacity) in [(0, 5100), (60, 5050)] {
            try await store.append(makeTelemetrySnapshot(timestamp: start.addingTimeInterval(Double(offset)),
                                                         fullChargeCapacityMah: capacity))
        }
        // v5 reused the first row when the capacity returned to 5100.
        try sql(url, """
            UPDATE battery_states SET state_key = battery_id || '|' || full_charge_capacity_mah || '|5791|75|Normal|_';
            UPDATE battery_states SET last_seen_ts = first_seen_ts + 120 WHERE full_charge_capacity_mah = 5100;
            """)
        for (offset, capacity) in [(180, 5100), (240, 5050)] {
            try await store.append(makeTelemetrySnapshot(timestamp: start.addingTimeInterval(Double(offset)),
                                                         fullChargeCapacityMah: capacity))
        }
        let trend = try await store.batteryHealthTrend(since: start)
        #expect(trend.map(\.fullChargeCapacityMah) == [5100, 5050, 5100, 5050])
        #expect(trend.map { $0.date.timeIntervalSince(start) } == [0, 60, 180, 240])
        #expect(try version(url) == 5)
    }

    @Test(arguments: [0.3504, -0.3504, -9.093])
    func realDatabasePreservesFlowProvenanceAndThresholdPrecision(power: Double) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let snapshot = makeTelemetrySnapshot(timestamp: Date(timeIntervalSince1970: 2_000_000_000.123),
            batteryCurrentA: -1.196, batteryPowerW: power, batteryPowerSource: .directTelemetry,
            adapterInputPowerW: 31.686, systemLoadW: 19.647, powerMeasurementSetSource: .smc)
        try await store.append(snapshot)
        let rows = try await store.loadRecent(since: snapshot.timestamp.addingTimeInterval(-1))
        let restored = try #require(rows.first)
        #expect(restored.timestamp == snapshot.timestamp)
        #expect(restored.powerMeasurementSetSource == .smc)
        #expect(restored.batteryPowerW == power)
        #expect(PowerFlowReadings(snapshot: restored) == PowerFlowReadings(snapshot: snapshot))
        #expect(RecentPowerSample(snapshot: restored).inputW == RecentPowerSample(snapshot: snapshot).inputW)
    }

    @Test
    func savedSamplesKeepTheTotalWithoutLiveUSBDetails() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let sample = makeTelemetrySnapshot(
            batteryCurrentA: -5.3 / 12.25, batteryPowerW: 5.3, adapterInputPowerW: 19,
            systemLoadW: 24.3, powerMeasurementSetSource: .smc,
            portPowerOutputs: [
                .init(portIndex: 2, watts: 7.8, voltageV: nil, currentA: nil, allocatedW: nil, deviceName: "Phone"),
            ],
            pendingPortOutputs: [.init(portIndex: 3, deviceName: "Hub")]
        )
        try await store.append(sample)
        let saved = try await store.loadRecent(since: sample.timestamp)
        let row = try #require(saved.first)
        #expect(row.portPowerOutputs == nil && row.pendingPortOutputs == nil)
        #expect(row.systemLoadW == 24.3)
        #expect(sample.primaryDisplayedPower?.watts == 16.5)
        #expect(RecentPowerSample(snapshot: sample).systemW == 24.3)
        #expect(RecentPowerSample(snapshot: row).systemW == 24.3)
    }

    @Test(arguments: [3600, 86400])
    func splitsAverageOnlySamplesWithAKnownTotalAndEndWithFullDetail(bucketSeconds: Int) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        let range = DateInterval(start: start, duration: Double(bucketSeconds))
        // Known, unknown, known, and a reading that exceeds the system load.
        let samples: [(Double, Double?)] = [(24.3, 7.8), (80, nil), (10.1, 2.3), (6.1, 11.4)]
        for (index, pair) in samples.enumerated() {
            try await store.append(makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(Double(index * 60 + 15)),
                adapterInputPowerW: pair.0, systemLoadW: pair.0, portPowerOutputs: pair.1.map { [port($0)] }
            ))
        }
        let point = try #require(try await store.aggregatedSeries(for: range, bucketSeconds: bucketSeconds).first)
        let expected = RecordedPowerSplit(systemW: 17.2, usbW: 5.05, sampleCount: 2)
        #expect(expected?.macW == 12.15)
        #expect(point.powerSplit == expected)
        #expect(point.avgSystemLoadW == 30.125)
        #expect(point.sampleCount == 4)
        let recent = try await store.loadRecentRecords(since: start).map(RecentPowerSample.init(record:))
        #expect(recent.map { $0.powerSplit?.macW } == [16.5, nil, 7.8, nil])
        #expect(recent.map { $0.powerSplit?.usbW } == [7.8, nil, 2.3, nil])
        let insights = try await store.loadInsights(for: .last24Hours, now: start.addingTimeInterval(300))
        #expect(insights.series.first?.powerSplit == expected)
        #expect(insights.series.first?.bucketStart == start.addingTimeInterval(15))

        // Long-term summaries keep the system load and drop the USB total.
        try await store.purge(olderThan: range.end, rollupBucketSeconds: bucketSeconds)
        let retained = try await store.rollupSeries(for: range)
        #expect(retained.count == 1 && retained.first?.powerSplit == nil)
        #expect(retained.first?.avgSystemLoadW == point.avgSystemLoadW)
        #expect(try await store.loadRecent(since: start).isEmpty)
    }

    @Test
    func confirmedZeroesCountTowardsTheAverageAndAPendingDeviceDoesNot() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        let totals = [15.0, 24.3, 16.5, 28.2]
        for (index, total) in totals.enumerated() {
            try await store.append(makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(Double(index) * 60),
                adapterInputPowerW: total, systemLoadW: total, portPowerOutputs: index == 1 ? [port(7.8)] : [],
                pendingPortOutputs: index == 3 ? [.init(portIndex: 3, deviceName: "Dock")] : []
            ))
        }
        let recent = try await store.loadRecentRecords(since: start).map(RecentPowerSample.init(record:))
        #expect(recent.map(\.systemW) == totals)
        let trace = PowerSplitSeries(recent: recent)
        #expect(trace.points.map(\.segment) == [1, 1, 1])
        #expect(trace.points.map(\.split.macW) == [15, 16.5, 16.5])
        #expect(trace.points.map(\.split.usbW) == [0, 7.8, 0])
        #expect(trace.macAverageW == 16)

        let hour = DateInterval(start: start, duration: 3600)
        let bucket = try #require(try await store.aggregatedSeries(for: hour, bucketSeconds: 3600).first)
        #expect(bucket.powerSplit == RecordedPowerSplit(systemW: 18.6, usbW: 2.6, sampleCount: 3))
        #expect(bucket.powerSplit?.macW == 16)
        #expect(bucket.avgSystemLoadW == 21)
    }

    @Test(arguments: [(HistoryRange.last24Hours, 540), (.all, 82_800)])
    func adjacentBucketsBreakAcrossRealGaps(arguments: (HistoryRange, Int)) async throws {
        let (range, gap) = arguments
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        let width = Double(range.bucketSeconds)
        // Unpaired rows must not bridge the gap between valid observations.
        for (offset, ports) in [(0, [port(5)]), (range.bucketSeconds - 1, nil),
                                (range.bucketSeconds, nil), (gap, [])] {
            try await store.append(makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(Double(offset)), systemLoadW: 20, portPowerOutputs: ports
            ))
        }
        let data = try await store.loadInsights(for: range, now: start.addingTimeInterval(2 * width))
        let series = PowerSplitSeries(buckets: data.series, bucketSeconds: range.bucketSeconds)
        #expect(series.points.map(\.segment) == [1, 2])
        #expect(series.points.map(\.isIsolated) == [true, true])
        #expect(series.point(at: start.addingTimeInterval(width - 1))?.split.usbW == 5)
        #expect(series.point(at: start.addingTimeInterval(width))?.split.usbW == 0)
        #expect(series.point(at: start.addingTimeInterval(Double(gap)))?.split.usbW == 0)
        #expect(series.point(at: start.addingTimeInterval(2 * width)) == nil)
    }

    @Test
    func aSingleSplitBucketOwnsItsWholeIntervalEvenWhenTheFirstSampleWasLate() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        try await store.append(makeTelemetrySnapshot(timestamp: start.addingTimeInterval(30),
                                                     systemLoadW: 20, portPowerOutputs: [port(5)]))
        let data = try await store.loadInsights(for: .last24Hours, now: start.addingTimeInterval(600))
        let series = PowerSplitSeries(buckets: data.series, bucketSeconds: 300)
        #expect(series.domain.contains(start.addingTimeInterval(240)))
        #expect(series.point(at: start.addingTimeInterval(-1)) == nil)
        #expect(series.point(at: start.addingTimeInterval(240))?.split.macW == 15)
        #expect(series.point(at: start.addingTimeInterval(300)) == nil)
    }

    @Test
    func cursorDoesNotCarryASplitBackIntoRetainedHourlySummaries() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        for offset in [0.0, 4500.0] {
            try await store.append(makeTelemetrySnapshot(timestamp: start.addingTimeInterval(offset),
                                                         systemLoadW: 20, portPowerOutputs: [port(5)]))
        }
        try await store.purge(olderThan: start.addingTimeInterval(3600), rollupBucketSeconds: 3600)
        let data = try await store.loadInsights(for: .all, now: start.addingTimeInterval(8000))
        let series = PowerSplitSeries(buckets: data.series, bucketSeconds: data.range.bucketSeconds)
        #expect(data.series.count == 2)
        #expect(series.point(at: start.addingTimeInterval(300)) == nil)
        #expect(series.point(at: start.addingTimeInterval(4600))?.split.usbW == 5)
        #expect(series.point(at: start.addingTimeInterval(8000)) == nil)
    }

    @Test
    func uninterruptedRecordingIsOneLineWhereverSamplesFallInABucket() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        // The app saves about every 62 seconds, so samples drift across buckets.
        for index in 0..<200 {
            try await store.append(makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(7 + Double(index) * 62.5), systemLoadW: 12, portPowerOutputs: []
            ))
        }
        let range = HistoryRange.last24Hours
        let data = try await store.loadInsights(for: range, now: start.addingTimeInterval(200 * 62.5))
        let trace = PowerSplitSeries(buckets: data.series, bucketSeconds: range.bucketSeconds)
        #expect(trace.points.count == data.series.count)
        #expect(Set(trace.points.map(\.segment)) == [1])
        #expect(trace.macAverageW == 12)
    }

    @Test
    func savingUSBOutputLeavesTheSchemaOlderBuildsCanOpen() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        // A database as 0.9.7 leaves it: version 5, no USB total and no index.
        try await store.append(makeTelemetrySnapshot(timestamp: start, systemLoadW: 12.3456))
        try sql(url, "DROP INDEX telemetry_samples_usb_output_idx;")
        let old = try #require(try await store.loadRecentRecords(since: start).first)
        #expect(old.snapshot.systemLoadW == 12.3456)
        #expect(old.usbOutputW == nil && old.powerSplit == nil)

        try await store.append(makeTelemetrySnapshot(
            timestamp: start.addingTimeInterval(60), systemLoadW: 15, portPowerOutputs: [port(2)]
        ))
        #expect(try version(url) == 5)
        #expect(try HistoryDatabaseBackup.existingBackups(for: url).isEmpty)
        let hour = DateInterval(start: start, duration: 3600)
        let mixed = try await store.aggregatedSeries(for: hour, bucketSeconds: 3600)
        #expect(mixed.first?.powerSplit == RecordedPowerSplit(systemW: 15, usbW: 2))
        #expect(mixed.first?.sampleCount == 2)

        // Every payload still decodes with the fields 0.9.7 knows.
        struct PayloadIn097: Decodable {
            let version: Int
            let capturedAt: Date
            let systemLoadW: Double?
            let powerMeasurementSetSource: PowerMeasurementSetSource?
        }
        let payloads = try texts(url, "SELECT measurement_payload FROM telemetry_samples ORDER BY ts;")
        let decoded = try payloads.map { try JSONDecoder().decode(PayloadIn097.self, from: Data($0.utf8)) }
        #expect(decoded.map(\.version) == [1, 1])
        #expect(decoded.map(\.systemLoadW) == [12.3456, 15])
        #expect(payloads.map { $0.contains("usbOutputW") } == [false, true])
    }

    @Test
    func chartsReadUSBOutputWithoutOpeningPayloads() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        try await HistoryStore(databaseURL: url).append(makeTelemetrySnapshot(portPowerOutputs: []))
        let plan = try texts(url, "EXPLAIN QUERY PLAN \(HistoryStore.powerSplitQuery)", column: 3)
        #expect(plan.contains { $0.contains("USING COVERING INDEX telemetry_samples_usb_output_idx") })
    }

    @Test
    func historySavesTheUnroundedTotalAndNothingAboutThePorts() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let outputs = [1, 2].map {
            PortPowerOutput(portIndex: $0, watts: 1.249, voltageV: nil, currentA: nil, allocatedW: nil,
                            deviceName: "SensitiveDeviceName")
        }
        let snapshot = makeTelemetrySnapshot(systemLoadW: 20.045, portPowerOutputs: outputs)
        try await store.append(snapshot)
        let row = try #require(try await store.loadRecentRecords(since: snapshot.timestamp).first)
        #expect(row.usbOutputW == 2.498)
        #expect(row.powerSplit == RecordedPowerSplit(systemW: 20.045, usbW: 2.498))
        #expect(row.powerSplit?.macW == 17.547)
        #expect(row.snapshot.systemLoadW == 20.045)
        #expect(row.snapshot.portPowerOutputs == nil)
        #expect(row.snapshot.pendingPortOutputs == nil)
        #expect(try Data(contentsOf: url).range(of: Data("SensitiveDeviceName".utf8)) == nil)
        for format in HistoryExportFormat.allCases {
            let output = try HistoryExporter.data(for: [row.snapshot], format: format)
            let text = String(decoding: output, as: UTF8.self)
            #expect(!text.contains("SensitiveDeviceName"))
            #expect(!text.contains("usbOutputW") && !text.contains("2.498"))
            #expect(text.contains("20.045"))
        }
    }

    @Test
    func onlyReadingsThatFitTheSystemLoadBecomeATotal() {
        func total(_ snapshot: TelemetrySnapshot) -> Double? { snapshot.recordedUSBOutputW }
        #expect(total(makeTelemetrySnapshot(systemLoadW: 20, portPowerOutputs: [])) == 0)
        // Too small to draw beside the Mac, but still a reading and not a gap.
        #expect(total(makeTelemetrySnapshot(systemLoadW: 20, portPowerOutputs: [port(0.04)])) == 0.04)
        // Each port rounds to zero on screen, but together they exceed the raw system load.
        #expect(total(makeTelemetrySnapshot(adapterInputPowerW: 0.08, systemLoadW: 0.08,
                                            portPowerOutputs: [port(0.049), port(0.049)])) == nil)
        #expect(total(makeTelemetrySnapshot(systemLoadW: 20, portPowerOutputs: nil)) == nil)
        #expect(total(makeTelemetrySnapshot(systemLoadW: nil, portPowerOutputs: [])) == nil)
        #expect(total(makeTelemetrySnapshot(systemLoadW: nil, portPowerOutputs: [port(2)])) == nil)
        #expect(total(makeTelemetrySnapshot(systemLoadW: 20, portPowerOutputs: [port(20)])) == nil)
        #expect(total(makeTelemetrySnapshot(batteryCurrentA: .nan, systemLoadW: 20, portPowerOutputs: [port(2)])) == nil)
    }

    @Test
    func preciseTimestampsControlFilteringAndOrderWithinOneSecond() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        for offset in [0.4, 0.1, 0.3] {
            try await store.append(makeTelemetrySnapshot(timestamp: start.addingTimeInterval(offset)))
        }
        let rows = try await store.loadRecentRecords(since: start.addingTimeInterval(0.2))
        #expect(rows.map(\.snapshot.timestamp) == [0.3, 0.4].map { start.addingTimeInterval($0) })
    }

    @Test
    func duplicateTimesHaveDistinctStableChartIdentities() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let snapshot = makeTelemetrySnapshot()
        try await store.append(snapshot)
        try await store.append(snapshot)
        let first = try await store.loadRecentRecords(since: snapshot.timestamp)
        let second = try await store.loadRecentRecords(since: snapshot.timestamp)
        #expect(first.count == 2)
        #expect(Set(first.map(\.id)).count == 2)
        #expect(first.map(\.id) == second.map(\.id))
        #expect(Set(first.map { RecentPowerSample(record: $0).id }).count == 2)
    }

    @Test
    func migrationRetainsUnknownLegacyProvenanceAndAPreUpgradeBackup() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let sample = makeTelemetrySnapshot(batteryPowerW: 0.3504, powerMeasurementSetSource: .smc)
        try await store.append(sample)
        try sql(url, versionFourSQL)
        let restored = try await store.loadRecent(since: sample.timestamp)
        #expect(restored.first?.powerMeasurementSetSource == nil)
        #expect(restored.first?.batteryPowerW == 0.35)
        let backup = HistoryDatabaseBackup.url(for: url, schemaVersion: 4)
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(try version(backup) == 4)
        #expect(try version(url) == 5)
        let bytes = try Data(contentsOf: backup)
        _ = try await store.loadRecent(since: sample.timestamp)
        #expect(try Data(contentsOf: backup) == bytes)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(".history-backup-") }
        #expect(leftovers.isEmpty)
    }

    @Test
    func eachUpgradeKeepsItsOwnBackup() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        try await store.append(makeTelemetrySnapshot(timestamp: date))
        try sql(url, "PRAGMA user_version = 4;")
        _ = try await store.loadRecent(since: date)
        try sql(url, "PRAGMA user_version = 3;")
        _ = try await store.loadRecent(since: date)
        let backups = [3, 4].map { HistoryDatabaseBackup.url(for: url, schemaVersion: $0) }
        #expect(try backups.map(version) == [3, 4])
        #expect(try Set(HistoryDatabaseBackup.existingBackups(for: url)) == Set(backups))
        try await store.removeExpiredBackups(now: date, discardingAll: true)
        #expect(try HistoryDatabaseBackup.existingBackups(for: url).isEmpty)
    }

    @Test
    func preUpgradeBackupOutlivesSampleRetentionForFourteenDays() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        try await store.append(makeTelemetrySnapshot(timestamp: date))
        try sql(url, versionFourSQL)
        _ = try await store.loadRecent(since: date)
        let backup = HistoryDatabaseBackup.url(for: url, schemaVersion: 4)
        try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: backup.path)

        // Its only sample has expired, but the copy stays for going back.
        try await store.purge(olderThan: date.addingTimeInterval(3_600), rollupBucketSeconds: 3_600)
        try await store.removeExpiredBackups(now: date.addingTimeInterval(13 * 86_400), discardingAll: false)
        #expect(FileManager.default.fileExists(atPath: backup.path))

        try await store.removeExpiredBackups(now: date.addingTimeInterval(14 * 86_400), discardingAll: false)
        #expect(!FileManager.default.fileExists(atPath: backup.path))
    }

    @Test
    func disablingLongTermHistoryAlsoRemovesTheRollbackCopy() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let sample = makeTelemetrySnapshot()
        try await store.append(sample)
        try sql(url, versionFourSQL)
        _ = try await store.loadRecent(since: sample.timestamp)
        let backup = HistoryDatabaseBackup.url(for: url, schemaVersion: 4)
        #expect(FileManager.default.fileExists(atPath: backup.path))
        try await store.removeExpiredBackups(now: sample.timestamp, discardingAll: true)
        #expect(!FileManager.default.fileExists(atPath: backup.path))
        #expect(try await store.loadRecent(since: sample.timestamp).count == 1)
    }

    @Test
    func backupCleanupRemovesFilesLeftByAnInterruptedBackup() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        try await store.append(makeTelemetrySnapshot())
        for name in [".history-backup-A", ".history-backup-A-shm", ".history-backup-B-wal"] {
            FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: Data("x".utf8))
        }
        try await store.removeExpiredBackups(now: Date(), discardingAll: false)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(!remaining.contains { $0.hasPrefix(".history-backup-") })
        #expect(remaining.contains("history.sqlite3"))
    }

    @Test(arguments: [
        (TimeInterval?.some(86_400), Int?.none, true),
        (86_400, 3_600, false),
        (nil, nil, false),
        (nil, 3_600, false),
    ])
    func onlyDontKeepDiscardsBackupsEarly(rawWindow: TimeInterval?, bucketSeconds: Int?, discards: Bool) {
        #expect(HistoryDatabaseBackup.discardsAll(rawWindow: rawWindow, rollupBucketSeconds: bucketSeconds) == discards)
    }

    @Test
    func malformedPrecisionPayloadIsAReadFailure() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let sample = makeTelemetrySnapshot()
        try await store.append(sample)
        try sql(url, "UPDATE telemetry_samples SET measurement_payload = 'broken';")
        await #expect(throws: (any Error).self) {
            _ = try await store.loadRecent(since: sample.timestamp)
        }
        // Charts read the columns, and the USB index must not block a save.
        try await store.append(makeTelemetrySnapshot(timestamp: sample.timestamp.addingTimeInterval(60), portPowerOutputs: []))
        let day = DateInterval(start: sample.timestamp.addingTimeInterval(-60), duration: 86_400)
        let series = try await store.aggregatedSeries(for: day, bucketSeconds: 86_400 * 365)
        #expect(series.map(\.sampleCount) == [2])
        #expect(series.first?.powerSplit?.sampleCount == 1)
    }

    @Test
    func invalidUSBFieldsNeverContributeToEitherSumOrToThePairedCount() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        let rows = [
            #"{"version":1,"usbOutputW":5}"#, #"{"version":1,"usbOutputW":2.5}"#,
            #"{"version":1,"usbOutputW":0}"#, #"{"version":1,"usbOutputW":"broken"}"#,
            #"{"version":1,"usbOutputW":"7"}"#, #"{"version":1,"usbOutputW":true}"#,
            #"{"version":1,"usbOutputW":false}"#, #"{"version":1,"usbOutputW":-1}"#,
            #"{"version":1,"usbOutputW":25}"#, #"{"version":1,"usbOutputW":20}"#,
            #"{"version":2,"usbOutputW":5}"#, #"{"version":true,"usbOutputW":5}"#,
            #"{"version":1,"usbOutputW":{}}"#, #"{"version":1,"usbOutputW":null}"#,
            #"{"version":1,"usbOutputW":1e999}"#, #"{"usbOutputW":1}"#, "broken",
        ]
        for (index, payload) in rows.enumerated() {
            let watts = index < 3 ? 10.0 : 20.0
            try await store.append(makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(Double(index)), systemLoadW: watts
            ))
            try sql(url, "UPDATE telemetry_samples SET measurement_payload = '\(payload)' WHERE sample_id = \(index + 1);")
        }
        let range = DateInterval(start: start, duration: 300)
        let series = try await store.aggregatedSeries(for: range, bucketSeconds: 300)
        #expect(series.first?.sampleCount == rows.count)
        #expect(series.first?.powerSplit == RecordedPowerSplit(systemW: 10, usbW: 2.5, sampleCount: 3))
        await #expect(throws: (any Error).self) { _ = try await store.loadRecent(since: start) }
    }

    @Test
    func staleUSBIndexIsReplacedOnceWithoutChangingTheHistoryVersion() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let s = makeTelemetrySnapshot(systemLoadW: 20, portPowerOutputs: [port(5)])
        try await store.append(s)
        try sql(url, """
            DROP INDEX telemetry_samples_usb_output_idx;
            CREATE INDEX telemetry_samples_usb_output_idx ON telemetry_samples(ts, system_load_mw,
                CASE WHEN json_valid(measurement_payload) THEN json_extract(measurement_payload, '$.usbOutputW') END)
            WHERE CASE WHEN json_valid(measurement_payload) THEN json_extract(measurement_payload, '$.usbOutputW') END IS NOT NULL;
            """)
        let stale = try texts(url, "PRAGMA schema_version;")
        _ = try await store.latestSampleTimestamp()
        let rebuilt = try texts(url, "PRAGMA schema_version;")
        #expect(rebuilt != stale)
        let plan = try texts(url, "EXPLAIN QUERY PLAN \(HistoryStore.powerSplitQuery)", column: 3)
        #expect(plan.contains { $0.contains("USING COVERING INDEX telemetry_samples_usb_output_idx") })
        #expect(try await store.loadRecentRecords(since: s.timestamp).first?.usbOutputW == 5)
        #expect(try texts(url, "PRAGMA schema_version;") == rebuilt)
        #expect(try version(url) == 5)
    }

    @Test
    func failedUSBIndexCreationStillAllowsReadingAndWriting() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        _ = try await store.latestSampleTimestamp()
        try sql(url, """
            DROP INDEX telemetry_samples_usb_output_idx;
            CREATE TABLE telemetry_samples_usb_output_idx (placeholder INTEGER);
            """)
        let s = makeTelemetrySnapshot(systemLoadW: 20, portPowerOutputs: [port(5)])
        try await store.append(s)
        let range = DateInterval(start: s.timestamp, duration: 60)
        let series = try await store.aggregatedSeries(for: range, bucketSeconds: 300)
        #expect(series.first?.powerSplit == RecordedPowerSplit(systemW: 20, usbW: 5))
        try sql(url, "DROP TABLE telemetry_samples_usb_output_idx;")
        _ = try await store.latestSampleTimestamp()
        let plan = try texts(url, "EXPLAIN QUERY PLAN \(HistoryStore.powerSplitQuery)", column: 3)
        #expect(plan.contains { $0.contains("USING COVERING INDEX telemetry_samples_usb_output_idx") })
    }

    /// Version 4 had no payload, so nothing could be indexed inside it.
    private let versionFourSQL = """
        DROP INDEX telemetry_samples_usb_output_idx;
        ALTER TABLE telemetry_samples DROP COLUMN measurement_payload;
        PRAGMA user_version = 4;
        """

    private func port(_ watts: Double) -> PortPowerOutput {
        .init(portIndex: 2, watts: watts, voltageV: nil, currentA: nil, allocatedW: nil, deviceName: "TestDevice")
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("powerlens-history-regression-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func sql(_ url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        let connection = try #require(db)
        defer { sqlite3_close(connection) }
        try SQLiteStatement.execute(sql, using: connection)
    }

    private func texts(_ url: URL, _ sql: String, column: Int32 = 0) throws -> [String] {
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        let connection = try #require(db)
        defer { sqlite3_close(connection) }
        let statement = try SQLiteStatement.prepare(sql, using: connection, operation: "read test values")
        defer { sqlite3_finalize(statement) }
        var values: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            values.append(SQLiteStatement.textValue(statement, index: column) ?? "")
        }
        return values
    }

    private func version(_ url: URL) throws -> Int64? {
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        let connection = try #require(db)
        defer { sqlite3_close(connection) }
        return try SQLiteStatement.querySingleInt64("PRAGMA user_version;", using: connection) { _ in }
    }
}
