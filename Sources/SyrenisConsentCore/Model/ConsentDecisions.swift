import Foundation

/// Pure helpers for service-level (granular) consent decisions. Cross-platform: the rollup rule
/// and the signed-map shape must match on every producer (Android, iOS), so the cases here are
/// golden-tested against the Kotlin consent-core ConsentDecisions.
///
/// Used only when consentLevel = service. For consentLevel = category the decision map stays the
/// plain category map produced by the UI and nothing here applies.
public enum ConsentDecisions {

    /// A category resolves to granted iff it is required, or at least one of its services is
    /// granted. A non-required category with no services rolls up to denied. Rationale: a
    /// category-level signal (e.g. Consent Mode ad_storage) must be GRANTED if the user consented
    /// to any service in that category, or a consented service would be wrongly suppressed.
    public static func rollUpCategory(
        _ category: MobileConsentCategory,
        serviceGranted: (String) -> Bool
    ) -> Bool {
        category.required != nil || category.services.contains { serviceGranted($0.serviceId) }
    }

    /// The full signed decisions map for service-level mode: one entry per service
    /// (serviceId -> granted) plus one per category (categoryKey -> rolled-up). Services of a
    /// required category are forced granted (non-consentable), which also makes the category roll
    /// up to granted. Insertion order is irrelevant: the signer sorts keys ordinal.
    public static func serviceLevelDecisions(
        _ container: MobileConsentContainer,
        serviceGrants: [String: Bool]
    ) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for category in container.categories {
            for service in category.services {
                out[service.serviceId] = category.required != nil || serviceGrants[service.serviceId] == true
            }
        }
        for category in container.categories {
            out[category.key] = rollUpCategory(category) { out[$0] == true }
        }
        return out
    }
}
