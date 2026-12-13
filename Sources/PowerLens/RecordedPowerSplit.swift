import Foundation

/// The two values shown together in a balanced flow. Keep the exact displayed
/// pair so rounding individual ports cannot change the Mac value on reload.
/// A confirmed idle port contributes zero. Unknown, pending and legacy
/// samples have no pair, including in averages.
struct RecordedPowerSplit: Equatable, Sendable {
    let macW: Double
    let usbW: Double
    let sampleCount: Int

    init?(macW: Double?, usbW: Double?, sampleCount: Int = 1) {
        guard let macW, let usbW, macW.isFinite, usbW.isFinite,
              macW >= 0, usbW >= 0, macW > 0 || usbW == 0, sampleCount > 0 else { return nil }
        self.macW = macW
        self.usbW = usbW
        self.sampleCount = sampleCount
    }

    init?(snapshot: TelemetrySnapshot, readings: PowerFlowReadings? = nil) {
        guard let ports = snapshot.portPowerOutputs,
              snapshot.pendingPortOutputs?.isEmpty != false else { return nil }
        let flow = readings ?? PowerFlowReadings(snapshot: snapshot)
        guard flow.systemPowerSource == .measured else { return nil }
        if ports.isEmpty {
            self.init(macW: flow.systemPower?.watts, usbW: 0)
        } else {
            // A rejected or sub-resolution reading is not a confirmed zero.
            guard let split = flow.deviceSplit else { return nil }
            self.init(macW: split.mac.watts, usbW: split.devices.watts)
        }
    }
}

/// Missing observations and sleep gaps break the line. Single observations
/// still get a visible point. Bucket widths can differ across retention tiers.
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
        self.init(observations: recent.map {
            (.sample($0.id), $0.date, $0.powerSplit, HistoryStore.maximumAwakeGapSeconds)
        }, window: RecentPowerSample.window)
    }

    init(buckets: [AggregatedTelemetryPoint]) {
        self.init(observations: buckets.map {
            (.bucket($0.bucketStart), $0.bucketStart, $0.powerSplit, $0.bucketSeconds)
        }, window: nil)
    }

    private init(observations: [(Point.ID, Date, RecordedPowerSplit?, Int)], window: TimeInterval?) {
        let end = observations.last?.1 ?? .distantPast
        let start = window.map { end.addingTimeInterval(-$0) } ?? observations.first?.1 ?? end
        domain = start < end ? start...end : end.addingTimeInterval(-30)...end.addingTimeInterval(30)

        var points: [Point] = []
        var previousEnd: Date?
        var segment = 0
        var macSum = 0.0
        var sampleCount = 0
        for (id, date, split, interval) in observations {
            guard let split else {
                previousEnd = nil
                continue
            }
            let connected = previousEnd.map { date <= $0 } ?? false
            // Half a bucket (or half a one-minute sample) on either side.
            // Contiguous points share the midpoint, even across changes in resolution.
            let radius = window == nil ? TimeInterval(interval) / 2 : 30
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
            previousEnd = date.addingTimeInterval(TimeInterval(interval))
            macSum += split.macW * Double(split.sampleCount)
            sampleCount += split.sampleCount
        }
        self.points = points
        macAverageW = sampleCount > 0 ? macSum / Double(sampleCount) : nil
    }
}
