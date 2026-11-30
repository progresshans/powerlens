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
        func processNanoseconds() throws -> UInt64 {
            try #require(ProcessEnergySampler.captureProcessSnapshot().first { $0.pid == pid }).cpuNanoseconds
        }

        // Burn 0.2 s of this thread's CPU time, measured by a clock that is
        // documented in nanoseconds, and compare with what the sampler reads.
        let before = try processNanoseconds()
        let threadStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var value = 1.0
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadStart < 200_000_000 {
            value += sin(value)
        }
        let measured = try processNanoseconds() - before

        // Ticks read as nanoseconds would come to about 4.8 ms.
        #expect(measured >= 190_000_000, "measured \(measured) ns, value \(value)")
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
