import Foundation

/// Versioned, lossless numeric observations alongside the existing scaled
/// columns used by SQL aggregates. No policy, app, or hardware identifiers.
struct HistoricalMeasurements: Codable, Equatable, Sendable {
    let version: Int
    let capturedAt: Date
    let batteryLevel: Double?
    let batteryTemperatureC: Double?
    let batteryVoltageV: Double?
    let batteryCurrentA: Double?
    let batteryPowerW: Double?
    let adapterMaxPowerW: Double?
    let adapterInputPowerW: Double?
    let adapterVoltageV: Double?
    let adapterCurrentA: Double?
    let systemLoadW: Double?
    let powerMeasurementSetSource: PowerMeasurementSetSource?
    /// What the USB-C ports supplied in total, as read. Nil when unknown. An
    /// optional addition to version 1: older builds ignore it, and a payload
    /// without it decodes as nil.
    let usbOutputW: Double?

    init(_ sample: StoredTelemetrySample) {
        let snapshot = sample.snapshot
        version = 1
        capturedAt = snapshot.timestamp
        batteryLevel = snapshot.batteryLevel
        batteryTemperatureC = snapshot.batteryTemperatureC
        batteryVoltageV = snapshot.batteryVoltageV
        batteryCurrentA = snapshot.batteryCurrentA
        batteryPowerW = snapshot.batteryPowerW
        adapterMaxPowerW = snapshot.adapterMaxPowerW
        adapterInputPowerW = snapshot.adapterInputPowerW
        adapterVoltageV = snapshot.adapterVoltageV
        adapterCurrentA = snapshot.adapterCurrentA
        systemLoadW = snapshot.systemLoadW
        powerMeasurementSetSource = snapshot.powerMeasurementSetSource
        usbOutputW = sample.usbOutputW
    }

    func encoded() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    static func decode(_ text: String) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: Data(text.utf8))
        guard value.version == 1 else {
            throw HistoryStoreError.invalidConfiguration("Unsupported historical measurement version: \(value.version)")
        }
        return value
    }
}

struct StoredTelemetrySample: Sendable {
    enum ID: Hashable, Sendable {
        case database(Int64)
        case snapshot(UUID)
    }

    let id: ID
    let snapshot: TelemetrySnapshot
    /// Kept beside the snapshot, which drops its per-port readings.
    let usbOutputW: Double?

    var powerSplit: RecordedPowerSplit? {
        RecordedPowerSplit(systemW: snapshot.systemLoadW, usbW: usbOutputW)
    }

    init(id: ID, snapshot: TelemetrySnapshot, usbOutputW: Double?) {
        self.id = id
        self.snapshot = snapshot.historySnapshot
        self.usbOutputW = usbOutputW
    }

    init(capturing snapshot: TelemetrySnapshot) {
        self.init(id: .snapshot(snapshot.id), snapshot: snapshot, usbOutputW: snapshot.recordedUSBOutputW)
    }
}
