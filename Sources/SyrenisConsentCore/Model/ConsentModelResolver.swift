import Foundation

/// Resolves the consent state implied by a container's consentModel and defaultConsent BEFORE the
/// user records an explicit decision. Pure: it enforces the authored intent and invents no policy
/// of its own. Behaviour must match across platforms.
///
/// Rules:
///  - required categories are always granted,
///  - optIn: optional categories are denied until the user opts in,
///  - optOut / noticeOnly / none: optional categories follow defaultConsent
///    ("granted"/"denied"); an absent or non-"granted" value resolves to denied.
public enum ConsentModelResolver {
    public static let optIn = "optIn"
    public static let optOut = "optOut"
    public static let noticeOnly = "noticeOnly"
    public static let none = "none"

    private static let granted = "granted"

    /// The model collects no decision through UI, so no consent sheet/notice is shown.
    public static func isNoUiModel(_ container: MobileConsentContainer) -> Bool {
        container.consentModel == none
    }

    /// The model's authored defaults are recorded as soon as the config loads, before any user action.
    public static func recordsOnLoad(_ container: MobileConsentContainer) -> Bool {
        [none, optOut, noticeOnly].contains(container.consentModel)
    }

    /// The authored default decision map (category key -> granted) before any user choice.
    public static func defaultDecisions(_ container: MobileConsentContainer) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for category in container.categories {
            if category.required != nil {
                out[category.key] = true
            } else if container.consentModel == optIn {
                out[category.key] = false
            } else {
                out[category.key] = container.defaultConsent[category.key] == granted
            }
        }
        return out
    }
}
