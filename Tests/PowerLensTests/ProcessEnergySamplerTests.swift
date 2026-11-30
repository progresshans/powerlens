import Foundation
import Testing
@testable import PowerLens

struct ProcessEnergySamplerTests {
    @Test
    func samplerRunsOffACachedTenSecondInterval() async {
        let sequence = LockedProcessSampleSequence()
        let sampler = ProcessEnergySampler(
            minimumSampleInterval: 10,
            snapshotProvider: sequence.next
        )
        let start = Date(timeIntervalSince1970: 2_000_000_000)

        let initial = await sampler.sample(now: start)
        let cached = await sampler.sample(
            now: start.addingTimeInterval(5)
        )
        let measured = await sampler.sample(
            now: start.addingTimeInterval(10)
        )

        #expect(initial.isEmpty)
        #expect(cached.isEmpty)
        #expect(sequence.callCount == 2)
        #expect(measured.count == 1)
        #expect(measured.first?.name == "Test")
        #expect(abs((measured.first?.energyImpact ?? 0) - 10) < 0.001)
    }

    @Test
    func machTimeIsConvertedToNanoseconds() {
        // A 24 MHz tick is 125/3 ns, so a second of CPU time is 24 million units.
        #expect(ProcessEnergySampler.nanoseconds(fromMachTime: 24_000_000, numer: 125, denom: 3) == 1_000_000_000)
        #expect(ProcessEnergySampler.nanoseconds(fromMachTime: 3, numer: 125, denom: 3) == 125)
        #expect(ProcessEnergySampler.nanoseconds(fromMachTime: .max, numer: 125, denom: 3) == .max)
    }

    @Test
    func realSnapshotReportsCPUTimeInNanoseconds() throws {
        let pid = getpid()
        func processClock() -> UInt64 {
            clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        }
        func snapshotNanoseconds() throws -> UInt64 {
            try #require(ProcessEnergySampler.captureProcessSnapshot().first { $0.pid == pid }).cpuNanoseconds
        }

        // Each snapshot reads this process's CPU time at some moment inside its
        // own bracket of a clock that is documented in nanoseconds.
        let p0 = processClock()
        let before = try snapshotNanoseconds()
        let p1 = processClock()

        // Burn 0.2 s of this thread's CPU time between the two snapshots.
        let threadStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var value = 1.0
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadStart < 200_000_000 {
            value += sin(value)
        }

        let p2 = processClock()
        let after = try snapshotNanoseconds()
        let p3 = processClock()
        let measured = after - before

        // Ticks read as nanoseconds would come to about 1/42 of the bracket,
        // and converting twice to about 42 times it. A millisecond of slack
        // covers the two clocks sampling running threads a moment apart.
        let slack: UInt64 = 1_000_000
        #expect(measured + slack >= p2 - p1, "measured \(measured) ns, bracket \(p2 - p1)...\(p3 - p0), value \(value)")
        #expect(measured <= p3 - p0 + slack, "measured \(measured) ns, bracket \(p2 - p1)...\(p3 - p0)")
    }

    @Test
    func powerLensItselfIsLeftOutOfTheRanking() async {
        let calls = LockedCallCounter()
        let sampler = ProcessEnergySampler(
            minimumSampleInterval: 10,
            excludedAppPath: "/Applications/PowerLens.app",
            snapshotProvider: {
                let call = UInt64(calls.next())
                return [
                    // PowerLens and a helper inside its bundle are the busiest.
                    ProcessEnergyProcessSample(
                        pid: 7,
                        cpuNanoseconds: call * 5_000_000_000,
                        idleWakeups: call * 100,
                        appPath: "/Applications/PowerLens.app"
                    ),
                    ProcessEnergyProcessSample(
                        pid: 8,
                        cpuNanoseconds: call * 3_000_000_000,
                        idleWakeups: 0,
                        appPath: "/Applications/PowerLens.app"
                    ),
                    ProcessEnergyProcessSample(
                        pid: 42,
                        cpuNanoseconds: call * 1_000_000_000,
                        idleWakeups: 0,
                        appPath: "/Applications/Test.app"
                    ),
                ]
            }
        )
        let start = Date(timeIntervalSince1970: 2_000_000_000)

        _ = await sampler.sample(now: start)
        let measured = await sampler.sample(now: start.addingTimeInterval(10))

        #expect(measured.map(\.name) == ["Test"])
    }

    @Test(arguments: [1.0, 3_600.0])
    func resetDiscardsCachedResultsAndStartsAFreshBaseline(pause: TimeInterval) async {
        let sequence = LockedProcessSampleSequence()
        let sampler = ProcessEnergySampler(
            minimumSampleInterval: 10,
            snapshotProvider: sequence.next
        )
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        _ = await sampler.sample(now: start)
        let beforePause = await sampler.sample(now: start.addingTimeInterval(10))
        #expect(beforePause.count == 1)

        await sampler.reset()
        await sampler.reset()
        #expect(sequence.callCount == 2)

        let resumedAt = start.addingTimeInterval(10 + pause)
        let baseline = await sampler.sample(now: resumedAt)
        let cached = await sampler.sample(now: resumedAt.addingTimeInterval(5))
        #expect(baseline.isEmpty)
        #expect(cached.isEmpty)
        #expect(sequence.callCount == 3)

        let measured = await sampler.sample(now: resumedAt.addingTimeInterval(10))
        #expect(sequence.callCount == 4)
        #expect(measured.count == 1)
        #expect(abs((measured.first?.energyImpact ?? 0) - 10) < 0.001)
    }
}

private final class LockedCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        calls += 1
        return calls
    }
}

private final class LockedProcessSampleSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func next() -> [ProcessEnergyProcessSample] {
        lock.lock()
        defer { lock.unlock() }

        calls += 1
        return [
            ProcessEnergyProcessSample(
                pid: 42,
                cpuNanoseconds: UInt64(calls) * 1_000_000_000,
                idleWakeups: 0,
                appPath: "/Applications/Test.app"
            )
        ]
    }
}
