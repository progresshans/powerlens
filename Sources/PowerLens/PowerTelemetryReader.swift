import Foundation

struct CompatibleTelemetryReader: TelemetrySnapshotReader {
    private let platform: any TelemetryPlatformAccessing

    init(platform: any TelemetryPlatformAccessing = SystemTelemetryPlatformAccess()) {
        self.platform = platform
    }

    func readSnapshot() throws -> TelemetrySnapshot {
        try CompatibleTelemetrySnapshotMapper(
            powerSourceInfo: platform.readPowerSourceDescription(),
            adapterDetails: platform.readAdapterDetails(),
            environment: platform.readEnvironment()
        ).snapshot()
    }
}

struct LivePrecisionTelemetryReader: TelemetrySnapshotReader {
    private let platform: any TelemetryPlatformAccessing
    private let smcPowerReader: any SMCPowerSnapshotReading
    private let portArrivals: PortArrivalTracker

    init(
        platform: any TelemetryPlatformAccessing = SystemTelemetryPlatformAccess(),
        smcPowerReader: any SMCPowerSnapshotReading = SMCPowerReader(),
        portArrivals: PortArrivalTracker = PortArrivalTracker()
    ) {
        self.platform = platform
        self.smcPowerReader = smcPowerReader
        self.portArrivals = portArrivals
    }

    func readSnapshot() throws -> TelemetrySnapshot {
        let powerSource = platform.readPowerSourceDescription()
        let batteryRegistry = platform.readBatteryRegistry()
        guard !powerSource.isEmpty, !batteryRegistry.isEmpty else {
            throw TelemetryReadError.unavailable
        }
        return try LivePrecisionTelemetrySnapshotMapper(
            powerSourceInfo: powerSource,
            batteryRegistry: batteryRegistry,
            adapterDetails: platform.readAdapterDetails(),
            smcPower: try? smcPowerReader.readSnapshot(),
            environment: platform.readEnvironment(),
            usbConnections: platform.readUSBConnectionsByPort(),
            portArrivals: portArrivals
        ).snapshot()
    }
}
