import Foundation

/// Fires a single Google Tag Manager event. Abstracted so the trigger logic is testable without
/// Firebase, and so a host on a different analytics stack can substitute its own.
public protocol GtmEventEmitter: Sendable {
    /// Returns true if the event was actually fired. False means no backend was available, which is
    /// not an error - a host without Firebase simply gets no events.
    func fireEvent(_ eventName: String) -> Bool
}

/// Default emitter: fires nothing.
public struct NoOpGtmEventEmitter: GtmEventEmitter {
    public init() {}
    public func fireEvent(_ eventName: String) -> Bool { false }
}

/// Firebase-backed emitter, resolved through the ObjC runtime so the SDK needs no Firebase import.
/// Uses `FIRAnalytics logEventWithName:parameters:` with nil parameters: a GTM trigger carries an
/// event name only, never consent values.
public struct FirebaseGtmEventEmitter: GtmEventEmitter {

    private let classLookup: @Sendable (String) -> AnyClass?

    public init(classLookup: @escaping @Sendable (String) -> AnyClass? = { NSClassFromString($0) }) {
        self.classLookup = classLookup
    }

    public func fireEvent(_ eventName: String) -> Bool {
        guard let firClass = classLookup("FIRAnalytics") else { return false }
        let selector = NSSelectorFromString("logEventWithName:parameters:")
        guard firClass.responds(to: selector),
              let classMethod = class_getClassMethod(firClass, selector) else { return false }

        // As in FirebaseConsentModeApplier: the ObjC IMP expects object pointers, so the parameters
        // dictionary is passed as an NSDictionary (nil here - GTM events carry no parameters).
        typealias LogEventFn = @convention(c) (AnyClass, Selector, NSString, NSDictionary?) -> Void
        let fn = unsafeBitCast(method_getImplementation(classMethod), to: LogEventFn.self)
        fn(firClass, selector, eventName as NSString, nil)
        return true
    }
}

/// Fires analytics events from the container's authored GTM triggers. Swift port of the Android
/// SDK's `GtmEventFirer`.
///
/// Trigger semantics:
///  - `always`  fires on every recorded decision, never deduplicated
///  - `opt_in`  fires when the vehicle transitions to granted
///  - `opt_out` fires when the vehicle transitions to denied
///  - blank, or any unrecognised value, fires nothing
///
/// **Deduplication.** `opt_in` / `opt_out` fire on a transition, not on a state, so the firer keeps
/// the last evaluated answer per (vehicle, trigger, event) and fires only on a false -> true edge.
/// Transitions back and forth re-fire, which is intended: granted -> denied -> granted fires
/// `opt_in` twice, because that is two separate opt-ins.
///
/// State is per-instance and per-session, matching Kotlin. It is not persisted: an event that fired
/// last week should fire again on a fresh launch if the user opts in again, and the alternative
/// (durable dedupe) would silently swallow real transitions after a reinstall.
public final class GtmEventFirer: @unchecked Sendable {

    public static let triggerAlways = "always"
    public static let triggerOptIn = "opt_in"
    public static let triggerOptOut = "opt_out"

    private let emitter: GtmEventEmitter
    /// Key: "vehicleId|trigger|eventName". Value: the last evaluated "should fire?" answer.
    /// Guarded by `lock`: read-modify-write must be atomic or a concurrent pair of decisions can
    /// both observe the pre-state and fire the same event twice.
    private var dedupe: [String: Bool] = [:]
    private let lock = NSLock()

    public init(emitter: GtmEventEmitter = NoOpGtmEventEmitter()) {
        self.emitter = emitter
    }

    /// Fires the events the current decisions call for, and returns the names actually fired.
    /// Empty when GTM is not among the container's `signalingMethods`, or nothing transitioned.
    public func fireEvents(
        config: MobileConsentSignalsConfig,
        decisions: [String: Bool],
        container: MobileConsentContainer
    ) -> [String] {
        guard config.signalingMethods.contains("googleTagManager") else { return [] }
        guard let triggers = config.triggers else { return [] }
        let idToKey = ConsentSignalMapper.vehicleKeyLookup(container)

        var fired: [String] = []
        // Sorted for determinism: the trigger map is a dictionary, and an unstable firing order
        // would make the returned list untestable and host-visible event order arbitrary.
        for vehicleId in triggers.keys.sorted() {
            guard let vehicleTriggers = triggers[vehicleId] else { continue }
            let decisionKey = idToKey[vehicleId] ?? vehicleId
            for trigger in vehicleTriggers.googleTagManager {
                guard shouldFire(vehicleId: vehicleId, trigger: trigger, state: decisions[decisionKey]) else {
                    continue
                }
                if emitter.fireEvent(trigger.value) { fired.append(trigger.value) }
            }
        }
        return fired
    }

    /// Establishes the dedupe baseline from already-stored consent WITHOUT firing anything.
    ///
    /// Without this, the first decision of a session re-fires `opt_in` for every category the user
    /// consented to weeks ago, because the firer would see no prior state and read it as a fresh
    /// transition.
    public func primeDedupeState(
        config: MobileConsentSignalsConfig,
        decisions: [String: Bool],
        container: MobileConsentContainer
    ) {
        guard config.signalingMethods.contains("googleTagManager") else { return }
        guard let triggers = config.triggers else { return }
        let idToKey = ConsentSignalMapper.vehicleKeyLookup(container)

        lock.lock(); defer { lock.unlock() }
        for (vehicleId, vehicleTriggers) in triggers {
            let decisionKey = idToKey[vehicleId] ?? vehicleId
            for trigger in vehicleTriggers.googleTagManager {
                let type = trigger.trigger
                guard !type.isEmpty, !trigger.value.isEmpty else { continue }
                guard type == Self.triggerOptIn || type == Self.triggerOptOut else { continue }
                dedupe["\(vehicleId)|\(type)|\(trigger.value)"] =
                    Self.matches(trigger: type, state: decisions[decisionKey])
            }
        }
    }

    /// Clears the dedupe baseline, so `opt_in` / `opt_out` can fire again.
    public func clearDedupeState() {
        lock.lock(); defer { lock.unlock() }
        dedupe.removeAll()
    }

    func shouldFire(vehicleId: String, trigger: MobileGoogleTagManagerTrigger, state: Bool?) -> Bool {
        let type = trigger.trigger
        guard !type.isEmpty, !trigger.value.isEmpty else { return false }
        if type == Self.triggerAlways { return true }
        guard type == Self.triggerOptIn || type == Self.triggerOptOut else { return false }

        let key = "\(vehicleId)|\(type)|\(trigger.value)"
        let shouldFireNow = Self.matches(trigger: type, state: state)
        lock.lock(); defer { lock.unlock() }
        let previous = dedupe[key] ?? false
        dedupe[key] = shouldFireNow
        return shouldFireNow && !previous
    }

    /// Whether a vehicle's state satisfies the trigger condition. A nil state counts as denied:
    /// an absent decision is not consent.
    static func matches(trigger: String, state: Bool?) -> Bool {
        let granted = state == true
        switch trigger {
        case triggerOptIn: return granted
        case triggerOptOut: return !granted
        default: return false
        }
    }
}
