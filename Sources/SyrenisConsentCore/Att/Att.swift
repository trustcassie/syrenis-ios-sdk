import Foundation
#if canImport(AppTrackingTransparency)
import AppTrackingTransparency
#endif

/// App Tracking Transparency support.
///
/// The SDK auto-selects between two managed surfaces from the device status: a PRE-prompt
/// (status not yet determined; accepting it leads into the native ATT dialog) and a POST-prompt
/// (status determined; Apple forbids re-showing the native dialog, so it deep-links to device
/// Settings). Prompt copy is served from the container `att` block, not hardcoded.

/// Mirror of ATTrackingManager.AuthorizationStatus, decoupled so the core stays testable on
/// platforms without the AppTrackingTransparency framework. rawValue is the persisted form.
public enum AttAuthorizationStatus: String, Equatable, Sendable {
    case notDetermined
    case restricted
    case denied
    case authorized
}

/// Which managed ATT surface to show.
public enum AttPromptKind: Equatable, Sendable {
    case prePrompt
    case postPrompt
}

/// Outcome of a checkAndLogAttStatus sync.
public enum AttSyncOutcome: Equatable, Sendable {
    /// The device status matches the last-logged status; nothing was written.
    case unchanged(AttAuthorizationStatus)
    /// The status changed and was persisted; no category enforcement was needed.
    case logged(AttAuthorizationStatus)
    /// The status changed; the linked category was forced off and a signed receipt recorded.
    case loggedAndEnforced(AttAuthorizationStatus, categoryKey: String)
}

/// Seam over ATTrackingManager so prompt selection, enforcement, and the UI are testable with
/// a fake. The system implementation is `SystemAttStatusProvider`.
public protocol AttStatusProviding: Sendable {
    /// Current device ATT status.
    func currentStatus() -> AttAuthorizationStatus
    /// Request the native ATT dialog. Resolves to the resulting status; on platforms without
    /// the framework this must resolve to the current status unchanged.
    func requestAuthorization() async -> AttAuthorizationStatus
}

#if canImport(AppTrackingTransparency)
/// ATTrackingManager-backed provider. The native dialog can only ever be shown once per
/// install; subsequent requestAuthorization calls resolve immediately with the settled status.
public struct SystemAttStatusProvider: AttStatusProviding {
    public init() {}

    public func currentStatus() -> AttAuthorizationStatus {
        Self.map(ATTrackingManager.trackingAuthorizationStatus)
    }

    public func requestAuthorization() async -> AttAuthorizationStatus {
        await withCheckedContinuation { continuation in
            ATTrackingManager.requestTrackingAuthorization { status in
                continuation.resume(returning: Self.map(status))
            }
        }
    }

    private static func map(_ status: ATTrackingManager.AuthorizationStatus) -> AttAuthorizationStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        @unknown default: return .denied // fail closed: unknown future statuses must not enable tracking
        }
    }
}
#endif

/// Pure ATT policy: prompt-kind selection, linked-category resolution, enforcement target.
public enum AttPolicy {

    /// Pre-prompt while the native dialog has never been answered; post-prompt once determined.
    public static func promptKind(for status: AttAuthorizationStatus) -> AttPromptKind {
        status == .notDetermined ? .prePrompt : .postPrompt
    }

    /// Resolves the att block's linkedCategoryId (a category id on the wire) to the category KEY
    /// used in decisions maps. Nil when there is no att block, no link, the id is unknown, or
    /// the linked category is required (a required category can never be forced off; a link to
    /// one is a configuration error the SDK tolerates by ignoring it).
    public static func linkedCategoryKey(in container: MobileConsentContainer) -> String? {
        guard let linkedId = container.att?.linkedCategoryId,
              let category = container.categories.first(where: { $0.id == linkedId }),
              category.required == nil else { return nil }
        return category.key
    }

    /// The decision key that must be forced off for this status, or nil when no enforcement is
    /// needed. Only denied/restricted enforce (ATT rejected -> linked category always
    /// disabled); authorized follows prior consent, and a key that is already
    /// off (or absent, which is not granted) needs no flip.
    public static func enforcementTarget(
        container: MobileConsentContainer,
        status: AttAuthorizationStatus,
        currentDecisions: [String: Bool]
    ) -> String? {
        guard status == .denied || status == .restricted,
              let key = linkedCategoryKey(in: container),
              currentDecisions[key] == true else { return nil }
        return key
    }

    /// Submission-time guard: returns the decisions with the linked category forced off
    /// whenever the ATT status does not permit it to be granted. The change-triggered sync
    /// alone cannot uphold the rule - a user can grant the linked category in the consent
    /// sheet AFTER a denial was logged (no status change, so no sync fires).
    ///
    /// Enforcement rules: denied/restricted -> always disabled;
    /// notDetermined -> a grant is BLOCKED (the linked category stays off until the user has
    /// authorized tracking in the native dialog); authorized -> the user's choice stands.
    public static func sanitisedDecisions(
        _ decisions: [String: Bool],
        container: MobileConsentContainer,
        status: AttAuthorizationStatus
    ) -> [String: Bool] {
        guard status != .authorized,
              let key = linkedCategoryKey(in: container),
              decisions[key] == true else { return decisions }
        var sanitised = decisions
        sanitised[key] = false
        return sanitised
    }
}
