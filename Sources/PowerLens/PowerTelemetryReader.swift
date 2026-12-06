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
        let batteryRegistry = platform.readBatteryRegistry()
        // Read on every refresh: a device plugged in is shown as being
        // measured before macOS reports its port's power.
        let deviceNames = platform.readUSBDeviceNamesByPort()
        let reportingPorts = Set(
            LivePrecisionTelemetrySnapshotMapper.portPowerOutputs(
                batteryRegistry[TelemetrySystemContract.AppleSmartBatteryKey.powerOutDetails.rawValue]
            ).compactMap(\.portIndex)
        )
        return try LivePrecisionTelemetrySnapshotMapper(
            powerSourceInfo: platform.readPowerSourceDescription(),
            batteryRegistry: batteryRegistry,
            adapterDetails: platform.readAdapterDetails(),
            smcPower: try? smcPowerReader.readSnapshot(),
            environment: platform.readEnvironment(),
            usbDeviceNamesByPort: deviceNames ?? [:],
            pendingPortOutputs: portArrivals.pendingPorts(deviceNames: deviceNames, reportingPorts: reportingPorts)
        ).snapshot()
    }
}
