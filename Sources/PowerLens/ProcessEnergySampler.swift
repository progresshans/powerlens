import Foundation
import OSLog

/// A single app's recent energy use, for "Using Significant Energy": the
/// average power, in watts, of the CPU, GPU and Neural Engine energy macOS
/// attributed to the app and the processes working for it over the last
/// interval. The display, radios and storage are not included; macOS does
/// not divide them among apps.
struct AppEnergyUsage: Identifiable, Equatable, Sendable {
    let appPath: String
    let name: String
    let watts: Double

    var id: String { appPath }
}

protocol ProcessEnergySampling: Sendable {
    func sample(now: Date) async -> [AppEnergyUsage]
    func reset() async
}

extension ProcessEnergySampling {
    func reset() async {}
}

/// Ranks apps by the energy macOS attributes to them. Each sample reads the
/// running totals from `ProcessEnergyAccounts` and compares them with the
/// previous sample's. PowerLens itself, helpers inside its bundle included,
/// is left out, and so are macOS's own background agents.
actor ProcessEnergySampler: ProcessEnergySampling {
    private static let performanceLog = OSLog(
        subsystem: "com.progresshans.powerlens",
        category: "ProcessEnergy"
    )

    private let minimumSampleInterval: TimeInterval
    /// How soon the first list may follow a fresh baseline. Opening the
    /// popover or the Dashboard starts one, and the store refreshes every
    /// 3 seconds while either is open, so a short first window lets a glance
    /// show the list. Later lists cover `minimumSampleInterval`.
    private let firstSampleInterval: TimeInterval
    private let limit: Int
    /// Apps below this average power are left out, so a Mac at rest does not
    /// name apps that are barely running as its biggest users.
    private let minimumWatts: Double
    /// PowerLens's own bundle. Sampling runs only while the popover or the
    /// Dashboard is open, and PowerLens works harder while they are, so
    /// ranking it would mostly measure the act of looking.
    private let excludedAppPath: String?
    private let accountsProvider: @Sendable () -> [ProcessEnergyAccount]

    private var previous: [ProcessEnergyAccount.Key: ProcessEnergyAccount.Energy] = [:]
    private var previousSampleTime: Date?
    private var lastResult: [AppEnergyUsage] = []
    /// Whether a list has been measured since the last baseline.
    private var hasMeasured = false

    init(
        minimumSampleInterval: TimeInterval = 10,
        firstSampleInterval: TimeInterval = 2,
        limit: Int = 3,
        minimumWatts: Double = 0.01
    ) {
        self.minimumSampleInterval = minimumSampleInterval
        self.firstSampleInterval = min(firstSampleInterval, minimumSampleInterval)
        self.limit = limit
        self.minimumWatts = minimumWatts
        self.excludedAppPath = Self.ownBundlePath
        self.accountsProvider = ProcessEnergyAccounts.capture
    }

    init(
        minimumSampleInterval: TimeInterval,
        firstSampleInterval: TimeInterval = 2,
        limit: Int = 3,
        minimumWatts: Double = 0.01,
        excludedAppPath: String? = nil,
        accountsProvider: @escaping @Sendable () -> [ProcessEnergyAccount]
    ) {
        self.minimumSampleInterval = minimumSampleInterval
        self.firstSampleInterval = min(firstSampleInterval, minimumSampleInterval)
        self.limit = limit
        self.minimumWatts = minimumWatts
        self.excludedAppPath = excludedAppPath
        self.accountsProvider = accountsProvider
    }

    /// This app's bundle as `proc_pidpath` reports it, or nil when it does not
    /// run from a bundle (under `swift run`, for example).
    private static let ownBundlePath: String? = {
        let url = Bundle.main.bundleURL.resolvingSymlinksInPath()
        return url.pathExtension == "app" ? url.path : nil
    }()

    /// Discards the previous observation without reading anything. A resumed
    /// sample establishes a fresh baseline instead of averaging across a pause.
    func reset() async {
        previous.removeAll(keepingCapacity: true)
        previousSampleTime = nil
        lastResult = []
        hasMeasured = false
    }

    func sample(now: Date = .now) async -> [AppEnergyUsage] {
        if let previousSampleTime {
            let elapsed = now.timeIntervalSince(previousSampleTime)
            let interval = hasMeasured ? minimumSampleInterval : firstSampleInterval
            if elapsed >= 0, elapsed < interval {
                return lastResult
            }
        }

        let signpostID = OSSignpostID(log: Self.performanceLog)
        os_signpost(
            .begin,
            log: Self.performanceLog,
            name: "Process Energy Sample",
            signpostID: signpostID
        )
        defer {
            os_signpost(
                .end,
                log: Self.performanceLog,
                name: "Process Energy Sample",
                signpostID: signpostID
            )
        }

        let accounts = accountsProvider()
        let wallSeconds = previousSampleTime.map { now.timeIntervalSince($0) } ?? 0

        var current: [ProcessEnergyAccount.Key: ProcessEnergyAccount.Energy] = [:]
        current.reserveCapacity(accounts.count)
        var nanojoulesByApp: [String: Double] = [:]

        for account in accounts {
            current[account.key] = account.energy

            guard wallSeconds > 0,
                  let earlier = previous[account.key],
                  account.appPath != excludedAppPath,
                  !Self.isSystemAgent(appPath: account.appPath) else {
                continue
            }

            nanojoulesByApp[account.appPath, default: 0] += account.energy.attributed(since: earlier)
        }

        previous = current
        previousSampleTime = now

        guard wallSeconds > 0 else {
            lastResult = []
            hasMeasured = false
            return []
        }

        hasMeasured = true
        lastResult = nanojoulesByApp
            .map { path, nanojoules in
                AppEnergyUsage(
                    appPath: path,
                    name: Self.appName(fromBundlePath: path),
                    watts: nanojoules / 1_000_000_000 / wallSeconds
                )
            }
            .filter { $0.watts >= minimumWatts }
            .sorted { $0.watts > $1.watts }
            .prefix(limit)
            .map { $0 }
        return lastResult
    }

    /// Whether an app is one of macOS's own background agents, which live
    /// under /System/Library: the menu bar, the window manager, the Dock,
    /// Control Center and the like. They cannot be quit, and several of them
    /// work because the popover opened, so listing them would mostly measure
    /// the act of looking. Finder and the apps in CoreServices' Applications
    /// folder, such as Archive Utility, are apps people open and stay listed.
    static func isSystemAgent(appPath: String) -> Bool {
        appPath.hasPrefix("/System/Library/")
            && appPath != "/System/Library/CoreServices/Finder.app"
            && !appPath.hasPrefix("/System/Library/CoreServices/Applications/")
    }

    private static func appName(fromBundlePath path: String) -> String {
        let component = (path as NSString).lastPathComponent
        if component.hasSuffix(".app") {
            return String(component.dropLast(4))
        }
        return component
    }
}
