import Foundation
import Testing
@testable import PowerLens

struct HistoryExporterTests {
    @Test
    func csvHasHeaderAndOneRowPerSnapshot() {
        let snapshots = [
            makeTelemetrySnapshot(systemLoadW: 12.5),
            makeTelemetrySnapshot(systemLoadW: 20),
        ]

        let csv = HistoryExporter.csv(snapshots)
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)

        #expect(lines.count == 3)
        #expect(String(lines[0]) == HistoryExporter.csvColumns.joined(separator: ","))
        #expect(String(lines[1]).contains("12.500"))
    }

    @Test
    func jsonRoundTripsSnapshots() throws {
        let snapshots = [
            makeTelemetrySnapshot(
                batteryPowerW: 10.045,
                batteryPowerSource: .currentAndVoltage,
                systemLoadW: 12.5,
                chargingPolicyStatus: .manualLimit(targetPercent: 87)
            )
        ]

        let data = try HistoryExporter.jsonData(snapshots)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([TelemetrySnapshot].self, from: data)

        #expect(decoded.count == 1)
        #expect(decoded.first?.systemLoadW == 12.5)
        #expect(decoded.first?.cycleCount == 75)
        #expect(decoded.first?.chargingPolicyStatus == nil)
        #expect(decoded.first?.batteryPowerW == 10.045)
        #expect(
            decoded.first?.batteryPowerSource == .currentAndVoltage
        )
    }

    @Test
    func liveUSBDetailsStayOutOfBothExportFormats() throws {
        let live = makeTelemetrySnapshot(
            batteryPowerW: 5.3, adapterInputPowerW: 19, systemLoadW: 24.3, powerMeasurementSetSource: .smc,
            portPowerOutputs: [
                .init(portIndex: 1, watts: 7.8, voltageV: 5, currentA: 1.56, allocatedW: 12, deviceName: "TestPhone"),
            ],
            pendingPortOutputs: [.init(portIndex: 2, deviceName: "TestHub")]
        )
        let updated = live.withChargingPolicyStatus(.manualLimit(targetPercent: 85))
        #expect(updated.withChargingPolicyStatus(nil) == live)
        #expect(updated.primaryDisplayedPower?.watts == 16.5)
        for format in HistoryExportFormat.allCases {
            let data = try HistoryExporter.data(for: [updated], format: format)
            let text = String(decoding: data, as: UTF8.self)
            for liveField in ["portPowerOutputs", "pendingPortOutputs", "TestPhone", "TestHub", "chargingPolicyStatus"] {
                #expect(!text.contains(liveField))
            }
            #expect(text.contains("24.3"))
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try HistoryExporter.jsonData([updated])
        let exported = try decoder.decode([TelemetrySnapshot].self, from: data)
        #expect(exported == [updated.historySnapshot])
        #expect(exported.first?.powerMeasurementSetSource == .smc)
        #expect(updated.pendingPortOutputs?.first?.deviceName == "TestHub")
    }

    @Test
    func csvIncludesBatteryPowerSource() {
        let snapshot = makeTelemetrySnapshot(
            batteryPowerW: 10.045,
            batteryPowerSource: .currentAndVoltage
        )

        let fields = HistoryExporter.csv([snapshot])
            .split(separator: "\n")[1]
            .split(separator: ",", omittingEmptySubsequences: false)

        let sourceIndex = HistoryExporter.csvColumns.firstIndex(
            of: "battery_power_source"
        )
        #expect(sourceIndex != nil)
        #expect(
            sourceIndex.map { String(fields[$0]) }
                == BatteryPowerSource.currentAndVoltage.rawValue
        )
    }

    @Test
    func dataForFormatMatchesSerializers() throws {
        let snapshots = [makeTelemetrySnapshot(systemLoadW: 9)]

        let csvData = try HistoryExporter.data(for: snapshots, format: .csv)
        #expect(String(data: csvData, encoding: .utf8) == HistoryExporter.csv(snapshots))

        let jsonData = try HistoryExporter.data(for: snapshots, format: .json)
        #expect(jsonData == (try HistoryExporter.jsonData(snapshots)))
    }
}
