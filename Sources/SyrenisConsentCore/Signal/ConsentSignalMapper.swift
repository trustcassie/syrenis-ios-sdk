import Foundation

/// A Google Consent Mode v2 signal state.
public enum ConsentState: String, Sendable, Equatable {
    case granted = "GRANTED"
    case denied = "DENIED"
}

/// The four Google-owned Consent Mode v2 signals that can actually be emitted on mobile.
///
/// This deliberately does NOT carry `functionality_storage`, `personalization_storage` or
/// `security_storage`. Firebase's `ConsentType` enum is fixed to the four below on both platforms,
/// so the other three have no delivery mechanism on mobile at all: computing them would produce
/// values the SDK could only display, never emit.
public struct ConsentSignals: Equatable, Sendable {
    public let analyticsStorage: ConsentState
    public let adStorage: ConsentState
    public let adUserData: ConsentState
    public let adPersonalization: ConsentState

    public init(
        analyticsStorage: ConsentState,
        adStorage: ConsentState,
        adUserData: ConsentState,
        adPersonalization: ConsentState
    ) {
        self.analyticsStorage = analyticsStorage
        self.adStorage = adStorage
        self.adUserData = adUserData
        self.adPersonalization = adPersonalization
    }

    /// The wire/inspector key view, matching the Kotlin `asMap()` keys exactly.
    public func asMap() -> [String: ConsentState] {
        [
            "analytics_storage": analyticsStorage,
            "ad_storage": adStorage,
            "ad_user_data": adUserData,
            "ad_personalization": adPersonalization,
        ]
    }
}

/// Maps consent decisions to the four emittable Consent Mode v2 signals.
///
/// Two entry points, and which one applies is not a preference:
///  - `mapFromConfig` is the real path. The container authors which vehicles feed which signal,
///    so the mapping is tenant-specific and the decision keys can be category GUIDs.
///  - `map` is the hardcoded fallback, and is used ONLY by `FirebaseConsentModeAutoApply`, which
///    observes `ConsentEvents` and therefore receives a decisions map with no container attached.
///    It is NOT a fallback for `GoogleConsentModeSink`: a container with no `consentSignals` block
///    emits nothing rather than guessing (see `MobileConsentContainer.consentSignals`).
public enum ConsentSignalMapper {

    /// Hardcoded mapping from the platform's category model: `analytics_storage` follows the
    /// analytics category, the three ad signals follow marketing. A missing key resolves to denied.
    public static func map(_ decisions: [String: Bool]) -> ConsentSignals {
        let analytics: ConsentState = decisions["analytics"] == true ? .granted : .denied
        let marketing: ConsentState = decisions["marketing"] == true ? .granted : .denied
        return ConsentSignals(
            analyticsStorage: analytics,
            adStorage: marketing,
            adUserData: marketing,
            adPersonalization: marketing
        )
    }

    /// Resolves signals from the container's authored trigger map.
    ///
    /// **N:1 AND.** Several vehicles may feed one signal; the signal is granted only when EVERY
    /// contributing vehicle is granted. A signal no vehicle feeds is denied, not granted - absence
    /// of an authored opt-in is not consent.
    ///
    /// Trigger keys are vehicle ids (category GUIDs or service ids) while decisions may be keyed by
    /// category key ("analytics"); `vehicleKeyLookup` reconciles the two.
    public static func mapFromConfig(
        config: MobileConsentSignalsConfig,
        decisions: [String: Bool],
        container: MobileConsentContainer
    ) -> ConsentSignals {
        guard let triggers = config.triggers else { return allDenied() }
        let idToKey = vehicleKeyLookup(container)

        func resolve(_ signalName: String) -> ConsentState {
            let contributing = triggers
                .filter { _, vehicleTriggers in
                    vehicleTriggers.googleConsentMode.contains { $0.consentType == signalName }
                }
                .map(\.key)

            guard !contributing.isEmpty else { return .denied }

            let allGranted = contributing.allSatisfy { vehicleId in
                decisions[idToKey[vehicleId] ?? vehicleId] == true
            }
            return allGranted ? .granted : .denied
        }

        return ConsentSignals(
            analyticsStorage: resolve("analytics_storage"),
            adStorage: resolve("ad_storage"),
            adUserData: resolve("ad_user_data"),
            adPersonalization: resolve("ad_personalization")
        )
    }

    /// Vehicle id -> decision key. Categories are keyed by GUID in triggers but by `key` in
    /// decisions, so they need translating; service ids are identical on both sides and are
    /// included only so a service-level trigger resolves through the same lookup.
    static func vehicleKeyLookup(_ container: MobileConsentContainer) -> [String: String] {
        var lookup: [String: String] = [:]
        for category in container.categories {
            lookup[category.id] = category.key
            for service in category.services {
                lookup[service.serviceId] = service.serviceId
            }
        }
        return lookup
    }

    private static func allDenied() -> ConsentSignals {
        ConsentSignals(
            analyticsStorage: .denied,
            adStorage: .denied,
            adUserData: .denied,
            adPersonalization: .denied
        )
    }
}
