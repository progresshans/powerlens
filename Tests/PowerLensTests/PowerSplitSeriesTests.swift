import Foundation
import SwiftUI
import Testing
@testable import PowerLens

struct PowerSplitSeriesTests {
    private let start = Date(timeIntervalSince1970: 1_728_000_000)
    private func recent(_ offset: Double, _ mac: Double?) -> RecentPowerSample {
        .init(date: start.addingTimeInterval(offset), inputW: 19, systemW: 24,
              powerSplit: RecordedPowerSplit(systemW: mac.map { $0 + 2 }, usbW: 2))
    }

    @Test
    func missingRowsAndSleepBreakTheLineWithoutInsertingZeroes() {
        let items = [recent(0, 5), recent(60, 7), recent(120, nil), recent(180, 9),
                     recent(420, 10), recent(480, 14), recent(540, nil)]
        let series = PowerSplitSeries(recent: items)
        #expect(series.points.map(\.segment) == [1, 1, 2, 3, 3])
        #expect(series.points.map(\.isIsolated) == [false, false, true, false, false])
        #expect(series.points.map(\.split.macW) == [5, 7, 9, 10, 14])
        #expect(series.macAverageW == 9)
        #expect(series.point(at: start.addingTimeInterval(10))?.split.macW == 5)
        #expect(series.point(at: start.addingTimeInterval(120)) == nil)
        #expect(series.point(at: start.addingTimeInterval(300)) == nil)
        #expect(series.point(at: start.addingTimeInterval(455))?.split.macW == 14)
        #expect(series.domain.upperBound == start.addingTimeInterval(540))
        #expect(series.domain.lowerBound == start.addingTimeInterval(540 - 3600))
        #expect(PowerSplitSeries(recent: [recent(0, nil)]).points.isEmpty)
        #expect(PowerSplitSeries(recent: []).macAverageW == nil)
    }

    @Test
    func chartKeepsStableSampleIdentityEvenWhenTwoObservationsShareATimestamp() {
        let items = [recent(0, 5), recent(0, 7)]
        let series = PowerSplitSeries(recent: items)
        #expect(Set(series.points.map(\.id)).count == 2)
        #expect(series.points.map(\.id) == PowerSplitSeries(recent: items).points.map(\.id))
    }

    @Test
    func historyWeighsBucketsByTheirSamplesAndBreaksWhereOneIsMissing() {
        func bucket(_ offset: Int, _ mac: Double?, _ samples: Int) -> AggregatedTelemetryPoint {
            .init(bucketStart: start.addingTimeInterval(Double(offset)), avgBatteryLevel: nil, minBatteryLevel: nil,
                  maxBatteryLevel: nil, avgAdapterInputPowerW: nil, avgSystemLoadW: 30, maxSystemLoadW: nil,
                  avgBatteryPowerW: nil, avgTemperatureC: nil, maxTemperatureC: nil, sampleCount: 10,
                  powerSplit: RecordedPowerSplit(systemW: mac.map { $0 + 1 }, usbW: 1, sampleCount: samples))
        }
        // A long-term summary without a split comes first, and one bucket is absent.
        let series = PowerSplitSeries(buckets: [
            bucket(-86_400, nil, 1), bucket(40, 12, 3), bucket(300, 4, 1), bucket(900, 10, 2),
        ], bucketSeconds: 300)
        #expect(series.points.map(\.segment) == [1, 1, 2])
        #expect(series.points.map(\.isIsolated) == [false, false, true])
        #expect(series.macAverageW == 10)
        #expect(series.domain == start.addingTimeInterval(-86_400)...start.addingTimeInterval(1200))
        #expect(series.point(at: start.addingTimeInterval(600)) == nil)
        #expect(series.point(at: start.addingTimeInterval(1199))?.split.macW == 10)
        #expect(series.point(at: start.addingTimeInterval(1200)) == nil)
    }

    @Test @MainActor
    func chartRendersAStandAloneObservationAndAGap() {
        let series = PowerSplitSeries(recent: [recent(0, 10), recent(60, nil), recent(120, 12), recent(180, 14)])
        let plot = PowerSplitChart(series: series).frame(width: 460, height: 180)
        #expect(ImageRenderer(content: plot).cgImage != nil)
    }

    @Test
    func theMacAverageDescribesExactlyTheReadingsItUsed() throws {
        let samples = (0..<60).map { recent(Double($0 * 60), $0 < 42 ? nil : 14.7) }
        let paired = try #require(RecentPowerAverage(samples: samples, series: PowerSplitSeries(recent: samples)))
        #expect(paired.usesSplit)
        #expect(paired.caption == L10n.tr("tile.mac.splitAverage", "14.7W"))
        #expect(paired.countLabel.contains("18/60"))

        let unknown = Array(samples.prefix(42))
        let fallback = try #require(RecentPowerAverage(samples: unknown, series: PowerSplitSeries(recent: unknown)))
        #expect(!fallback.usesSplit)
        #expect(fallback.caption == L10n.tr("tile.mac.average", "24.0W"))
        #expect(fallback.countLabel.contains("42/42"))
        #expect(RecentPowerAverage(samples: [], series: PowerSplitSeries(recent: [])) == nil)
    }

    @Test
    func accessiblePowerNamesBothReadingsAndTheirUnits() throws {
        let series = PowerSplitSeries(recent: [recent(0, 10), recent(60, nil), recent(120, 12), recent(180, 14)])
        #expect(series.points.count == 3)
        for point in series.points {
            let mac = L10n.text("flow.node.mac") + " " + Formatters.power(point.split.macW)
            let usb = L10n.text("flow.node.devices") + " " + Formatters.power(point.split.usbW)
            #expect(point.accessiblePower == mac + ", " + usb)
            #expect(point.accessiblePower.filter { $0 == "W" }.count == 2)
        }
    }

    @Test
    func breakdownCopyIsPresentInBothLanguages() {
        for language in [AppLanguage.english, .korean] {
            for key in ["history.power.view", "history.power.overview", "history.power.split",
                        "history.power.measuredOnly", "history.power.averages", "tile.mac.splitAverage", "tile.mac.count"] {
                let translated = language.bundle.localizedString(forKey: key, value: nil, table: "Localizable")
                #expect(!translated.isEmpty && translated != key)
            }
        }
    }
}
