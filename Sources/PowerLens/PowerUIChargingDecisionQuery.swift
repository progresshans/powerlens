import Foundation
import ObjectiveC

/// The client belongs to PowerUISmartChargeSessionCache. All three calls
/// run under its lock and autorelease pool. No charging controls are used.
enum PowerUIChargingDecisionQuery {
    private typealias DecisionQuery = @convention(c) (
        AnyObject, Selector, UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt>,
        UnsafeMutablePointer<Bool>, AutoreleasingUnsafeMutablePointer<NSError?>?
    ) -> Bool
    private typealias NameQuery = @convention(c) (AnyClass, Selector, UInt) -> Unmanaged<AnyObject>?
    private typealias DeadlineQuery = @convention(c) (
        AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?
    ) -> Unmanaged<AnyObject>?

    static func stateNameReader(on utilities: AnyClass) throws -> (UInt) -> String? {
        let contract = PowerUIRuntime.stateNameContract
        let method = try ObjectiveCMethodInspector.queryMethod(on: utilities, contract: contract)
        let lookup = unsafeBitCast(method_getImplementation(method), to: NameQuery.self)
        return { code in
            lookup(utilities, contract.selector, code)?.takeUnretainedValue() as? String
        }
    }

    static func read(
        from client: NSObject,
        utilities: AnyClass? = NSClassFromString(PowerUIRuntime.utilityClassName)
    ) throws -> ChargingDecision? {
        let query = PowerUIRuntime.decisionContract
        let name = PowerUIRuntime.stateNameContract
        guard let clientClass = object_getClass(client) else {
            throw PowerUIQueryError.unsupported(selector: query.selectorName)
        }
        guard let utilities else {
            throw PowerUIQueryError.unsupported(selector: name.selectorName)
        }

        let readState = try ObjectiveCMethodInspector.queryMethod(on: clientClass, contract: query)
        let readName = try stateNameReader(on: utilities)
        let getState = unsafeBitCast(method_getImplementation(readState), to: DecisionQuery.self)

        var stateID = UInt.max
        var limit = UInt.max
        var overrideAllowed = false
        var error: NSError?
        let success = getState(client, query.selector, &stateID, &limit, &overrideAllowed, &error)
        if let error { throw PowerUIQueryError.operationFailed(selector: query.selectorName, error) }
        guard success, stateID != .max, let label = readName(stateID) else { return nil }

        let state = ChargingDecision.State(systemName: label)
        return ChargingDecision(
            state: state, limit: limit,
            estimatedCompletion: state.isOptimizedDelay ? deadline(client, on: clientClass) : nil
        )
    }

    /// This is a best-effort completion estimate, never a resumption time.
    /// A missing or incompatible estimate does not invalidate the decision.
    private static func deadline(_ client: NSObject, on clientClass: AnyClass) -> Date? {
        let contract = PowerUIRuntime.deadlineContract
        guard let method = try? ObjectiveCMethodInspector.queryMethod(on: clientClass, contract: contract)
        else { return nil }
        let getDate = unsafeBitCast(method_getImplementation(method), to: DeadlineQuery.self)
        var error: NSError?
        let date = getDate(client, contract.selector, &error)?.takeUnretainedValue() as? Date
        return error == nil ? date : nil
    }
}
