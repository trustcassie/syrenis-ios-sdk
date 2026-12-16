import Foundation

/// The result of the most recent attempt to apply signals to Firebase Analytics.
public enum FirebaseAutoApplyResult: Sendable {
    /// Firebase was found and `setConsent:` was called successfully.
    case applied
    /// Firebase could not be reached (class or selector absent) or the adapter has never been
    /// enabled. `reason` carries a human-readable explanation for the inspector.
    case notApplied(reason: String)
    /// `enable()` has never been called on this instance.
    case neverEnabled
}

/// Opt-in adapter that automatically applies the SDK's computed Google Consent Mode v2 signals
/// to Firebase Analytics on every consent change.
///
/// **No Firebase dependency.** The adapter reaches Firebase through ObjC-runtime lookup
/// (`NSClassFromString` / `NSSelectorFromString`) so the SDK carries no Firebase import.
/// The raw string constants used below ("ad_storage", "analytics_storage", "ad_user_data",
/// "ad_personalization", "granted", "denied") are Firebase's documented Consent Mode v2
/// constants.
///
/// Usage:
/// ```swift
/// let firebaseAdapter = FirebaseConsentModeAutoApply()
/// // Enable once at startup, passing the current stored decisions.
/// firebaseAdapter.enable(currentDecisions: currentDecisions)
/// // disable() removes the listener; safe to call even if never enabled.
/// // firebaseAdapter.disable()
/// ```
///
/// Missing Firebase (class or selector absent) → `lastResult` becomes `.notApplied(reason:)`.
/// Consent enforcement is never gated on this adapter; its absence is always a no-op.
public final class FirebaseConsentModeAutoApply: @unchecked Sendable {

    // MARK: - Public state

    /// The result of the most recent apply attempt, or `.neverEnabled` before `enable()` is called.
    ///
    /// `lastResult` is written on the ConsentEvents listener thread and read from @MainActor callers,
    /// so access is guarded by an `os_unfair_lock`.  That is what makes `@unchecked Sendable` on this
    /// class actually justified - not a bare `private(set) var`.
    public var lastResult: FirebaseAutoApplyResult {
        get {
            _lock.withLock { _lastResult }
        }
    }

    /// Backing store for `lastResult`; always accessed under `_lock`.
    private var _lastResult: FirebaseAutoApplyResult = .neverEnabled

    /// Protects `_lastResult` from concurrent reads/writes across isolation domains.
    private let _lock = NSLock()

    // MARK: - Internals

    /// The reflective forwarder. Constructed from the injected class lookup so tests can probe the
    /// not-applied paths; all Firebase reflection lives in the applier, not here.
    private let applier: FirebaseConsentModeApplier

    /// The listener token returned by `ConsentEvents.addConsentListener`; kept so `disable()`
    /// can remove it cleanly.
    private var listenerToken: ConsentListenerToken?

    // MARK: - Init

    public init(classLookup: @escaping @Sendable (String) -> AnyClass? = { NSClassFromString($0) }) {
        self.applier = FirebaseConsentModeApplier(classLookup: classLookup)
    }

    // MARK: - Public API

    /// Enable from the persisted consent state - the cross-platform parity shape of Android's
    /// `enable(context)`. Reads the stored decision map (empty when
    /// no decision exists yet; the listener still re-applies on the first decision).
    public func enable(store: ConsentStore = UserDefaultsConsentStore()) {
        enable(currentDecisions: store.getConsent()?.decisions ?? [:])
    }

    /// Enable the adapter. Applies signals immediately from `currentDecisions`, then subscribes
    /// to `ConsentEvents` so every subsequent consent change re-applies automatically.
    /// Safe to call multiple times (each call re-registers and re-applies from scratch).
    public func enable(currentDecisions: [String: Bool]) {
        // Remove any previously registered listener before re-registering.
        if let token = listenerToken {
            ConsentEvents.removeListener(token)
            listenerToken = nil
        }

        // Apply immediately from the current decisions.
        applySignals(from: currentDecisions)

        // Register for future consent changes.
        let token = ConsentEvents.addConsentListener { [weak self] decisions in
            self?.applySignals(from: decisions)
        }
        listenerToken = token
    }

    /// Disable the adapter. Removes the consent listener; `lastResult` is unchanged.
    /// Safe to call even if `enable()` was never called.
    public func disable() {
        if let token = listenerToken {
            ConsentEvents.removeListener(token)
            listenerToken = nil
        }
    }

    // MARK: - Private

    /// Resolve the four Firebase Consent Mode signals from `decisions` and forward them, recording
    /// the outcome in `lastResult`.
    ///
    /// Uses the HARDCODED `ConsentSignalMapper.map`, not the container-authored mapping, because a
    /// `ConsentEvents` listener receives only a decisions map - there is no container to read
    /// `consentSignals` from. Container-aware mapping is `GoogleConsentModeSink`'s job. A host that
    /// wires both gets two writers for the same four keys; see the ordering note in
    /// `ConsentClient.recordDecision`.
    private func applySignals(from decisions: [String: Bool]) {
        let signals = ConsentSignalMapper.map(decisions)
        switch applier.applyWithResult(signals.asMap()) {
        case .applied:
            _lock.withLock { _lastResult = .applied }
        case .notApplied(let reason):
            _lock.withLock { _lastResult = .notApplied(reason: reason) }
        }
    }
}
