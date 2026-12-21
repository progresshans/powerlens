import Darwin
import Foundation
import Testing
@testable import PowerLens

struct ChargingDecisionReaderTests {
    /// A bounded compatibility check on the CI host. No battery or user
    /// session is needed for the formatter. The app only asks for the one
    /// state returned by PowerUI, never this range.
    @Test
    func hostChargingNamesHaveReviewedMappingsWhenAvailable() throws {
        guard let framework = dlopen(PowerUIRuntime.frameworkPath, RTLD_LAZY | RTLD_LOCAL) else { return }
        defer { dlclose(framework) }
        guard let utility = NSClassFromString(PowerUIRuntime.utilityClassName),
              case .compatible = ObjectiveCMethodInspector.inspect(
                  on: utility, contract: PowerUIRuntime.stateNameContract
              ) else { return }
        let name = try PowerUIChargingDecisionQuery.stateNameReader(on: utility)
        for raw: UInt in 0...255 {
            guard let value = name(raw), !value.isEmpty, value != "Unknown",
                  value != "Unknown(\(raw))" else { continue }
            #expect(ChargingDecision.State(systemName: value) != .unknown, "Review the PowerUI name for code \(raw)")
        }
    }

    @Test
    func looksUpTheNameInsteadOfAssumingANumber() throws {
        let client = DecisionClient()
        let reading = try #require(try PowerUIChargingDecisionQuery.read(from: client, utilities: StateNames.self))
        #expect(reading.state == .optimized(.paused))
        #expect(reading.optimizedLimit == nil)
        #expect(PowerUIChargingDecisionQuery.deadline(client) == client.completion)
        client.code = 6 // deliberately maps to a different name on this OS double
        let limit = try #require(try PowerUIChargingDecisionQuery.read(from: client, utilities: StateNames.self))
        #expect(limit.state == .optimizedLimit(.discharging))
        #expect(limit.optimizedLimit == 85)
        #expect(client.deadlineReads == 1)
        client.code = 88
        let unknown = try #require(try PowerUIChargingDecisionQuery.read(from: client, utilities: StateNames.self))
        #expect(unknown.state == .unknown)
        #expect(unknown.optimizedLimit == nil)
        #expect(client.deadlineReads == 1)
    }

    @Test
    func absentOrUnsafeSelectorsAreNotCalled() throws {
        let client = DecisionClient()
        #expect(throws: PowerUIQueryError.self) {
            _ = try PowerUIChargingDecisionQuery.read(from: client, utilities: nil)
        }
        #expect(throws: PowerUIQueryError.self) {
            _ = try PowerUIChargingDecisionQuery.read(from: client, utilities: BadNames.self)
        }
        #expect(client.reads == 0)
        #expect(throws: PowerUIQueryError.self) {
            _ = try PowerUIChargingDecisionQuery.read(from: BadClient(), utilities: StateNames.self)
        }
    }

    @Test
    func estimatesAreOptionalAndOutArgumentsRequireSuccess() throws {
        let client = DecisionClient()
        client.failedDeadline = true
        let reading = try #require(try PowerUIChargingDecisionQuery.read(from: client, utilities: StateNames.self))
        #expect(PowerUIChargingDecisionQuery.deadline(client) == nil)
        #expect(reading.state == .optimized(.paused))
        client.code = .max
        #expect(try PowerUIChargingDecisionQuery.read(from: client, utilities: StateNames.self) == nil)
        client.code = 77
        client.success = false
        #expect(try PowerUIChargingDecisionQuery.read(from: client, utilities: StateNames.self) == nil)
        client.failedQuery = true
        #expect(throws: PowerUIQueryError.self) {
            _ = try PowerUIChargingDecisionQuery.read(from: client, utilities: StateNames.self)
        }
    }

    @Test
    func invalidOrStaleHintsDoNotCreateATargetOrTime() {
        let now = Date(timeIntervalSince1970: 1_775_000_000)
        for date in [now, now.addingTimeInterval(-1), .distantFuture, Date(timeIntervalSince1970: .nan)] {
            let sample = makeTelemetrySnapshot(timestamp: now).withChargingPolicyStatus(.optimizedCharging, estimatedCompletion: date)
            #expect(sample.estimatedChargeCompletion == nil)
        }
        for limit in [UInt(0), 100, 101, .max] {
            #expect(ChargingDecision(state: .optimizedLimit(.paused), limit: limit).optimizedLimit == nil)
        }
        #expect(ChargingDecision(state: .manualLimit(.paused), limit: 85).optimizedLimit == nil)
        #expect(ChargingDecision(state: .optimized(.paused), limit: 85).optimizedLimit == nil)
    }

    @Test
    func directDecisionAndConfiguredPolicyFailIndependently() {
        let client = PolicyClient()
        let onBattery = ChargingPolicyStatusResolver.resolve(using: client, includeDecision: false)
        #expect(onBattery.decision == nil && client.calls == 0)
        #expect(onBattery.status.targetPercent == 90)
        let active = ChargingPolicyStatusResolver.resolve(using: client)
        #expect(active.status.targetPercent == 90)
        #expect(active.decision?.state == .optimized(.discharging))
        client.failDecision = true
        let missing = ChargingPolicyStatusResolver.resolve(using: client)
        #expect(missing.decision == nil)
        #expect(missing.status == .manualLimit(targetPercent: 90, optimizedChargingEngaged: true))
        #expect(missing.diagnostic.classification == .optionalCapabilityMissing)
        client.failDecision = false
        client.failLimit = true
        let noLimit = ChargingPolicyStatusResolver.resolve(using: client)
        #expect(noLimit.decision?.state == .optimized(.discharging))
        #expect(noLimit.status == .unavailable)
        #expect(noLimit.diagnostic.classification == .transientFailure)
    }

    @Test
    func nameAndDeadlineAreIndependentCapabilities() {
        let client = PolicyClient()
        client.failDecision = true
        let unnamed = ChargingPolicyStatusResolver.resolve(using: client)
        #expect(unnamed.diagnostic.classification == .optionalCapabilityMissing)
        #expect(unnamed.decision == nil && unnamed.estimatedCompletion == client.completion)
        #expect(client.deadlineReads == 1)
        client.engaged = false
        let inactive = ChargingPolicyStatusResolver.resolve(using: client)
        #expect(inactive.estimatedCompletion == nil)
        client.failDecision = false
        client.engaged = true
        client.state = .notEngaged
        #expect(ChargingPolicyStatusResolver.resolve(using: client).estimatedCompletion == nil)
        client.state = .resuming
        #expect(ChargingPolicyStatusResolver.resolve(using: client).estimatedCompletion == nil)
        _ = ChargingPolicyStatusResolver.resolve(using: client, includeDecision: false)
        #expect(client.deadlineReads == 1)
    }

    @Test
    func liveDecisionNeverReachesHistoryOrExports() async throws {
        let time = Date(timeIntervalSince1970: 1_775_000_000)
        let snapshot = makeTelemetrySnapshot(timestamp: time).withChargingPolicyStatus(
            .manualLimit(targetPercent: 90, optimizedChargingEngaged: true),
            decision: .init(state: .optimized(.paused)), estimatedCompletion: time.addingTimeInterval(3600)
        )
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(databaseURL: directory.appendingPathComponent("history.sqlite3"))
        try await store.append(snapshot)
        let saved = try #require(try await store.loadRecent(since: time).first)
        #expect(saved.chargingDecision == nil && saved.chargingPolicyStatus == nil)
        #expect(saved.estimatedChargeCompletion == nil)
        for format in HistoryExportFormat.allCases {
            let data = try HistoryExporter.data(for: [snapshot], format: format)
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains("chargingDecision") && !text.contains("estimatedChargeCompletion"))
        }
        #expect(snapshot.chargingDecision != nil && snapshot.estimatedChargeCompletion != nil)
    }
}

private final class StateNames: NSObject {
    @objc(stringForSmartChargingUIState:)
    class func name(_ value: UInt) -> NSString {
        switch value {
        case 77: "PausedForOBC"
        case 6: "DischargingToOptimzedLimit"
        default: "UnexpectedNewState"
        }
    }
}

private final class BadNames: NSObject {
    @objc(stringForSmartChargingUIState:)
    class func name(_ value: Int32) -> NSString { fatalError("incompatible name query") }
}

private final class BadClient: NSObject {
    @objc(smartChargingUIState:chargeLimit:chargingOverrideAllowed:withError:)
    func query(_ state: Int, limit: Int, allowed: Bool, error: Int) -> Bool { fatalError("incompatible action query") }
}

private final class DecisionClient: NSObject {
    var success = true
    var code: UInt = 77
    var reads = 0
    var deadlineReads = 0
    var failedDeadline = false
    var failedQuery = false
    let completion = Date(timeIntervalSince1970: 1_775_000_000)

    @objc(smartChargingUIState:chargeLimit:chargingOverrideAllowed:withError:)
    func query(_ state: UnsafeMutablePointer<UInt>, limit: UnsafeMutablePointer<UInt>,
               allowed: UnsafeMutablePointer<Bool>, error: AutoreleasingUnsafeMutablePointer<NSError?>) -> Bool {
        reads += 1
        state.pointee = code
        limit.pointee = code == 6 ? 85 : 100
        if failedQuery { error.pointee = NSError(domain: "Test", code: 7) }
        return success
    }

    @objc(fullChargeDeadline:)
    func deadline(_ error: AutoreleasingUnsafeMutablePointer<NSError?>) -> NSDate? {
        deadlineReads += 1
        if failedDeadline { error.pointee = NSError(domain: "Test", code: 9) }
        return completion as NSDate
    }
}

private final class PolicyClient: PowerUISmartChargeQuerying {
    var failDecision = false
    var failLimit = false
    var calls = 0
    func isManualChargeLimitEnabled() throws -> Bool { true }
    func manualChargeLimit() throws -> Int {
        if failLimit { throw NSError(domain: "Test", code: 1) }
        return 90
    }
    var state: ChargingDecision.State = .optimized(.discharging)
    var engaged = true
    let completion = Date(timeIntervalSince1970: 1_775_003_600)
    var deadlineReads = 0
    func estimatedChargeCompletion() -> Date? {
        deadlineReads += 1
        return completion
    }
    func isOptimizedChargingEngaged() throws -> Bool { engaged }
    func chargingDecision() throws -> ChargingDecision? {
        calls += 1
        if failDecision { throw PowerUIQueryError.unsupported(selector: PowerUIRuntime.decisionContract.selectorName) }
        return ChargingDecision(state: state)
    }
}
