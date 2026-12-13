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
        #expect(try version(url) == Int64(HistorySchema.currentVersion))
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
    func rawAndRolledUpSplitsUseTheSamePairedSamples(bucketSeconds: Int) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        let end = start.addingTimeInterval(Double(bucketSeconds))
        let range = DateInterval(start: start, end: end)
        let samples: [(Double, Double?)] = [(24.3, 7.8), (80, nil), (10.1, 2.3), (6.1, 11.4)]
        for (index, pair) in samples.enumerated() {
            try await store.append(makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(Double(index * 60 + 15)),
                adapterInputPowerW: pair.0, systemLoadW: pair.0,
                portPowerOutputs: pair.1.map {
                    [.init(portIndex: 2, watts: $0, voltageV: nil, currentA: nil, allocatedW: nil, deviceName: "TestDevice")]
                }
            ))
        }
        let raw = try await store.aggregatedSeries(for: range, bucketSeconds: bucketSeconds)
        let point = try #require(raw.first)
        let expected = RecordedPowerSplit(macW: 12.15, usbW: 5.05, sampleCount: 2)
        #expect(point.powerSplit == expected)
        #expect(point.avgSystemLoadW == 30.125)
        #expect(point.sampleCount == 4)
        let recent = try await store.loadRecentRecords(since: start).map(RecentPowerSample.init(record:))
        #expect(recent.map(\.powerSplit) == [
            .init(macW: 16.5, usbW: 7.8), nil, .init(macW: 7.8, usbW: 2.3), nil,
        ])
        let insights = try await store.loadInsights(for: .last24Hours, now: start.addingTimeInterval(300))
        #expect(insights.series.first?.powerSplit == expected)
        #expect(insights.series.first?.bucketStart == start.addingTimeInterval(15))

        try await store.purge(olderThan: end, rollupBucketSeconds: bucketSeconds)
        let retained = try await store.rollupSeries(for: range)
        #expect(retained.first?.powerSplit == expected)
        #expect(retained.first?.avgSystemLoadW == point.avgSystemLoadW)
        #expect(try await store.loadRecent(since: start).isEmpty)
        try await store.purge(olderThan: end, rollupBucketSeconds: nil)
        #expect(try await store.rollupSeries(for: range).isEmpty)
    }

    @Test(arguments: [3600, 86400])
    func confirmedZeroesSurviveStorageAndCountTowardsBothAverages(bucketSeconds: Int) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        let range = DateInterval(start: start, duration: Double(bucketSeconds))
        let phone = PortPowerOutput(portIndex: 2, watts: 7.8, voltageV: nil, currentA: nil, allocatedW: nil)
        let totals = [15.0, 24.3, 16.5, 28.2]
        for (index, total) in totals.enumerated() {
            let sample = makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(Double(index) * 60),
                adapterInputPowerW: total, systemLoadW: total, portPowerOutputs: index == 1 ? [phone] : [],
                pendingPortOutputs: index == 3 ? [.init(portIndex: 3, deviceName: "Dock")] : []
            )
            try await store.append(sample)
        }
        let recent = try await store.loadRecentRecords(since: start).map(RecentPowerSample.init(record:))
        #expect(recent.map(\.systemW) == totals)
        let trace = PowerSplitSeries(recent: recent)
        #expect(trace.points.map(\.segment) == [1, 1, 1])
        #expect(trace.points.map(\.split.macW) == [15, 16.5, 16.5])
        #expect(trace.points.map(\.split.usbW) == [0, 7.8, 0])
        #expect(trace.macAverageW == 16)

        let average = RecordedPowerSplit(macW: 16, usbW: 2.6, sampleCount: 3)
        let raw = try await store.aggregatedSeries(for: range, bucketSeconds: bucketSeconds)
        #expect(raw.first?.powerSplit == average)
        #expect(raw.first?.avgSystemLoadW == 21)
        try await store.purge(olderThan: range.end, rollupBucketSeconds: bucketSeconds)
        let retained = try await store.rollupSeries(for: range)
        #expect(retained.first?.powerSplit == average)
        #expect(retained.first?.avgSystemLoadW == 21)
    }

    @Test
    func aWholeBucketWithNoUSBPowerIsNotAMissingBucket() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        let range = DateInterval(start: start, duration: 7200)
        for (index, watts) in [12.0, 14.0, 16.0].enumerated() {
            try await store.append(makeTelemetrySnapshot(
                timestamp: start.addingTimeInterval(Double(index * 1800)),
                systemLoadW: watts, portPowerOutputs: []
            ))
        }
        try await store.purge(olderThan: range.end, rollupBucketSeconds: 3600)
        let buckets = try await store.rollupSeries(for: range)
        let trace = PowerSplitSeries(buckets: buckets)
        #expect(trace.points.map(\.split.macW) == [13, 16])
        #expect(trace.points.map(\.split.usbW) == [0, 0])
        #expect(trace.points.map(\.split.sampleCount) == [2, 1])
        #expect(trace.points.map(\.segment) == [1, 1])
        #expect(trace.macAverageW == 14)
    }

    @Test
    func versionFiveMigrationPreservesTotalsAndDoesNotInventUSBSamples() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        let boundary = start.addingTimeInterval(3600)
        try await store.append(makeTelemetrySnapshot(timestamp: start, systemLoadW: 17.275))
        try await store.append(makeTelemetrySnapshot(timestamp: boundary, systemLoadW: 12.3456))
        try await store.purge(olderThan: boundary, rollupBucketSeconds: 3600)
        try sql(url, """
            ALTER TABLE telemetry_samples DROP COLUMN mac_share_mw;
            ALTER TABLE telemetry_samples DROP COLUMN usb_output_mw;
            ALTER TABLE history_rollups DROP COLUMN mac_share_sum_mw;
            ALTER TABLE history_rollups DROP COLUMN usb_output_sum_mw;
            ALTER TABLE history_rollups DROP COLUMN power_split_count;
            PRAGMA user_version = 5;
            """)
        let rows = try await store.loadRecentRecords(since: start)
        let legacy = try #require(rows.first)
        #expect(legacy.snapshot.systemLoadW == 12.3456)
        #expect(legacy.powerSplit == nil)
        let rollup = try await store.rollupSeries(for: .init(start: start, end: boundary))
        #expect(rollup.first?.avgSystemLoadW == 17.275)
        #expect(rollup.first?.powerSplit == nil)
        #expect(try version(url) == 6)
        let backup = HistoryDatabaseBackup.url(for: url, schemaVersion: 5)
        #expect(try version(backup) == 5)
        let backupBytes = try Data(contentsOf: backup)
        try await store.append(makeTelemetrySnapshot(
            timestamp: boundary.addingTimeInterval(60), systemLoadW: 15,
            portPowerOutputs: [.init(portIndex: 1, watts: 2, voltageV: nil, currentA: nil, allocatedW: nil)]
        ))
        let mixed = try await store.aggregatedSeries(
            for: DateInterval(start: boundary, duration: 3600), bucketSeconds: 3600
        )
        #expect(mixed.first?.powerSplit == RecordedPowerSplit(macW: 13, usbW: 2))
        #expect(try Data(contentsOf: backup) == backupBytes)
    }

    @Test
    func historyCarriesOnlyAcceptedDisplayedPairsAndKeepsRawExports() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite3")
        let store = HistoryStore(databaseURL: url)
        let outputs = [1, 2].map {
            PortPowerOutput(portIndex: $0, watts: 1.249, voltageV: nil, currentA: nil, allocatedW: nil,
                            deviceName: "SensitiveDeviceName")
        }
        let snapshot = makeTelemetrySnapshot(systemLoadW: 20.045, portPowerOutputs: outputs)
        let expected = RecordedPowerSplit(macW: 17.6, usbW: 2.4)
        #expect(RecordedPowerSplit(snapshot: snapshot) == expected)
        #expect(RecordedPowerSplit(snapshot: makeTelemetrySnapshot(portPowerOutputs: nil)) == nil)
        #expect(RecordedPowerSplit(snapshot: makeTelemetrySnapshot(systemLoadW: nil, portPowerOutputs: [])) == nil)
        #expect(RecordedPowerSplit(snapshot: makeTelemetrySnapshot(systemLoadW: nil, portPowerOutputs: outputs)) == nil)
        #expect(RecordedPowerSplit(snapshot: makeTelemetrySnapshot(batteryCurrentA: .nan, portPowerOutputs: outputs)) == nil)
        try await store.append(snapshot)
        let records = try await store.loadRecentRecords(since: snapshot.timestamp)
        let row = try #require(records.first)
        #expect(row.powerSplit == expected)
        #expect(row.snapshot.systemLoadW == 20.045)
        #expect(row.snapshot.portPowerOutputs == nil)
        #expect(row.snapshot.pendingPortOutputs == nil)
        #expect(try Data(contentsOf: url).range(of: Data("SensitiveDeviceName".utf8)) == nil)
        for format in HistoryExportFormat.allCases {
            let output = try HistoryExporter.data(for: [row.snapshot], format: format)
            let text = String(decoding: output, as: UTF8.self)
            #expect(!text.contains("SensitiveDeviceName"))
            #expect(!text.contains("usbW") && !text.contains("macW"))
            #expect(text.contains("20.045"))
        }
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
        try sql(url, "ALTER TABLE telemetry_samples DROP COLUMN measurement_payload; PRAGMA user_version = 4;")
        let restored = try await store.loadRecent(since: sample.timestamp)
        #expect(restored.first?.powerMeasurementSetSource == nil)
        #expect(restored.first?.batteryPowerW == 0.35)
        let backup = HistoryDatabaseBackup.url(for: url, schemaVersion: 4)
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(try version(backup) == 4)
        #expect(try version(url) == Int64(HistorySchema.currentVersion))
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
        try sql(url, "ALTER TABLE telemetry_samples DROP COLUMN measurement_payload; PRAGMA user_version = 4;")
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
        try sql(url, "ALTER TABLE telemetry_samples DROP COLUMN measurement_payload; PRAGMA user_version = 4;")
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

    private func version(_ url: URL) throws -> Int64? {
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        let connection = try #require(db)
        defer { sqlite3_close(connection) }
        return try SQLiteStatement.querySingleInt64("PRAGMA user_version;", using: connection) { _ in }
    }
}
