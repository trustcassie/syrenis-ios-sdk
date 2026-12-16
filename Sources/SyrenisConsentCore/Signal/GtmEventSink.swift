import Foundation

/// Fires the container's authored Google Tag Manager events on every recorded decision.
///
/// A no-op unless the container carries a `consentSignals` block naming `googleTagManager` in its
/// `signalingMethods`; the trigger evaluation and per-session deduplication live in `GtmEventFirer`.
///
/// **Auto-priming.** Stored consent is captured at construction, not on the first decision, because
/// by the time a sink runs the new decision has already been persisted - reading then would read
/// the new state back and prime the baseline to it, defeating the point. Priming from the state
/// captured beforehand means the first decision of a session fires events only for what actually
/// changed, not for every category the user consented to in an earlier session.
public final class GtmEventSink: ConsentSink, @unchecked Sendable {

    private let firer: GtmEventFirer
    private let storedConsentAtInit: [String: Bool]
    private var primed = false
    private let lock = NSLock()

    /// The events fired by the most recent decision. Exposed for the sample app's inspector and for
    /// assertions; not part of the signalling contract.
    public private(set) var lastFiredEvents: [String] = []

    /// Test/host seam: no auto-priming, so a test controls the baseline explicitly.
    public init(firer: GtmEventFirer) {
        self.firer = firer
        self.storedConsentAtInit = [:]
    }

    /// Production initialiser: Firebase-backed emitter, primed from whatever the store already holds.
    public init(store: ConsentStore = UserDefaultsConsentStore()) {
        self.firer = GtmEventFirer(emitter: FirebaseGtmEventEmitter())
        self.storedConsentAtInit = store.getConsent()?.decisions ?? [:]
    }

    /// A supplied firer WITH priming from the store. Needed by `SyrenisConsent.client`, which lets a
    /// host substitute the emitter (to observe fired events, or to route them somewhere other than
    /// Firebase) without losing the auto-priming that stops a fresh session re-announcing consent
    /// the user gave weeks ago.
    public init(firer: GtmEventFirer, store: ConsentStore) {
        self.firer = firer
        self.storedConsentAtInit = store.getConsent()?.decisions ?? [:]
    }

    public func onConsent(decisions: [String: Bool], container: MobileConsentContainer) async throws {
        guard let config = container.consentSignals else { return }

        // NSLock cannot be taken across an await, so every critical section here is a synchronous
        // helper. Nothing in this method actually suspends today, but the protocol is async and a
        // future emitter that awaits must not turn this into a Swift 6 error.
        if let baseline = claimPriming() {
            firer.primeDedupeState(config: config, decisions: baseline, container: container)
        }
        record(firer.fireEvents(config: config, decisions: decisions, container: container))
    }

    /// Claims the one-shot priming slot, returning the baseline to prime from, or nil if priming has
    /// already happened or there is no stored state to prime from.
    private func claimPriming() -> [String: Bool]? {
        lock.lock(); defer { lock.unlock() }
        guard !primed, !storedConsentAtInit.isEmpty else { return nil }
        primed = true
        return storedConsentAtInit
    }

    private func record(_ fired: [String]) {
        lock.lock(); defer { lock.unlock() }
        lastFiredEvents = fired
    }

    /// Clears the dedupe baseline so `opt_in` / `opt_out` can fire again.
    public func clearDedupeState() {
        firer.clearDedupeState()
    }

    /// Primes the baseline from a caller-supplied stored state, for a host that loads its container
    /// after constructing the sink. Ignored once priming has happened, so it cannot silently
    /// overwrite a baseline the first decision already established.
    public func primeWithStoredState(decisions: [String: Bool], container: MobileConsentContainer) {
        guard let config = container.consentSignals, !decisions.isEmpty else { return }
        lock.lock()
        let shouldPrime = !primed
        if shouldPrime { primed = true }
        lock.unlock()
        guard shouldPrime else { return }
        firer.primeDedupeState(config: config, decisions: decisions, container: container)
    }
}
