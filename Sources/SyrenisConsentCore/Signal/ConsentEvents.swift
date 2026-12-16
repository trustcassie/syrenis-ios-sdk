import Foundation

/// Opaque registration token; keep it to remove the listener later.
public struct ConsentListenerToken: Hashable, Sendable {
    fileprivate let id = UUID()
    fileprivate init() {}
}

/// Which policy link the user tapped. The iOS mirror of Android's `PolicyLinkListener`, whose two
/// methods (`onImprintClick` / `onPrivacyPolicyClick`) collapse into one listener plus this case,
/// matching the closure-and-token shape the rest of this registry uses.
public enum PolicyLink: String, Sendable {
    case imprint
    case privacyPolicy
}

/// Host-facing consent change events - the iOS mirror of the Android ConsentGate /
/// IabConsentGate pair, with the same firing semantics:
///  - category listeners fire with the recorded decisions EVERY time a decision is recorded
///    (post-persist, regardless of submit outcome);
///  - IAB listeners fire with a fresh IabConsentSnapshot every time an IAB decision is
///    successfully encoded and written to the IABTCF_* surface (never on Queued/EncoderError).
///
/// The two listener types stay separate because the consent shapes differ (decisions map vs
/// typed snapshot), matching the Android design. Each event is also mirrored to
/// NotificationCenter (consentUpdatedNotification / iabConsentUpdatedNotification, decisions or
/// snapshot under userInfo) for loosely-coupled observers.
///
/// Listeners are invoked synchronously on the notifying context (a background task for record
/// paths); hop to the main actor before touching UI. A process-wide registry, NSLock-guarded:
/// listeners outlive any single client instance.
public enum ConsentEvents {

    public static let consentUpdatedNotification = Notification.Name("SyrenisConsentUpdated")
    public static let iabConsentUpdatedNotification = Notification.Name("SyrenisIabConsentUpdated")

    private static let lock = NSLock()
    nonisolated(unsafe) private static var consentListeners: [ConsentListenerToken: @Sendable ([String: Bool]) -> Void] = [:]
    nonisolated(unsafe) private static var iabListeners: [ConsentListenerToken: @Sendable (IabConsentSnapshot) -> Void] = [:]
    nonisolated(unsafe) private static var policyLinkListeners: [ConsentListenerToken: @Sendable (PolicyLink, String) -> Void] = [:]

    @discardableResult
    public static func addConsentListener(_ listener: @escaping @Sendable ([String: Bool]) -> Void) -> ConsentListenerToken {
        let token = ConsentListenerToken()
        lock.lock(); defer { lock.unlock() }
        consentListeners[token] = listener
        return token
    }

    @discardableResult
    public static func addIabConsentListener(_ listener: @escaping @Sendable (IabConsentSnapshot) -> Void) -> ConsentListenerToken {
        let token = ConsentListenerToken()
        lock.lock(); defer { lock.unlock() }
        iabListeners[token] = listener
        return token
    }

    /// Registers a host listener for policy-link taps on the banner or in the preference centre.
    ///
    /// The SDK NEVER opens the URL: it hands it to the host, which decides between a browser, an
    /// in-app WebView, or a native policy screen. Same division as Android. A tap with no listener
    /// registered therefore does nothing, which is the documented behaviour rather than a bug.
    @discardableResult
    public static func addPolicyLinkListener(
        _ listener: @escaping @Sendable (PolicyLink, String) -> Void
    ) -> ConsentListenerToken {
        let token = ConsentListenerToken()
        lock.lock(); defer { lock.unlock() }
        policyLinkListeners[token] = listener
        return token
    }

    /// Removes whichever registry holds the token; unknown tokens are a no-op.
    public static func removeListener(_ token: ConsentListenerToken) {
        lock.lock(); defer { lock.unlock() }
        consentListeners[token] = nil
        iabListeners[token] = nil
        policyLinkListeners[token] = nil
    }

    /// Fired by ConsentClient.recordDecision after the decision persists. Public so BYOUI hosts
    /// that persist through their own pipeline can still drive the event surface.
    public static func notifyConsentChanged(_ decisions: [String: Bool]) {
        let listeners = snapshotConsentListeners()
        for listener in listeners { listener(decisions) }
        NotificationCenter.default.post(
            name: consentUpdatedNotification, object: nil, userInfo: ["decisions": decisions]
        )
    }

    /// Fired by IabEmitter after a successful IABTCF_* write.
    public static func notifyIabConsentChanged(_ snapshot: IabConsentSnapshot) {
        let listeners = snapshotIabListeners()
        for listener in listeners { listener(snapshot) }
        NotificationCenter.default.post(
            name: iabConsentUpdatedNotification, object: nil, userInfo: ["snapshot": snapshot]
        )
    }

    /// Fired by the banner or the preference centre when the user taps a policy link. The URL has already passed
    /// scheme validation, so a listener receives only http/https.
    ///
    /// Deliberately posts no NotificationCenter event, unlike the two above: Android has no
    /// notification equivalent for policy links, and inventing one here would be an iOS-only
    /// surface on a feature whose whole point is matching Android.
    public static func notifyPolicyLinkTapped(_ link: PolicyLink, url: String) {
        for listener in snapshotPolicyLinkListeners() { listener(link, url) }
    }

    /// Test hygiene only: clears both registries between test cases.
    public static func removeAllListenersForTesting() {
        lock.lock(); defer { lock.unlock() }
        consentListeners.removeAll()
        iabListeners.removeAll()
        policyLinkListeners.removeAll()
    }

    // Notify outside the lock: a listener that (re-)registers must not deadlock.
    private static func snapshotConsentListeners() -> [@Sendable ([String: Bool]) -> Void] {
        lock.lock(); defer { lock.unlock() }
        return Array(consentListeners.values)
    }

    private static func snapshotIabListeners() -> [@Sendable (IabConsentSnapshot) -> Void] {
        lock.lock(); defer { lock.unlock() }
        return Array(iabListeners.values)
    }

    private static func snapshotPolicyLinkListeners() -> [@Sendable (PolicyLink, String) -> Void] {
        lock.lock(); defer { lock.unlock() }
        return Array(policyLinkListeners.values)
    }
}
