import Darwin
import Foundation
import OSLog

/// Running energy totals for one accounting unit, in nanojoules. A unit is a
/// resource coalition, the group macOS forms from an app and everything
/// launched for it: its helpers, the system services working for it, and
/// commands run in its terminal. Where coalitions cannot be read, a unit is a
/// single process.
struct ProcessEnergyAccount: Equatable, Sendable {
    enum Key: Hashable, Sendable {
        case coalition(UInt64)
        /// A process, told apart from a later one that reuses its pid by its
        /// start time.
        case process(pid_t, startedAt: UInt64)
    }

    struct Energy: Equatable, Sendable {
        /// CPU, GPU and Neural Engine energy the unit's own work used.
        var own: UInt64
        /// Energy other processes used working on the unit's behalf.
        var billedToIt: UInt64
        /// Energy the unit used working on others' behalf, part of `own`.
        var billedToOthers: UInt64

        /// The energy that belongs to the unit since `earlier`: its own work,
        /// less what it did for others, plus what others did for it. Billing
        /// can post after the work it moves, so an interval can come out
        /// below zero for a unit that mostly serves others; that counts as
        /// nothing.
        func attributed(since earlier: Energy) -> Double {
            func increase(_ now: UInt64, _ before: UInt64) -> Double {
                now >= before ? Double(now - before) : 0
            }
            let attributed = increase(own, earlier.own)
                + increase(billedToIt, earlier.billedToIt)
                - increase(billedToOthers, earlier.billedToOthers)
            return max(attributed, 0)
        }
    }

    let key: Key
    /// The `.app` bundle the unit is shown under.
    let appPath: String
    let energy: Energy
}

/// The kernel's running totals for one resource coalition: the fields
/// PowerLens uses from `struct coalition_resource_usage` (xnu,
/// osfmk/mach/coalition.h), read as 64-bit words.
struct CoalitionResourceUsage: Equatable, Sendable {
    /// Words offered to the kernel, more than its struct has held so far.
    /// The kernel copies only as many as its own struct has.
    static let bufferWords = 96
    /// Fills the buffer beforehand; the words still holding it after the
    /// call are the ones the kernel did not write.
    static let unfilled = UInt64.max

    static let cpuEnergyWord = 11 // energy
    static let energyBilledToMeWord = 20 // energy_billed_to_me
    static let energyBilledToOthersWord = 21 // energy_billed_to_others
    static let qosClassCountWord = 23 // cpu_time_eqos_len
    static let neuralEngineEnergyWord = 39 // ane_energy_nj
    static let physicalFootprintWord = 40 // phys_footprint, bytes
    static let gpuEnergyWord = 41 // gpu_energy_nj
    static let gpuEnergyBilledToMeWord = 42 // gpu_energy_nj_billed_to_me
    static let gpuEnergyBilledToOthersWord = 43 // gpu_energy_nj_billed_to_others
    /// A kernel that writes fewer words lays the struct out differently.
    static let requiredWords = gpuEnergyBilledToOthersWord + 1
    /// The kernel writes how many entries `cpu_time_eqos` has just before
    /// the array. The words after the array sit where this reads them only
    /// while it has this many, and a word that moved here would not hold
    /// this number.
    static let qosClassCount: UInt64 = 7

    /// CPU energy alone, which `proc_pid_rusage` also reports per process.
    let cpuEnergy: UInt64
    /// The coalition's live processes' footprints added together.
    let physicalFootprint: UInt64
    let energy: ProcessEnergyAccount.Energy

    init?(words: [UInt64]) {
        let written = (words.lastIndex { $0 != Self.unfilled } ?? -1) + 1
        guard written >= Self.requiredWords,
              words[Self.qosClassCountWord] == Self.qosClassCount else {
            return nil
        }

        cpuEnergy = words[Self.cpuEnergyWord]
        physicalFootprint = words[Self.physicalFootprintWord]
        energy = ProcessEnergyAccount.Energy(
            own: words[Self.cpuEnergyWord]
                &+ words[Self.gpuEnergyWord]
                &+ words[Self.neuralEngineEnergyWord],
            billedToIt: words[Self.energyBilledToMeWord] &+ words[Self.gpuEnergyBilledToMeWord],
            billedToOthers: words[Self.energyBilledToOthersWord] &+ words[Self.gpuEnergyBilledToOthersWord]
        )
    }

    /// Whether these totals can contain a member process's own public
    /// counters, read just before them. A struct that grew in the middle
    /// would move the fields this reads, and what lands in their place would
    /// rarely cover the member's CPU energy and memory at once. Memory can
    /// shrink between the two reads, so it gets half its size.
    ///
    /// CPU time is left out on purpose. The kernel keeps a coalition's in a
    /// ledger that trails the per-process counter by a few milliseconds, so
    /// an app alone in its coalition, as PowerLens is when launched normally,
    /// would never pass.
    func canContain(member usage: rusage_info_v6) -> Bool {
        cpuEnergy >= usage.ri_energy_nj
            && physicalFootprint >= usage.ri_phys_footprint / 2
    }
}

/// Reads every app's running energy totals.
///
/// macOS keeps CPU, GPU and Neural Engine energy for each resource coalition,
/// the grouping Activity Monitor uses. The two kernel interfaces that report
/// them are present in macOS but not in its SDK, so every read checks the
/// struct's shape, and the totals are checked once against this process's
/// own public counters. When a check fails or the interfaces are missing,
/// per-process CPU energy from `proc_pid_rusage` is read instead, grouped by
/// app bundle.
enum ProcessEnergyAccounts {
    static func capture() -> [ProcessEnergyAccount] {
        let pids = runningPIDs()
        if coalitionsAreUsable, let accounts = coalitionAccounts(pids: pids) {
            return accounts
        }
        return processAccounts(pids: pids)
    }

    private static let logger = Logger(
        subsystem: "com.progresshans.powerlens",
        category: "ProcessEnergy"
    )

    /// Whether coalition totals can be read and hold what their names say
    /// on this macOS.
    static let coalitionsAreUsable: Bool = {
        let pid = getpid()
        // Read this process first, so the coalition totals that include it
        // cannot be lower.
        guard let own = rusage(pid: pid),
              let coalition = resourceCoalition(of: pid),
              case .usage(let usage) = resourceUsage(of: coalition),
              usage.canContain(member: own) else {
            logger.notice("Coalition energy totals are not usable on this macOS; ranking apps by per-process CPU energy")
            return false
        }
        logger.info("Ranking apps by coalition energy")
        return true
    }()

    // MARK: - Coalitions

    private enum UsageReading {
        case usage(CoalitionResourceUsage)
        /// The coalition could not be read; it most likely ended.
        case unreadable
        /// The interface is missing or lays out its struct differently.
        case interfaceUnusable
    }

    /// `PROC_PIDCOALITIONINFO`, which fills `struct proc_pidcoalitioninfo`:
    /// the process's coalition ids by type, then three reserved words.
    private static let coalitionInfoFlavor: Int32 = 20

    private typealias ResourceUsageFunction = @convention(c) (
        UInt64, UnsafeMutableRawPointer?, Int
    ) -> Int32

    /// `int coalition_info_resource_usage(uint64_t cid, struct
    /// coalition_resource_usage *cru, size_t sz)` in libsystem_kernel.
    private static let resourceUsageFunction: ResourceUsageFunction? = {
        // RTLD_DEFAULT, which Swift does not import: search every loaded image.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "coalition_info_resource_usage") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ResourceUsageFunction.self)
    }()

    /// One account per coalition that has an app process, or nil when the
    /// coalition interface cannot be used.
    private static func coalitionAccounts(pids: [pid_t]) -> [ProcessEnergyAccount]? {
        var paths = AppPathReader()
        var members: [UInt64: [(pid: pid_t, appPath: String)]] = [:]
        for pid in pids {
            guard let appPath = paths.appBundlePath(pid: pid),
                  let coalition = resourceCoalition(of: pid) else {
                continue
            }
            members[coalition, default: []].append((pid, appPath))
        }

        var accounts: [ProcessEnergyAccount] = []
        accounts.reserveCapacity(members.count)
        for (coalition, appMembers) in members {
            switch resourceUsage(of: coalition) {
            case .usage(let usage):
                guard let appPath = leadingAppPath(appMembers, startTime: startTime(of:)) else {
                    continue
                }
                accounts.append(ProcessEnergyAccount(key: .coalition(coalition), appPath: appPath, energy: usage.energy))
            case .unreadable:
                continue
            case .interfaceUnusable:
                return nil
            }
        }

        // Every read failing means the interface is refused here.
        return accounts.isEmpty && !members.isEmpty ? nil : accounts
    }

    /// The app a coalition is shown under: the app of its earliest app
    /// process. A coalition forms when its first process launches and the
    /// rest join it later. Only app processes name it, so a terminal keeps
    /// its name when it runs another bundle's binary, and Google Chrome keeps
    /// its own although its main process runs from a code-signing clone
    /// outside any app.
    ///
    /// A coalition started by a process outside any app, such as a launch
    /// agent script driving headless Chrome, is shown under that app, and the
    /// script's own energy is counted with it. Naming only coalitions whose
    /// first process is an app would prevent that, but it would hide Chrome.
    static func leadingAppPath(
        _ members: [(pid: pid_t, appPath: String)],
        startTime: (pid_t) -> UInt64
    ) -> String? {
        guard let first = members.first else {
            return nil
        }
        guard members.contains(where: { $0.appPath != first.appPath }) else {
            return first.appPath
        }
        return members
            .map { (startedAt: startTime($0.pid), appPath: $0.appPath) }
            .min { $0.startedAt < $1.startedAt }?
            .appPath
    }

    static func coalitionUsage(of pid: pid_t) -> CoalitionResourceUsage? {
        guard let coalition = resourceCoalition(of: pid),
              case .usage(let usage) = resourceUsage(of: coalition) else {
            return nil
        }
        return usage
    }

    private static func resourceCoalition(of pid: pid_t) -> UInt64? {
        var info: (resource: UInt64, jetsam: UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0)
        let size = Int32(MemoryLayout.size(ofValue: info))
        let written = withUnsafeMutableBytes(of: &info) {
            proc_pidinfo(pid, coalitionInfoFlavor, 0, $0.baseAddress, size)
        }
        guard written == size, info.resource != 0 else {
            return nil
        }
        return info.resource
    }

    private static func resourceUsage(of coalition: UInt64) -> UsageReading {
        guard let resourceUsageFunction else {
            return .interfaceUnusable
        }
        var words = [UInt64](repeating: CoalitionResourceUsage.unfilled, count: CoalitionResourceUsage.bufferWords)
        let status = words.withUnsafeMutableBytes {
            resourceUsageFunction(coalition, $0.baseAddress, $0.count)
        }
        guard status == 0 else {
            return .unreadable
        }
        guard let usage = CoalitionResourceUsage(words: words) else {
            return .interfaceUnusable
        }
        return .usage(usage)
    }

    /// When the process started, in microseconds since 1970, or `.max` when
    /// it cannot be read, which sorts it last.
    private static func startTime(of pid: pid_t) -> UInt64 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            return .max
        }
        return info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
    }

    // MARK: - Processes

    /// One account per app process, with CPU energy only.
    private static func processAccounts(pids: [pid_t]) -> [ProcessEnergyAccount] {
        var paths = AppPathReader()
        return pids.compactMap { pid in
            guard let appPath = paths.appBundlePath(pid: pid), let usage = rusage(pid: pid) else {
                return nil
            }
            return ProcessEnergyAccount(
                key: .process(pid, startedAt: usage.ri_proc_start_abstime),
                appPath: appPath,
                energy: ProcessEnergyAccount.Energy(
                    own: usage.ri_energy_nj,
                    billedToIt: usage.ri_billed_energy,
                    billedToOthers: usage.ri_serviced_energy
                )
            )
        }
    }

    static func rusage(pid: pid_t) -> rusage_info_v6? {
        var usage = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return result == 0 ? usage : nil
    }

    // MARK: - Process list

    private static func runningPIDs() -> [pid_t] {
        let suggested = proc_listallpids(nil, 0)
        guard suggested > 0 else {
            return []
        }

        var pids = [pid_t](repeating: 0, count: Int(suggested) + 64)
        let returned = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard returned > 0 else {
            return []
        }

        return pids.filter { $0 > 0 }
    }

    /// Finds the `.app` bundle each process runs from. A read looks up every
    /// running process, so one path buffer serves them all, and only paths
    /// inside an app become strings.
    private struct AppPathReader {
        // PROC_PIDPATHINFO_MAXSIZE (4 * MAXPATHLEN) is a C macro that is not
        // imported into Swift, so its value is inlined here.
        private var buffer = [CChar](repeating: 0, count: 4096)

        mutating func appBundlePath(pid: pid_t) -> String? {
            buffer.withUnsafeMutableBufferPointer { bytes -> String? in
                guard let path = bytes.baseAddress,
                      proc_pidpath(pid, path, UInt32(bytes.count)) > 0 else {
                    return nil
                }
                return ProcessEnergyAccounts.outermostAppBundle(inPath: path)
            }
        }
    }

    /// The outermost `.app` bundle in a NUL-terminated path, or nil when the
    /// path is not inside one.
    static func outermostAppBundle(inPath path: UnsafePointer<CChar>) -> String? {
        // ASCII, so it never matches inside a multibyte UTF-8 character.
        guard let suffix = strstr(path, ".app/") else {
            return nil
        }
        let length = UnsafePointer(suffix) - path + ".app".utf8.count
        return String(decoding: UnsafeRawBufferPointer(start: UnsafeRawPointer(path), count: length), as: UTF8.self)
    }
}
