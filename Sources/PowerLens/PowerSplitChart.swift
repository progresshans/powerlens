import Charts
import SwiftUI

struct PowerSplitPicker: View {
    @Binding var showsSplit: Bool

    var body: some View {
        Picker(L10n.text("history.power.view"), selection: $showsSplit) {
            Text(L10n.text("history.power.overview")).tag(false)
            Text(L10n.text("history.power.split")).tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
    }
}

/// Shared by the last hour, the Mac sparkline and the selected History range.
struct PowerSplitChart: View {
    let series: PowerSplitSeries
    var compact = false
    @State private var selection: Date?

    private let mac = L10n.text("flow.node.mac")
    private let usb = L10n.text("flow.node.devices")
    private let time = L10n.text("ui.history.axis.time")

    var body: some View {
        if compact {
            plot
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .accessibilityHidden(true)
        } else {
            VStack(alignment: .leading, spacing: Spacing.small) {
                HStack(spacing: Spacing.medium) {
                    LegendItem(title: mac, color: LensPalette.mac)
                    LegendItem(title: usb, color: LensPalette.devices)
                    Spacer(minLength: 0)
                    Text(L10n.text("history.power.measuredOnly"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                plot
                    .chartXSelection(value: $selection)
                    // Charts groups marks into summaries that discard per-mark
                    // units. Give each selectable pair one labelled value.
                    .accessibilityChildren {
                        ForEach(series.points) { point in
                            Text(point.date, format: .dateTime.month().day().hour().minute())
                                .accessibilityValue(Text(verbatim: point.accessiblePower))
                        }
                    }
                    .accessibilityLabel(L10n.text("history.power.split"))
            }
        }
    }

    private var plot: some View {
        Chart {
            ForEach(series.points) { point in
                let x = PlottableValue.value(time, point.date)
                let macValue = PlottableValue.value(mac, point.split.macW)
                let usbValue = PlottableValue.value(usb, point.split.usbW)
                if point.isIsolated {
                    PointMark(x: x, y: macValue)
                        .foregroundStyle(LensPalette.mac)
                        .symbolSize(compact ? 12 : 30)
                    if !compact {
                        PointMark(x: x, y: usbValue)
                            .foregroundStyle(LensPalette.devices)
                            .symbol(.square)
                    }
                } else {
                    LineMark(x: x, y: macValue, series: .value("segment", "mac-\(point.segment)"))
                        .foregroundStyle(LensPalette.mac)
                    if !compact {
                        LineMark(x: x, y: usbValue, series: .value("segment", "usb-\(point.segment)"))
                            .foregroundStyle(LensPalette.devices)
                            .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    }
                }
            }
            if let selection, let point = series.point(at: selection) {
                InsightsCharts.selectionRule(timeLabel: time, date: point.date, rows: [
                    (mac, Formatters.power(point.split.macW)),
                    (usb, Formatters.power(point.split.usbW)),
                ])
            }
        }
        .chartXScale(domain: series.domain)
        .chartLegend(.hidden)
    }
}

extension PowerSplitSeries.Point {
    var accessiblePower: String {
        let mac = L10n.text("flow.node.mac")
        let usb = L10n.text("flow.node.devices")
        return "\(mac) \(Formatters.power(split.macW)), \(usb) \(Formatters.power(split.usbW))"
    }
}
