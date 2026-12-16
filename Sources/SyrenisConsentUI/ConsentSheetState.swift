import Foundation
import SyrenisConsentCore

/// Holds the in-progress consent decision for the SwiftUI sheet. Behavioural port of the Android
/// ConsentUiState (consent-android): required categories are always granted and cannot be toggled.
///
/// Two modes, selected by the container's consentLevel:
///  - `category` (default): per-CATEGORY state keyed by category key.
///  - `service`: per-SERVICE state keyed by serviceId. Each service inherits its category's
///    authored default (ConsentModelResolver.defaultDecisions); services of a required category
///    are forced on and locked. The category itself is never stored as toggle state in this mode;
///    it is derived from its services (ConsentDecisions.rollUpCategory). decisions() returns the
///    dual-key map (ConsentDecisions.serviceLevelDecisions): every serviceId plus every rolled-up
///    category key.
///
/// Ownership: the HOST must own this object with `@StateObject` (or hold it outside SwiftUI) and
/// pass it down; creating it inside a `body` would recreate it on every render and silently reset
/// the user's in-progress choices. Create a new instance when the container changes (config
/// reload); this class carries no reload logic.
@MainActor
public final class ConsentSheetState: ObservableObject {

    private let container: MobileConsentContainer

    /// The container's theme tokens, vended so the sheet view needs only this object.
    public nonisolated let theme: MobileThemeTokens

    /// The container's tenant copy overrides, vended for the same reason.
    public nonisolated let uiCopyOverrides: [String: String]?

    /// The authored layer-1 and layer-2 blocks, vended so the sheet can render the tenant's copy
    /// and buttons without being handed the whole container. Nil when the container
    /// authors neither, in which case the sheet falls back to its built-in single-layer form.
    public nonisolated let banner: MobileLayerOneDto?
    public nonisolated let preferenceCenter: MobilePreferenceCenterDto?

    public let categories: [MobileConsentCategory]

    /// Policy-link targets, vended for the same reason the authored layer blocks are: the sheet
    /// renders them and has no business holding the whole container. A nil link is not rendered.
    public nonisolated let imprintUrl: String?
    public nonisolated let privacyPolicyUrl: String?

    /// True when the container drives per-service (granular) consent rather than per-category.
    ///
    /// Always false: `serviceLevelConsentEnabled` is off, because the mobile SDKs collect consent
    /// at category level only. The per-service model below is wired but inert, matching the
    /// Android SDK's `ConsentUiState.isServiceMode`.
    ///
    /// Service *display* is a separate concern - see `showsServices`.
    public let isServiceMode: Bool

    /// Whether layer 2 lists each category's child services beneath it, driven by the container's
    /// `detailLevel`.
    ///
    /// This is presentation only and independent of `consentLevel` / `isServiceMode`: consent is
    /// still collected per category, so the category toggle stays the control and the service rows
    /// are informational - they tell the user what sits inside the category they are deciding on.
    public let showsServices: Bool

    private let requiredKeys: Set<String>
    private let requiredServiceIds: Set<String>

    /// Category-mode state: key -> granted. Empty in service mode.
    @Published private var categoryState: [String: Bool]

    /// Service-mode state: serviceId -> granted. Empty in category mode.
    @Published private var serviceState: [String: Bool]

    /// IAB TCF state for a HYBRID container - one that is both IAB and category-driven. When
    /// present the sheet renders the TCF surfaces alongside the category toggles, and the bulk
    /// actions below cascade into it, so "accept all" cannot leave the two halves disagreeing.
    /// Nil for a plain category container.
    public let iabState: IabUiState?

    public init(
        container: MobileConsentContainer,
        iabState: IabUiState? = nil,
        storedDecisions: [String: Bool]? = nil
    ) {
        self.container = container
        self.iabState = iabState
        self.theme = container.theme
        self.uiCopyOverrides = container.uiCopy
        self.banner = container.banner
        self.preferenceCenter = container.preferenceCenter
        self.imprintUrl = container.imprintUrl
        self.privacyPolicyUrl = container.privacyPolicyUrl
        let sorted = container.categories.sorted { $0.sortOrder < $1.sortOrder }
        self.categories = sorted
        // consentLevel is the level consent is COLLECTED at; detailLevel is how much of the model
        // is SHOWN. They are independent, and a container can set consentLevel to "services"
        // while mobile collects per category only - hence the kill switch.
        let serviceMode = Self.serviceLevelConsentEnabled && container.consentLevel == Self.serviceLevel
        self.isServiceMode = serviceMode
        self.showsServices = container.detailLevel == Self.serviceLevel
        self.requiredKeys = Set(sorted.filter { $0.required != nil }.map(\.key))
        self.requiredServiceIds = Set(sorted.filter { $0.required != nil }.flatMap(\.services).map(\.serviceId))

        // Single source of truth for the authored pre-decision state, so optIn correctly forces
        // optional categories off rather than reading them straight from defaultConsent.
        // Stored decisions win when supplied (the preference-centre resurface flow): the user must
        // see the choices they previously made, not the authored defaults. Only keys the container
        // still declares are honoured, so a category removed since the decision was recorded cannot
        // resurrect itself, and a category ADDED since falls back to its authored default rather
        // than silently defaulting to denied.
        let authoredDefaults = ConsentModelResolver.defaultDecisions(container)
        let categoryDefaults: [String: Bool]
        if let storedDecisions {
            categoryDefaults = authoredDefaults.reduce(into: [:]) { result, entry in
                result[entry.key] = storedDecisions[entry.key] ?? entry.value
            }
        } else {
            categoryDefaults = authoredDefaults
        }

        if serviceMode {
            var services: [String: Bool] = [:]
            for category in sorted {
                let categoryGranted = category.required != nil || categoryDefaults[category.key] == true
                for service in category.services {
                    // A stored per-service decision is more specific than its category's state, so
                    // it wins; without this, reopening a service-level sheet would flatten every
                    // service back to its category default.
                    services[service.serviceId] = storedDecisions?[service.serviceId] ?? categoryGranted
                }
            }
            self.serviceState = services
            self.categoryState = [:]
        } else {
            self.categoryState = categoryDefaults
            self.serviceState = [:]
        }
    }

    // MARK: - category-mode API

    /// Returns false for unknown keys; all category keys are populated at construction.
    public func isGranted(_ key: String) -> Bool { categoryState[key] == true }

    public func isLocked(_ key: String) -> Bool { requiredKeys.contains(key) }

    public func toggle(_ key: String) {
        guard !requiredKeys.contains(key) else { return }
        categoryState[key] = !(categoryState[key] ?? false)
    }

    /// Value setter for the SwiftUI Binding write path. Idempotent (a Binding can deliver the
    /// value the control already shows); no-op for required categories.
    public func setGranted(_ key: String, _ granted: Bool) {
        guard !requiredKeys.contains(key) else { return }
        categoryState[key] = granted
    }

    /// Grants everything, cascading into the IAB state on a hybrid container. Both halves move
    /// together or the receipt and the TC string describe different decisions.
    public func acceptAll() {
        if isServiceMode {
            for category in categories {
                for service in category.services { serviceState[service.serviceId] = true }
            }
        } else {
            for category in categories { categoryState[category.key] = true }
        }
        iabState?.acceptAll()
    }

    /// For an `opt_out_sale` button: denies the `gpcSensitive` categories (services, in service
    /// mode) and leaves every other choice as it stands. Required categories stay granted.
    public func optOutOfSaleAndSharing() {
        if isServiceMode {
            for category in categories {
                for service in category.services {
                    if category.required != nil {
                        serviceState[service.serviceId] = true
                    } else if service.gpcSensitive {
                        serviceState[service.serviceId] = false
                    }
                }
            }
        } else {
            for category in categories {
                if category.required != nil {
                    categoryState[category.key] = true
                } else if category.gpcSensitive {
                    categoryState[category.key] = false
                }
            }
        }
    }

    /// Withdraws everything except required categories, cascading into the IAB state.
    public func rejectAll() {
        if isServiceMode {
            for category in categories {
                for service in category.services { serviceState[service.serviceId] = category.required != nil }
            }
        } else {
            for category in categories { categoryState[category.key] = category.required != nil }
        }
        iabState?.rejectAll()
    }

    // MARK: - service-mode API

    /// Whether serviceId is currently granted. Returns false for unknown ids. Service mode only.
    public func isServiceGranted(_ serviceId: String) -> Bool { serviceState[serviceId] == true }

    /// Whether serviceId belongs to a required category and so cannot be toggled off.
    public func isServiceLocked(_ serviceId: String) -> Bool { requiredServiceIds.contains(serviceId) }

    /// Toggle a single service. No-op if its category is required (those services are locked on).
    public func toggleService(_ serviceId: String) {
        guard !isServiceLocked(serviceId) else { return }
        serviceState[serviceId] = !(serviceState[serviceId] ?? false)
    }

    /// Value setter for the SwiftUI Binding write path. Idempotent; no-op for locked services.
    public func setServiceGranted(_ serviceId: String, _ granted: Bool) {
        guard !isServiceLocked(serviceId) else { return }
        serviceState[serviceId] = granted
    }

    /// Category master switch (service mode): set every service in categoryKey to granted.
    /// No-op for a required category (its services are locked on).
    public func setCategory(_ categoryKey: String, granted: Bool) {
        guard !requiredKeys.contains(categoryKey) else { return }
        guard let category = categories.first(where: { $0.key == categoryKey }) else { return }
        for service in category.services { serviceState[service.serviceId] = granted }
    }

    /// The rolled-up grant for categoryKey given the current per-service state (service mode),
    /// for the category master switch to reflect: required || any(service granted).
    public func isCategoryRolledUp(_ categoryKey: String) -> Bool {
        guard let category = categories.first(where: { $0.key == categoryKey }) else { return false }
        return ConsentDecisions.rollUpCategory(category) { serviceState[$0] == true }
    }

    // MARK: - submit

    /// Call at submit time; the returned map is a point-in-time copy of the current decisions.
    /// Category mode: the plain category map. Service mode: the dual-key map (per-service +
    /// rolled-up category keys).
    public func decisions() -> [String: Bool] {
        if isServiceMode {
            return ConsentDecisions.serviceLevelDecisions(container, serviceGrants: serviceState)
        }
        return categoryState
    }

    private static let serviceLevel = "services"

    /// Kill switch for per-service consent COLLECTION. Off: mobile collects at category level
    /// only, and the service-mode code paths are inert.
    private static let serviceLevelConsentEnabled = false
}
