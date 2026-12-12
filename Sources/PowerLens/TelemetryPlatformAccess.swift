import AppKit
import Foundation
import IOKit
import IOKit.ps

struct FrontmostApplicationInfo: Equatable, Sendable {
    let bundleIdentifier: String?
    let localizedName: String?
}

struct TelemetryReadEnvironment {
    let lowPowerModeEnabled: Bool
    let thermalState: ProcessInfo.ThermalState
    let frontmostApplication: FrontmostApplicationInfo?
}

protocol TelemetryPlatformAccessing {
    func readPowerSourceDescription() -> [String: Any]
    func readAdapterDetails() -> [String: Any]
    func readBatteryRegistry() -> [String: Any]
    /// Direct USB connections keyed by PowerOutDetails' PortIndex.
    /// Nil means the registry scan failed, not that every port disconnected.
    func readUSBConnectionsByPort() -> [Int: USBPortConnection]?
    func readEnvironment() -> TelemetryReadEnvironment
}

enum PowerSourceDescriptionSelector {
    static func internalBattery(in descriptions: [[String: Any]]) -> [String: Any]? {
        descriptions.first { description in
            if let type = description[kIOPSTypeKey] as? String {
                return type == kIOPSInternalBatteryType
            }
            return description[kIOPSTransportTypeKey] as? String
                == kIOPSInternalType
        }
    }

    static func preferred(in descriptions: [[String: Any]]) -> [String: Any]? {
        // Keep the existing first-source behavior for Macs without a built-in
        // battery, while preventing a UPS from replacing laptop battery data.
        internalBattery(in: descriptions) ?? descriptions.first
    }
}

struct SystemTelemetryPlatformAccess: TelemetryPlatformAccessing {
    func readPowerSourceDescription() -> [String: Any] {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return [:]
        }

        let descriptions = list.compactMap { source in
            IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                as? [String: Any]
        }
        return PowerSourceDescriptionSelector.preferred(in: descriptions) ?? [:]
    }

    func readAdapterDetails() -> [String: Any] {
        guard let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] else {
            return [:]
        }

        return adapter
    }

    func readBatteryRegistry() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else {
            return [:]
        }

        defer {
            IOObjectRelease(service)
        }

        var properties: Unmanaged<CFMutableDictionary>?
        let result = IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
        guard result == KERN_SUCCESS,
              let dictionary = properties?.takeRetainedValue() as? [String: Any]
        else {
            return [:]
        }

        return dictionary
    }

    /// Walks from each USB device up to the `usb-drd` controller it hangs
    /// from. That controller and the port's power node carry the same
    /// `port-number`, which is the `PortIndex` in `PowerOutDetails`. Devices
    /// behind a hub are left out; the hub names the port. A device that only
    /// draws power, or that reaches the Mac through a Thunderbolt tunnel, has
    /// no such controller and leaves its port unnamed.
    func readUSBConnectionsByPort() -> [Int: USBPortConnection]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator)
            == KERN_SUCCESS else {
            return nil
        }
        guard iterator != 0 else { return [:] }
        defer { IOObjectRelease(iterator) }

        var connections: [Int: USBPortConnection] = [:]
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            guard let port = Self.usbPortNumber(above: device),
                  let name = Self.usbDeviceName(device) else {
                continue
            }
            var entryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(device, &entryID) == KERN_SUCCESS else {
                return nil
            }
            connections[port, default: USBPortConnection()].devices[entryID] = name
        }
        return IOIteratorIsValid(iterator) != 0 ? connections : nil
    }

    private static func usbDeviceName(_ device: io_registry_entry_t) -> String? {
        for key in ["USB Product Name", "kUSBProductString"] {
            guard let raw = IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String else { continue }
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        return nil
    }

    /// The port number of the controller above `device`, or nil when another
    /// USB device sits between them.
    private static func usbPortNumber(above device: io_registry_entry_t) -> Int? {
        var entry = device
        IOObjectRetain(entry)
        defer { IOObjectRelease(entry) }
        for _ in 0..<8 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else {
                return nil
            }
            IOObjectRelease(entry)
            entry = parent
            if IOObjectConformsTo(entry, "IOUSBHostDevice") != 0 {
                return nil
            }
            let type = IORegistryEntryCreateCFProperty(entry, "device_type" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data
            if type.map(USBPortDeviceNames.isUSBDRD) == true {
                let number = IORegistryEntryCreateCFProperty(entry, "port-number" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? Data
                return number.flatMap(USBPortDeviceNames.portNumber)
            }
        }
        return nil
    }

    func readEnvironment() -> TelemetryReadEnvironment {
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        return TelemetryReadEnvironment(
            lowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermalState: ProcessInfo.processInfo.thermalState,
            frontmostApplication: FrontmostApplicationInfo(
                bundleIdentifier: frontmostApp?.bundleIdentifier,
                localizedName: frontmostApp?.localizedName
            )
        )
    }
}

/// Registry entries live only for the current attachment. A hub can add a
/// second speed interface later, while two phones can have the same name.
/// Keep these transient IDs out of telemetry snapshots and history.
struct USBPortConnection: Sendable {
    var devices: [UInt64: String] = [:]

    var label: String { USBPortDeviceNames.label(Array(devices.values)) }

    func sharesDevice(with previous: Self) -> Bool {
        devices.keys.contains { previous.devices[$0] != nil }
    }
}

/// Decodes the device-tree values that tie a USB device to its port.
enum USBPortDeviceNames {
    /// `device_type` is a NUL-terminated C string.
    static func isUSBDRD(_ data: Data) -> Bool {
        String(decoding: data.prefix { $0 != 0 }, as: UTF8.self) == "usb-drd"
    }

    /// `port-number` is a little-endian 32-bit integer.
    static func portNumber(_ data: Data) -> Int? {
        guard data.count >= 4 else {
            return nil
        }
        let value = data.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        return value > 0 ? value : nil
    }

    /// A USB 3 hub shows up once per speed, so repeated names are dropped.
    /// Sorted, so the label does not change with the registry's order.
    static func label(_ names: [String]) -> String {
        Set(names).sorted().joined(separator: ", ")
    }
}

enum TelemetryValueParser {
    static func parsePowerSource(_ value: String?) -> PowerSourceKind {
        switch value {
        case kIOPMACPowerKey:
            .ac
        case kIOPMBatteryPowerKey:
            .battery
        case "Off Line":
            .offline
        default:
            .unknown
        }
    }

    static func inferredHealthText(from batteryRegistry: [String: Any]) -> String? {
        if intValue(
            batteryRegistry[
                TelemetrySystemContract.AppleSmartBatteryKey
                    .permanentFailureStatus.rawValue
            ]
        ) ?? 0 > 0 {
            return "Service Recommended"
        }

        if let design = batteryCapacity(.designCapacity, in: batteryRegistry),
           let max = batteryCapacity(.rawMaxCapacity, in: batteryRegistry),
           design > 0 {
            let ratio = Double(max) / Double(design) * 100
            if ratio >= 85 {
                return "Normal"
            }
            return "Aged"
        }

        return nil
    }

    /// Reads a top-level capacity first, then the copy inside `BatteryData`.
    static func batteryCapacity(
        _ key: TelemetrySystemContract.BatteryDataKey,
        in batteryRegistry: [String: Any]
    ) -> Int? {
        let batteryData = batteryRegistry[
            TelemetrySystemContract.AppleSmartBatteryKey.batteryData.rawValue
        ] as? [String: Any]
        return intValue(batteryRegistry[key.rawValue])
            ?? intValue(batteryData?[key.rawValue])
    }

    static func describe(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal:
            "Nominal"
        case .fair:
            "Fair"
        case .serious:
            "Serious"
        case .critical:
            "Critical"
        @unknown default:
            "Unknown"
        }
    }

    static func sanitize(minutes: Int?) -> Int? {
        guard let minutes, minutes > 0, minutes < 10_000 else {
            return nil
        }
        return minutes
    }

    static func intValue(_ any: Any?) -> Int? {
        switch any {
        case let value as Int:
            value
        case let value as Int32:
            Int(value)
        case let value as NSNumber:
            value.intValue
        case let value as Double:
            Int(value)
        default:
            nil
        }
    }

    static func doubleValue(_ any: Any?) -> Double? {
        switch any {
        case let value as Double:
            value
        case let value as Float:
            Double(value)
        case let value as Int:
            Double(value)
        case let value as Int32:
            Double(value)
        case let value as NSNumber:
            value.doubleValue
        default:
            nil
        }
    }

    static func boolValue(_ any: Any?) -> Bool? {
        switch any {
        case let value as Bool:
            value
        case let value as NSNumber:
            value.boolValue
        default:
            nil
        }
    }

    static func nonEmptyString(_ any: Any?) -> String? {
        guard let string = any as? String, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return string
    }

    static func milliwattsValue(_ any: Any?) -> Double? {
        doubleValue(any).map { $0 / 1000 }
    }
}
