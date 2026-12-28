import Foundation

/// Mac use and USB output over the same samples. History saves only the USB
/// total. The Mac's share is the system load without it. Samples with an
/// unknown total have no split, including in averages.
struct RecordedPowerSplit: Equatable, Sendable {
    let macW: Double
    let usbW: Double
    let sampleCount: Int

    /// Kept to the milliwatt, the precision of the system load column, so one
    /// sample and a chart bucket holding only that sample agree.
    init?(systemW: Double?, usbW: Double?, sampleCount: Int = 1) {
        guard let systemW, let usbW, systemW.isFinite, usbW.isFinite, systemW >= 0, usbW >= 0,
              usbW == 0 || usbW < systemW, sampleCount > 0 else { return nil }
        macW = ((systemW - usbW) * 1000).rounded() / 1000
        self.usbW = (usbW * 1000).rounded() / 1000
        self.sampleCount = sampleCount
    }

    init?(snapshot: TelemetrySnapshot) {
        self.init(systemW: snapshot.systemLoadW, usbW: snapshot.recordedUSBOutputW)
    }
}

extension TelemetrySnapshot {
    /// Keep the unrounded total only when every attached port has a current
    /// reading. An empty scan and explicit zero reports can both establish 0 W.
    var recordedUSBOutputW: Double? {
        guard usbPowerCoverage == .complete, let ports = portPowerOutputs,
              let systemLoadW, systemLoadW.isFinite, systemLoadW >= 0 else { return nil }
        let flow = PowerFlowReadings(snapshot: self)
        guard flow.systemPowerSource == .measured else { return nil }
        guard !ports.isEmpty else { return 0 }
        let total = ports.reduce(0) { $0 + $1.watts }
        guard flow.hasBalancedFlow, flow.rejectedDeviceTotalW == nil,
              total > 0, total < systemLoadW else { return nil }
        return total
    }
}

/// Missing observations and sleep gaps break the line. Single observations
/// still get a visible point.
struct PowerSplitSeries {
    struct Point: Identifiable {
        enum ID: Hashable {
            case sample(StoredTelemetrySample.ID)
            case bucket(Date)
        }

        let id: ID
        let date: Date
        let split: RecordedPowerSplit
        let segment: Int
        var isIsolated: Bool
        var selectableDates: ClosedRange<Date>
    }

    let points: [Point]
    let domain: ClosedRange<Date>
    let macAverageW: Double?

    /// Do not snap a cursor in a missing interval to a distant reading.
    func point(at date: Date) -> Point? {
        points.first { $0.selectableDates.contains(date) }
    }

    init(recent: [RecentPowerSample]) {
        // Half of a one-minute sample on either side.
        self.init(
            observations: recent.map { (.sample($0.id), $0.date, $0.powerSplit) },
            longestStep: TimeInterval(HistoryStore.maximumAwakeGapSeconds), radius: 30, window: RecentPowerSample.window
        )
    }

    init(buckets: [AggregatedTelemetryPoint], bucketSeconds: Int) {
        let width = TimeInterval(bucketSeconds)
        self.init(
            observations: buckets.map { (.bucket($0.bucketStart), $0.bucketStart, $0.powerSplit) },
            longestStep: width, radius: width / 2, window: nil
        )
    }

    /// Two neighbors at most `longestStep` apart share a line. `radius` is how
    /// far from a point the cursor still selects it.
    private init(
        observations: [(Point.ID, Date, RecordedPowerSplit?)],
        longestStep: TimeInterval,
        radius: TimeInterval,
        window: TimeInterval?
    ) {
        let end = observations.last?.1 ?? .distantPast
        let start = window.map { end.addingTimeInterval(-$0) } ?? observations.first?.1 ?? end
        domain = start < end ? start...end : end.addingTimeInterval(-30)...end.addingTimeInterval(30)

        var points: [Point] = []
        var latestConnected: Date?
        var segment = 0
        var macSum = 0.0
        var sampleCount = 0
        for (id, date, split) in observations {
            guard let split else {
                latestConnected = nil
                continue
            }
            let connected = latestConnected.map { date <= $0 } ?? false
            // Neighbors on one line share the midpoint.
            var lower = date.addingTimeInterval(-radius)
            if connected, let previous = points.last {
                lower = previous.date.addingTimeInterval(date.timeIntervalSince(previous.date) / 2)
                points[points.count - 1].isIsolated = false
                points[points.count - 1].selectableDates = previous.selectableDates.lowerBound...lower
            } else {
                segment += 1
            }
            points.append(Point(
                id: id, date: date, split: split, segment: segment, isIsolated: !connected,
                selectableDates: lower...date.addingTimeInterval(radius)
            ))
            latestConnected = date.addingTimeInterval(longestStep)
            macSum += split.macW * Double(split.sampleCount)
            sampleCount += split.sampleCount
        }
        self.points = points
        macAverageW = sampleCount > 0 ? macSum / Double(sampleCount) : nil
    }
}
