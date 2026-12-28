typealias RecentPowerHistoryModel = HistoryQueryModel<[RecentPowerSample]>

extension HistoryQueryModel where Value == [RecentPowerSample] {
    var samples: [RecentPowerSample] { data ?? [] }
}

/// The sparkline and average must use the same population, even when the
/// latest live reading can be split but none of the stored samples can.
struct RecentPowerAverage {
    let usesSplit: Bool
    let caption: String
    let countLabel: String

    init?(samples: [RecentPowerSample], series: PowerSplitSeries) {
        let count: Int
        if let average = series.macAverageW {
            usesSplit = true
            count = series.points.count
            caption = L10n.tr("tile.mac.splitAverage", Formatters.power(average))
        } else {
            let values = samples.compactMap(\.systemW)
            guard !values.isEmpty else { return nil }
            usesSplit = false
            count = values.count
            caption = L10n.tr("tile.mac.average", Formatters.power(values.reduce(0, +) / Double(count)))
        }
        countLabel = L10n.tr("tile.mac.count", String(count), String(samples.count))
    }
}
