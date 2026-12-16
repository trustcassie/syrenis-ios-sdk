import Foundation

/// Invoked after a consent decision is persisted, so signal and enforcement layers can react
/// without the host having to call them.
///
/// **Why these are `async throws` where Kotlin's are neither.** The Kotlin sink is synchronous and
/// blocks the caller, which is legal there because `recordDecision` is documented as off-main-thread
/// and does its own blocking I/O. Swift cannot block inside an actor, and the GPP sink genuinely
/// needs to `await` an encode call. Making the protocol `async` keeps the Kotlin *semantics* -
/// sinks run in order, after persist, before the receipt is submitted - while using the mechanism
/// Swift actually has. `throws` replaces Kotlin's `runCatching`: a sink may fail loudly and
/// `ConsentClient` absorbs it, rather than every sink having to remember to swallow.
///
/// A sink must not assume it is the only one, must not assume it succeeded, and must not throw
/// anything the client is expected to act on. Failures are logged and dropped.
public protocol ConsentSink: Sendable {
    func onConsent(decisions: [String: Bool], container: MobileConsentContainer) async throws
}

/// A `ConsentSink` that needs the whole resolved config rather than just the container - the GPP
/// sink, for instance, needs `gppEncodeUrl` and `mspa`, neither of which live on the container.
/// `ConsentClient` detects this refinement and calls the config-aware overload instead.
///
/// This is a separate protocol rather than a second method on `ConsentSink` for the same reason as
/// Kotlin: it keeps the published `ConsentSink` surface unchanged for existing implementers.
public protocol ConfigAwareConsentSink: ConsentSink {
    func onConsent(decisions: [String: Bool], config: MobileConfigResponseV1) async throws
}

extension ConfigAwareConsentSink {
    /// A config-aware sink never has the container-only overload called on it by `ConsentClient`.
    /// Defaulted so implementers are not forced to write an unreachable stub, which is what the
    /// Kotlin version has to do.
    public func onConsent(decisions: [String: Bool], container: MobileConsentContainer) async throws {}
}
