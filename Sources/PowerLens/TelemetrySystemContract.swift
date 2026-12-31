import Foundation

struct TelemetrySystemKeyPath: Equatable, Hashable, Sendable {
    let components: [String]

    init(_ key: String) {
        components = [key]
    }

    init(parent: String, child: String) {
        components = [parent, child]
    }

    var path: String {
        components.joined(separator: ".")
    }
}

/// System dictionary keys consumed by PowerLens telemetry readers.
///
/// The application and the compatibility probe both use these enums. The
/// external macOS profile remains an independent expectation so an accidental
/// contract change cannot update both sides of the CI comparison at once.
enum TelemetrySystemContract {
    enum IOPowerSourceKey: String, CaseIterable, Sendable {
        case currentCapacity = "Current Capacity"
        case powerSourceState = "Power Source State"
        case isCharging = "Is Charging"
        case isCharged = "Is Charged"
        case timeToEmpty = "Time to Empty"
        case timeToFullCharge = "Time to Full Charge"
        case batteryHealth = "BatteryHealth"
        case batteryHealthCondition = "BatteryHealthCondition"
        case hardwareSerialNumber = "Hardware Serial Number"
    }

    enum ExternalPowerAdapterKey: String, CaseIterable, Sendable {
        case description = "Description"
        case watts = "Watts"
        case voltage = "AdapterVoltage"
        case current = "Current"
    }

    enum AppleSmartBatteryKey: String, CaseIterable, Sendable {
        case voltage = "Voltage"
        case amperage = "Amperage"
        case powerTelemetryData = "PowerTelemetryData"
        case externalConnected = "ExternalConnected"
        case isCharging = "IsCharging"
        case fullyCharged = "FullyCharged"
        case designCapacity = "DesignCapacity"
        case rawMaxCapacity = "AppleRawMaxCapacity"
        case nominalChargeCapacity = "NominalChargeCapacity"
        case cycleCount = "CycleCount"
        case designCycleCount = "DesignCycleCount9C"
        case temperature = "Temperature"
        case deviceName = "DeviceName"
        case serial = "Serial"
        case permanentFailureStatus = "PermanentFailureStatus"
        case batteryData = "BatteryData"
        /// One dictionary per USB-C port that powers a connected device.
        /// The key is absent while no port supplies power.
        case powerOutDetails = "PowerOutDetails"
        /// One dictionary per port in port order, USB-C ports first.
        case portControllerInfo = "PortControllerInfo"
    }

    /// Keys inside each `PowerOutDetails` entry, in mW, mV, and mA. macOS
    /// refreshes them about once a minute and can keep a port's last reading
    /// for up to a minute after its device is unplugged.
    enum PowerOutDetailsKey: String, CaseIterable, Sendable {
        case portIndex = "PortIndex"
        case accumulatorCount = "AccumulatorCount"
        case watts = "Watts"
        case voltage = "AdapterVoltage"
        case current = "Current"
        case allocatedPower = "USBWakePoolPowermW"
    }

    /// Keys inside each `PortControllerInfo` entry, in mW.
    enum PortControllerInfoKey: String, CaseIterable, Sendable {
        /// The most an attached power source offers. 0 without one.
        case maxPower = "PortControllerMaxPower"
    }

    /// macOS 27.2 publishes capacities only inside `BatteryData`; earlier
    /// releases also publish them at the top level, which takes precedence.
    enum BatteryDataKey: String, CaseIterable, Sendable {
        case designCapacity = "DesignCapacity"
        case rawMaxCapacity = "AppleRawMaxCapacity"
        case nominalChargeCapacity = "NominalChargeCapacity"
    }

    enum PowerTelemetryKey: String, CaseIterable, Sendable {
        case batteryPower = "BatteryPower"
        case systemPowerIn = "SystemPowerIn"
        case systemLoad = "SystemLoad"
        case systemVoltageIn = "SystemVoltageIn"
        case systemCurrentIn = "SystemCurrentIn"
    }

    enum AppleSMCKey: String, CaseIterable, Sendable {
        case batteryPower = "SBAP"
        case externalPower = "PDTR"
        case systemPower = "PSTR"
        /// Battery temperature sensors in °C. macOS 27.2 no longer publishes
        /// the AppleSmartBattery `Temperature` key.
        case batteryTemperature0 = "TB0T"
        case batteryTemperature1 = "TB1T"
        case batteryTemperature2 = "TB2T"
        /// Voltage and current each USB-C port supplies. The keys are not
        /// documented. macOS copies the same reading into `PowerOutDetails`
        /// once a minute.
        case port1Voltage = "D1JV"
        case port1Current = "D1JI"
        case port2Voltage = "D2JV"
        case port2Current = "D2JI"
        case port3Voltage = "D3JV"
        case port3Current = "D3JI"
        case port4Voltage = "D4JV"
        case port4Current = "D4JI"

        static let batteryTemperatures: [Self] = [
            .batteryTemperature0, .batteryTemperature1, .batteryTemperature2,
        ]

        /// Numbered like `PortIndex` in `PowerOutDetails`.
        static let portOutputs: [Int: (voltage: Self, current: Self)] = [
            1: (.port1Voltage, .port1Current),
            2: (.port2Voltage, .port2Current),
            3: (.port3Voltage, .port3Current),
            4: (.port4Voltage, .port4Current),
        ]
    }

    static let smcFloatDataType = "flt "
    static let smcFloatDataSize = 4

    static let ioPowerSourceKeyPaths = IOPowerSourceKey.allCases.map {
        TelemetrySystemKeyPath($0.rawValue)
    }

    static let externalPowerAdapterKeyPaths =
        ExternalPowerAdapterKey.allCases.map {
            TelemetrySystemKeyPath($0.rawValue)
        }

    static let appleSmartBatteryKeyPaths =
        AppleSmartBatteryKey.allCases.map {
            TelemetrySystemKeyPath($0.rawValue)
        } + PowerTelemetryKey.allCases.map {
            TelemetrySystemKeyPath(
                parent: AppleSmartBatteryKey.powerTelemetryData.rawValue,
                child: $0.rawValue
            )
        } + BatteryDataKey.allCases.map {
            TelemetrySystemKeyPath(
                parent: AppleSmartBatteryKey.batteryData.rawValue,
                child: $0.rawValue
            )
        }

}
