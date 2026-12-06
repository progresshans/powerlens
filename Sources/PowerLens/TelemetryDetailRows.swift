import Foundation

enum TelemetryDetailRows {
    static func batterySnapshot(_ snapshot: TelemetrySnapshot) -> [(String, String)] {
        [
            (L10n.text("ui.detail.designCapacity"), snapshot.designCapacityMah.map(Formatters.capacity) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.fullChargeCapacity"), snapshot.fullChargeCapacityMah.map(Formatters.capacity) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.macOSCapacity"), snapshot.nominalCapacityMah.map(Formatters.capacity) ?? L10n.text("common.none")),
            (L10n.text("ui.metric.health"), snapshot.chargeHealthPercent.map(Formatters.percent) ?? L10n.text("common.none")),
            (L10n.text("ui.metric.cycles"), snapshot.cycleCount.map(String.init) ?? L10n.text("common.none")),
            (L10n.text("ui.metric.batteryTemp"), snapshot.batteryTemperatureC.map(Formatters.temperature) ?? L10n.text("common.none")),
        ]
    }

    static func powerSnapshot(_ snapshot: TelemetrySnapshot) -> [(String, String)] {
        [
            (L10n.text("ui.detail.inputVoltage"), snapshot.adapterVoltageV.map(Formatters.voltage) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.inputCurrent"), snapshot.adapterCurrentA.map(Formatters.current) ?? L10n.text("common.none")),
            (L10n.text("ui.metric.powerIn"), snapshot.adapterInputPowerW.map(Formatters.power) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.voltage"), snapshot.batteryVoltageV.map(Formatters.voltage) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.current"), Formatters.batteryCurrentFlow(snapshot.batteryCurrentA)),
            (
                L10n.text("ui.detail.batteryPower"),
                Formatters.batteryPowerFlow(
                    snapshot.batteryPowerW,
                    isApproximate: snapshot.batteryPowerIsDerived
                )
            ),
            (L10n.text("ui.metric.systemLoad"), snapshot.systemLoadW.map(Formatters.power) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.lowPowerMode"), snapshot.lowPowerModeEnabled ? L10n.text("common.on") : L10n.text("common.off")),
        ]
    }

    static func adapter(_ snapshot: TelemetrySnapshot) -> [(String, String)] {
        [
            (L10n.text("ui.detail.description"), snapshot.adapterDescription ?? L10n.text("common.none")),
            (L10n.text("ui.detail.maxPower"), snapshot.adapterMaxPowerW.map(Formatters.ratedPower) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.inputVoltage"), snapshot.adapterVoltageV.map(Formatters.voltage) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.inputCurrent"), snapshot.adapterCurrentA.map(Formatters.current) ?? L10n.text("common.none")),
        ]
    }

    static func system(_ snapshot: TelemetrySnapshot, lastRefreshAt: Date?) -> [(String, String)] {
        [
            (L10n.text("ui.detail.powerSource"), L10n.localizedPowerSource(snapshot.powerSource)),
            (L10n.text("ui.metric.load"), snapshot.systemLoadW.map(Formatters.power) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.lowPowerMode"), snapshot.lowPowerModeEnabled ? L10n.text("common.on") : L10n.text("common.off")),
            (L10n.text("ui.detail.lastUpdate"), Formatters.lastUpdated(lastRefreshAt ?? snapshot.timestamp)),
        ]
    }

    static func batteryPack(_ snapshot: TelemetrySnapshot) -> [(String, String)] {
        [
            (L10n.text("ui.detail.designCapacity"), snapshot.designCapacityMah.map(Formatters.capacity) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.fullChargeCapacity"), snapshot.fullChargeCapacityMah.map(Formatters.capacity) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.macOSCapacity"), snapshot.nominalCapacityMah.map(Formatters.capacity) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.serial"), snapshot.serialNumber ?? L10n.text("common.none")),
        ]
    }

    static func batteryFlow(_ snapshot: TelemetrySnapshot) -> [(String, String)] {
        [
            (L10n.text("ui.detail.voltage"), snapshot.batteryVoltageV.map(Formatters.voltage) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.current"), Formatters.batteryCurrentFlow(snapshot.batteryCurrentA)),
            (
                L10n.text("ui.detail.batteryPower"),
                Formatters.batteryPowerFlow(
                    snapshot.batteryPowerW,
                    isApproximate: snapshot.batteryPowerIsDerived
                )
            ),
            (L10n.text("ui.detail.timeToEmpty"), Formatters.minutes(snapshot.timeToEmptyMinutes)),
        ]
    }

    /// Battery facts behind the popover's "Show details" disclosure.
    static func popoverBattery(_ snapshot: TelemetrySnapshot) -> [(String, String)] {
        let none = L10n.text("common.none")
        return [
            (L10n.text("ui.detail.designCapacity"), snapshot.designCapacityMah.map(Formatters.capacity) ?? none),
            (L10n.text("ui.detail.fullChargeCapacity"), snapshot.fullChargeCapacityMah.map(Formatters.capacity) ?? none),
            (L10n.text("ui.detail.macOSCapacity"), snapshot.nominalCapacityMah.map(Formatters.capacity) ?? none),
            (L10n.text("ui.metric.cycles"), snapshot.cycleCount.map { L10n.tr("format.cycleCount", $0) } ?? none),
            (L10n.text("ui.detail.voltageCurrent"), voltageAndCurrent(
                voltage: snapshot.batteryVoltageV.map(Formatters.voltage),
                current: snapshot.batteryCurrentA.map { _ in Formatters.batteryCurrentFlow(snapshot.batteryCurrentA) }
            )),
            (
                L10n.text("ui.detail.batteryPower"),
                Formatters.batteryPowerFlow(snapshot.batteryPowerW, isApproximate: snapshot.batteryPowerIsDerived)
            ),
        ]
    }

    /// Charger facts behind the popover's "Show details" disclosure.
    static func popoverCharger(_ snapshot: TelemetrySnapshot) -> [(String, String)] {
        [
            (L10n.text("ui.detail.maxPower"), snapshot.adapterMaxPowerW.map(Formatters.ratedPower) ?? L10n.text("common.none")),
            (L10n.text("ui.detail.voltageCurrent"), voltageAndCurrent(
                voltage: snapshot.adapterVoltageV.map(Formatters.voltage),
                current: snapshot.adapterCurrentA.map(Formatters.current)
            )),
        ]
    }

    /// One row per USB-C port supplying a device, in port order: the device's
    /// name, or the port when it has none, and what the port supplies. A
    /// device plugged in moments ago shows as being measured. Empty when no
    /// port supplies power, so the popover leaves the section out.
    static func popoverUSBPorts(_ snapshot: TelemetrySnapshot) -> [(String, String)] {
        let reporting = (snapshot.portPowerOutputs ?? []).map { output in
            (port: output.portIndex, name: output.deviceName, value: Formatters.power(output.watts))
        }
        let measuring = (snapshot.pendingPortOutputs ?? [])
            .filter { pending in !reporting.contains { $0.port == pending.portIndex } }
            .map { (port: Optional($0.portIndex), name: Optional($0.deviceName), value: L10n.text("flow.value.measuring")) }
        return (reporting + measuring)
            .sorted { ($0.port ?? .max) < ($1.port ?? .max) }
            .map { row in
                let port = row.port.map { L10n.tr("ui.detail.usbPort", String($0)) }
                guard let name = row.name else {
                    return (port ?? L10n.text("flow.node.devices"), row.value)
                }
                return (name, port.map { "\($0) · \(row.value)" } ?? row.value)
            }
    }

    private static func voltageAndCurrent(voltage: String?, current: String?) -> String {
        switch (voltage, current) {
        case let (voltage?, current?): "\(voltage) · \(current)"
        case let (voltage?, nil): voltage
        case let (nil, current?): current
        case (nil, nil): L10n.text("common.none")
        }
    }
}
