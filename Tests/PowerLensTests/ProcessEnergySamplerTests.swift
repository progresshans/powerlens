import Foundation
import Testing
@testable import PowerLens

struct ProcessEnergySamplerTests {
    private let start = Date(timeIntervalSince1970: 2_000_000_000)

    @Test
    func theFirstListFollowsAShortWindowAndLaterOnesTheFullInterval() async {
        let sequence = LockedAccountSequence()
        let sampler = ProcessEnergySampler(
            minimumSampleInterval: 10,
            firstSampleInterval: 2,
            accountsProvider: sequence.next
        )

        // The store refreshes every 3 seconds while the popover is open.
        let baseline = await sampler.sample(now: start)
        let tooSoon = await sampler.sample(now: start.addingTimeInterval(1))
        let first = await sampler.sample(now: start.addingTimeInterval(3))
        let cached = await sampler.sample(now: start.addingTimeInterval(12))
        let second = await sampler.sample(now: start.addingTimeInterval(13))

        #expect(baseline.isEmpty)
        #expect(tooSoon.isEmpty)
        #expect(first.map(\.name) == ["Test"])
        #expect(cached == first)
        #expect(sequence.callCount == 3)
        // A joule over the first 3 seconds, then another over the next 10.
        #expect(abs((first.first?.watts ?? 0) - 1.0 / 3) < 0.000_001)
        #expect(abs((second.first?.watts ?? 0) - 0.1) < 0.000_001)
    }

    @Test
    func appsAreRankedByTheEnergyAttributedToThem() async {
        let measured = await measure(
            before: [
                account(.coalition(1), "Google Chrome", own: 10 * joule),
                // A second coalition of the same app, such as an agent
                // inside its bundle that launchd started on its own.
                account(.coalition(2), "Google Chrome", own: 1 * joule),
                account(.coalition(3), "Slack", own: 40 * joule),
                account(.coalition(4), "Xcode", own: 3 * joule),
                account(.coalition(5), "Mail", own: 2 * joule),
            ],
            after: [
                account(.coalition(1), "Google Chrome", own: 12 * joule),
                account(.coalition(2), "Google Chrome", own: 2 * joule),
                account(.coalition(3), "Slack", own: 45 * joule),
                account(.coalition(4), "Xcode", own: 3 * joule + 200 * millijoule),
                account(.coalition(5), "Mail", own: 2 * joule + 150 * millijoule),
                // Launched between the samples: its total since launch is
                // not energy used in this interval.
                account(.coalition(6), "Preview", own: 90 * joule),
            ]
        )

        #expect(measured.map(\.name) == ["Slack", "Google Chrome", "Xcode"])
        #expect(zip(measured.map(\.watts), [0.5, 0.3, 0.02]).allSatisfy { abs($0 - $1) < 0.000_001 })
    }

    @Test
    func billedEnergyBelongsToTheAppItWasSpentFor() async {
        let measured = await measure(
            before: [
                account(.coalition(1), "Encoder", own: 0),
                account(.coalition(2), "Editor", own: 0),
                account(.coalition(3), "Indexer", own: 0),
            ],
            after: [
                // Encoder spent 3 J, 2 J of them on Editor's request.
                account(.coalition(1), "Encoder", own: 3 * joule, billedToOthers: 2 * joule),
                account(.coalition(2), "Editor", own: 1 * joule, billedToIt: 2 * joule),
                // Billing posted for work done before the first sample.
                account(.coalition(3), "Indexer", own: 500 * millijoule, billedToOthers: 1 * joule),
            ]
        )

        #expect(measured.map(\.name) == ["Editor", "Encoder"])
        #expect(zip(measured.map(\.watts), [0.3, 0.1]).allSatisfy { abs($0 - $1) < 0.000_001 })
    }

    @Test
    func processesOfOneAppAddUpAndAReusedPIDStartsOver() async {
        let measured = await measure(
            before: [
                account(.process(10, startedAt: 1), "Safari", own: 1 * joule),
                account(.process(11, startedAt: 1), "Safari", own: 1 * joule),
                account(.process(20, startedAt: 1), "Mail", own: 1 * joule),
                account(.process(30, startedAt: 1), "Notes", own: 1 * joule),
            ],
            after: [
                account(.process(10, startedAt: 1), "Safari", own: 2 * joule),
                account(.process(11, startedAt: 1), "Safari", own: 1 * joule + 500 * millijoule),
                // Mail quit, and a new process took its pid.
                account(.process(20, startedAt: 9), "Mail", own: 1 * joule + 200 * millijoule),
                // 5 mW: barely running.
                account(.process(30, startedAt: 1), "Notes", own: 1 * joule + 50 * millijoule),
            ]
        )

        #expect(measured.map(\.name) == ["Safari"])
        #expect(abs((measured.first?.watts ?? 0) - 0.15) < 0.000_001)
    }

    @Test
    func powerLensItselfIsLeftOutOfTheRanking() async {
        let measured = await measure(
            before: [
                account(.coalition(1), "PowerLens", own: 0),
                account(.coalition(2), "Test", own: 0),
            ],
            after: [
                // PowerLens and everything it launched are the busiest.
                account(.coalition(1), "PowerLens", own: 50 * joule),
                account(.coalition(2), "Test", own: 1 * joule),
            ],
            excluding: "/Applications/PowerLens.app"
        )

        #expect(measured.map(\.name) == ["Test"])
    }

    @Test
    func macOSAgentsAreLeftOutOfTheRanking() async {
        let coreServices = "/System/Library/CoreServices"
        let apps: [(name: String, directory: String, joules: UInt64)] = [
            // The busiest two only reacted to the popover opening.
            ("MenuBarAgent", coreServices, 9),
            ("KoreanIM", "/System/Library/Input Methods", 8),
            ("Finder", coreServices, 3),
            ("Archive Utility", "\(coreServices)/Applications", 2),
            ("Weather", "/System/Applications", 1),
        ]
        let measured = await measure(
            before: apps.enumerated().map { account(.coalition(UInt64($0)), $1.name, in: $1.directory, own: 0) },
            after: apps.enumerated().map {
                account(.coalition(UInt64($0)), $1.name, in: $1.directory, own: $1.joules * joule)
            }
        )

        #expect(measured.map(\.name) == ["Finder", "Archive Utility", "Weather"])
    }

    @Test(arguments: [
        ("/System/Library/CoreServices/WindowManager.app", true),
        ("/System/Library/PrivateFrameworks/IMCore.framework/imagent.app", true),
        ("/System/Library/CoreServices/Finder.app", false),
        ("/System/Library/CoreServices/Applications/Keychain Access.app", false),
        ("/System/Applications/Utilities/Activity Monitor.app", false),
        ("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app", false),
        ("/Applications/Google Chrome.app", false),
    ])
    func onlyBundlesUnderSystemLibraryCountAsMacOSAgents(path: String, isAgent: Bool) {
        #expect(ProcessEnergySampler.isSystemAgent(appPath: path) == isAgent)
    }

    @Test(arguments: [1.0, 3_600.0])
    func resetDiscardsCachedResultsAndStartsAFreshBaseline(pause: TimeInterval) async {
        let sequence = LockedAccountSequence()
        let sampler = ProcessEnergySampler(
            minimumSampleInterval: 10,
            accountsProvider: sequence.next
        )
        _ = await sampler.sample(now: start)
        let beforePause = await sampler.sample(now: start.addingTimeInterval(10))
        #expect(beforePause.count == 1)

        await sampler.reset()
        await sampler.reset()
        #expect(sequence.callCount == 2)

        let resumedAt = start.addingTimeInterval(10 + pause)
        let baseline = await sampler.sample(now: resumedAt)
        let cached = await sampler.sample(now: resumedAt.addingTimeInterval(1))
        #expect(baseline.isEmpty)
        #expect(cached.isEmpty)
        #expect(sequence.callCount == 3)

        // After a reset the first list again needs only the short window.
        let measured = await sampler.sample(now: resumedAt.addingTimeInterval(3))
        #expect(sequence.callCount == 4)
        #expect(measured.count == 1)
        #expect(abs((measured.first?.watts ?? 0) - 1.0 / 3) < 0.000_001)
    }

    @Test(arguments: [
        (
            "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)",
            "/Applications/Google Chrome.app" as String?
        ),
        ("/Applications/카카오톡.app/Contents/MacOS/KakaoTalk", "/Applications/카카오톡.app"),
        ("/Volumes/Old.app.backup/Tool.app/Contents/MacOS/Tool", "/Volumes/Old.app.backup/Tool.app"),
        ("/Applications/Tool.appx/Contents/MacOS/Tool", nil),
        ("/bin/zsh", nil),
        // Chrome runs its main process from a code-signing clone. It is not
        // an app process, so it cannot rename Chrome's coalition.
        (
            "/private/var/folders/ab/cdefgh/X/com.google.Chrome.code_sign_clone/code_sign_clone.Ab12Cd/Google Chrome.app.bundle/Contents/MacOS/Google Chrome",
            nil
        ),
    ])
    func processPathsBelongToTheirOutermostApp(path: String, app: String?) {
        #expect(path.withCString { ProcessEnergyAccounts.outermostAppBundle(inPath: $0) } == app)
    }

    @Test
    func aCoalitionIsShownUnderItsEarliestAppProcess() {
        let terminal = "/System/Applications/Utilities/Terminal.app"
        let xcode = "/Applications/Xcode.app"
        let startedAt: [pid_t: UInt64] = [10: 100, 20: 200, 30: .max]
        func leadingAppPath(_ members: [(pid: pid_t, appPath: String)]) -> String? {
            ProcessEnergyAccounts.leadingAppPath(members) { startedAt[$0] ?? .max }
        }

        // A terminal that ran a tool from inside Xcode keeps its name, in
        // whatever order the processes are listed.
        #expect(leadingAppPath([(10, terminal), (20, xcode)]) == terminal)
        #expect(leadingAppPath([(20, xcode), (10, terminal)]) == terminal)
        // A process whose start time cannot be read sorts last.
        #expect(leadingAppPath([(30, terminal), (20, xcode)]) == xcode)
        #expect(leadingAppPath([]) == nil)
    }

    @Test
    func oneAppNamesItsCoalitionWithoutReadingStartTimes() {
        // Chrome's helpers and crash handler, without its main process.
        let chrome = "/Applications/Google Chrome.app"
        var startTimeReads = 0
        let appPath = ProcessEnergyAccounts.leadingAppPath([(1, chrome), (2, chrome), (3, chrome)]) { _ in
            startTimeReads += 1
            return 0
        }

        #expect(appPath == chrome)
        #expect(startTimeReads == 0)
    }

    // MARK: - Coalition usage

    @Test
    func coalitionUsageReadsTheEnergyWords() throws {
        // macOS 27 writes 50 words. Each holds its position plus 1,000, so
        // a word read from the wrong place shows.
        var words = coalitionWords(written: 50) { 1_000 + UInt64($0) }
        words[CoalitionResourceUsage.qosClassCountWord] = CoalitionResourceUsage.qosClassCount

        let usage = try #require(CoalitionResourceUsage(words: words))

        #expect(usage.cpuEnergy == 1_011)
        #expect(usage.physicalFootprint == 1_040)
        #expect(usage.energy == ProcessEnergyAccount.Energy(
            own: 1_011 + 1_041 + 1_039,
            billedToIt: 1_020 + 1_042,
            billedToOthers: 1_021 + 1_043
        ))
    }

    @Test(arguments: [43, 44])
    func aShorterCoalitionStructIsNotTrusted(writtenWords: Int) {
        var words = coalitionWords(written: writtenWords) { _ in 0 }
        words[CoalitionResourceUsage.qosClassCountWord] = CoalitionResourceUsage.qosClassCount

        #expect((CoalitionResourceUsage(words: words) != nil) == (writtenWords == 44))
    }

    @Test(arguments: [0, 6, 8, 1_023] as [UInt64])
    func aStructWithADifferentQoSClassCountIsNotTrusted(count: UInt64) {
        // The words after the per-QoS array sit elsewhere, or another word
        // has moved to where the count was.
        var words = coalitionWords(written: 50) { 1_000 + UInt64($0) }
        words[CoalitionResourceUsage.qosClassCountWord] = count

        #expect(CoalitionResourceUsage(words: words) == nil)
    }

    @Test
    func coalitionTotalsMustContainTheProcessThatReadThem() throws {
        var member = rusage_info_v6()
        member.ri_user_time = 474_648
        member.ri_energy_nj = 5_000
        member.ri_phys_footprint = 80_000_000

        func usage(cpuEnergy: UInt64, footprint: UInt64) throws -> CoalitionResourceUsage {
            var words = coalitionWords(written: CoalitionResourceUsage.requiredWords) { _ in 0 }
            words[CoalitionResourceUsage.qosClassCountWord] = CoalitionResourceUsage.qosClassCount
            // cpu_time, as read for a probe app alone in its coalition: less
            // than the 474,648 the process itself reported just before.
            words[3] = 265_104
            words[CoalitionResourceUsage.cpuEnergyWord] = cpuEnergy
            words[CoalitionResourceUsage.physicalFootprintWord] = footprint
            return try #require(CoalitionResourceUsage(words: words))
        }

        // An app alone in its coalition: the totals are its own.
        #expect(try usage(cpuEnergy: 5_000, footprint: 80_000_000).canContain(member: member))
        // Other members add to every total, and the process's memory can
        // shrink a little between the two reads.
        #expect(try usage(cpuEnergy: 70_000, footprint: 60_000_000).canContain(member: member))
        // Words that moved hold counters that cannot cover the process alone.
        #expect(try !usage(cpuEnergy: 4_999, footprint: 80_000_000).canContain(member: member))
        #expect(try !usage(cpuEnergy: 5_000, footprint: 0).canContain(member: member))
    }

    // MARK: - This Mac

    @Test
    func coalitionLayoutMatchesThisMacOS() {
        #expect(ProcessEnergyAccounts.coalitionsAreUsable)
    }

    /// Whether this Mac attributes energy to processes at all. Virtual
    /// machines may report none.
    private static var hostReportsEnergy: Bool {
        (ProcessEnergyAccounts.rusage(pid: getpid())?.ri_energy_nj ?? 0) > 0
    }

    @Test(.enabled(if: hostReportsEnergy))
    func workInThisProcessShowsUpInItsCoalition() throws {
        let pid = getpid()

        // Each outer read brackets the inner ones, so it must cover them.
        let coalitionBefore = try #require(ProcessEnergyAccounts.coalitionUsage(of: pid))
        let cpuStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        let before = try #require(ProcessEnergyAccounts.rusage(pid: pid))

        let threadStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var value = 1.0
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadStart < 300_000_000 {
            value += sin(value)
        }

        let after = try #require(ProcessEnergyAccounts.rusage(pid: pid))
        let cpuEnd = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        let coalitionAfter = try #require(ProcessEnergyAccounts.coalitionUsage(of: pid))

        let processEnergy = after.ri_energy_nj - before.ri_energy_nj
        // Tests run in parallel in this process, so compare energy with the
        // CPU time it came from: a busy core draws from a fraction of a watt
        // (efficiency core) to several watts (performance core). Energy read
        // in the wrong unit would land a thousandfold away.
        let wattsPerBusyCore = Double(processEnergy) / Double(cpuEnd - cpuStart)
        #expect((0.05...20).contains(wattsPerBusyCore), "\(wattsPerBusyCore) W per busy core, value \(value)")
        #expect(coalitionAfter.cpuEnergy - coalitionBefore.cpuEnergy >= processEnergy)
    }

    // MARK: - Helpers

    private let joule: UInt64 = 1_000_000_000
    private let millijoule: UInt64 = 1_000_000

    /// Samples `before`, then `after` ten seconds later.
    private func measure(
        before: [ProcessEnergyAccount],
        after: [ProcessEnergyAccount],
        excluding excludedAppPath: String? = nil
    ) async -> [AppEnergyUsage] {
        let snapshots = LockedSnapshots([before, after])
        let sampler = ProcessEnergySampler(
            minimumSampleInterval: 10,
            excludedAppPath: excludedAppPath,
            accountsProvider: snapshots.next
        )
        _ = await sampler.sample(now: start)
        return await sampler.sample(now: start.addingTimeInterval(10))
    }

    /// A buffer as the kernel leaves it after writing `written` words.
    private func coalitionWords(written: Int, value: (Int) -> UInt64) -> [UInt64] {
        var words = [UInt64](repeating: CoalitionResourceUsage.unfilled, count: CoalitionResourceUsage.bufferWords)
        for index in 0..<written {
            words[index] = value(index)
        }
        return words
    }

    private func account(
        _ key: ProcessEnergyAccount.Key,
        _ app: String,
        in directory: String = "/Applications",
        own: UInt64,
        billedToIt: UInt64 = 0,
        billedToOthers: UInt64 = 0
    ) -> ProcessEnergyAccount {
        ProcessEnergyAccount(
            key: key,
            appPath: "\(directory)/\(app).app",
            energy: .init(own: own, billedToIt: billedToIt, billedToOthers: billedToOthers)
        )
    }
}

private final class LockedSnapshots: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: [[ProcessEnergyAccount]]

    init(_ snapshots: [[ProcessEnergyAccount]]) {
        remaining = snapshots
    }

    func next() -> [ProcessEnergyAccount] {
        lock.lock()
        defer { lock.unlock() }
        return remaining.isEmpty ? [] : remaining.removeFirst()
    }
}

private final class LockedAccountSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    /// One app that has used another joule at each call.
    func next() -> [ProcessEnergyAccount] {
        lock.lock()
        defer { lock.unlock() }

        calls += 1
        return [
            ProcessEnergyAccount(
                key: .coalition(42),
                appPath: "/Applications/Test.app",
                energy: .init(own: UInt64(calls) * 1_000_000_000, billedToIt: 0, billedToOthers: 0)
            )
        ]
    }
}
