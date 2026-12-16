import Foundation
import SyrenisConsentCore

/// Holds the in-progress IAB TCF decision the user is building from an IabConfig, for the three
/// TCF surfaces (banner, preference centre, vendor list) to read and mutate. Behavioural port of
/// the Android IabUiState.
///
/// Two consent axes exist per purpose and per vendor: CONSENT and LEGITIMATE INTEREST - they are
/// independent toggles. Special features are a single opt-in axis. First-run policy is opt-in:
/// every flag defaults OFF; nothing is granted until the user (or acceptAll) turns it on. The
/// toggleable id set comes verbatim from the supplied GVL, so the surfaces never invent ids the
/// encoder cannot map.
///
/// The host owns this object (@StateObject); create a fresh instance when the config changes.
@MainActor
public final class IabUiState: ObservableObject {

    private let purposeIds: [Int]
    private let specialFeatureIds: [Int]
    private let vendorIds: [Int]
    /// Google ATPs: a single consent axis, sourced from the served googleAtpProviders map
    /// (empty for non-ATP containers, so the vendor list's ATP section simply never renders).
    private let atpIds: [Int]

    @Published private var purposeConsent: [Int: Bool] = [:]
    @Published private var purposeLegInt: [Int: Bool] = [:]
    @Published private var vendorConsent: [Int: Bool] = [:]
    @Published private var vendorLegInt: [Int: Bool] = [:]
    @Published private var specialFeatureOptIn: [Int: Bool] = [:]
    @Published private var atpConsent: [Int: Bool] = [:]

    public convenience init(iab: IabConfig) {
        self.init(iab: iab, storedConsent: nil)
    }

    /// Builds the state, optionally SEEDED from the user's previously recorded TCF consent.
    ///
    /// Pass `storedConsent` on a preference-centre resurface; pass nil for a first-run banner,
    /// where opt-in policy requires every flag to start off. Gated on `forceShow`.
    ///
    /// Seeding keeps this half of a hybrid sheet in step with the category half, which is seeded
    /// from `storedDecisions`. Without it, a user who reopens preferences and saves without
    /// touching the TCF section would have their purposes and vendors re-encoded as all denied.
    ///
    /// Only ids present in the served GVL are seeded, so a stale persisted id cannot introduce a
    /// flag the encoder has no mapping for.
    public init(iab: IabConfig, storedConsent: IabConsentSnapshot?) {
        let purposes = iab.gvl.purposes.values.map(\.id).sorted()
        let specialFeatures = iab.gvl.specialFeatures.values.map(\.id).sorted()
        let vendors = iab.gvl.vendors.values.map(\.id).sorted()
        purposeIds = purposes
        specialFeatureIds = specialFeatures
        vendorIds = vendors
        atpIds = iab.googleAtpProviders.values.map(\.id).sorted()

        guard let stored = storedConsent else { return }

        for id in purposes {
            purposeConsent[id] = stored.purposeConsents.contains(id)
            // Filtered through the same policy the setters enforce, rather than restored raw as
            // Kotlin does. A consent-only purpose under TCF v2.2 has no LI axis, so an LI flag for
            // one could only have come from stale or foreign state; restoring it would put the
            // state somewhere the surfaces cannot render and the user cannot undo. Narrowing only.
            purposeLegInt[id] = stored.purposeLegitimateInterests.contains(id)
                && IabPolicy.isLegitimateInterestPermissible(purposeId: id)
        }
        for id in vendors {
            vendorConsent[id] = stored.vendorConsents.contains(id)
            vendorLegInt[id] = stored.vendorLegitimateInterests.contains(id)
        }
        for id in specialFeatures {
            specialFeatureOptIn[id] = stored.specialFeatureOptIns.contains(id)
        }

        // ATP is not seeded, matching Kotlin: ATP consent is held only in the server-encoded
        // `IABTCF_AddtlConsent` string, which neither SDK parses back.
    }

    // MARK: - purposes
    // Toggles flip; set* are the idempotent value setters for the SwiftUI Binding write path
    // (a Binding can re-deliver the current value - VoiceOver activate - and must not flip).
    // LI mutations are BLOCKED for the v2.2 consent-only purposes (IabPolicy): the
    // surfaces never offer the toggle, and the state refuses it on every other path too.

    public func isPurposeConsented(_ id: Int) -> Bool { purposeConsent[id] == true }
    public func togglePurposeConsent(_ id: Int) { purposeConsent[id] = !(purposeConsent[id] ?? false) }
    public func setPurposeConsent(_ id: Int, _ granted: Bool) { purposeConsent[id] = granted }

    public func isPurposeLegInt(_ id: Int) -> Bool { purposeLegInt[id] == true }
    public func togglePurposeLegInt(_ id: Int) {
        guard IabPolicy.isLegitimateInterestPermissible(purposeId: id) else { return }
        purposeLegInt[id] = !(purposeLegInt[id] ?? false)
    }
    public func setPurposeLegInt(_ id: Int, _ granted: Bool) {
        guard IabPolicy.isLegitimateInterestPermissible(purposeId: id) else { return }
        purposeLegInt[id] = granted
    }

    // MARK: - vendors

    public func isVendorConsented(_ id: Int) -> Bool { vendorConsent[id] == true }
    public func toggleVendorConsent(_ id: Int) { vendorConsent[id] = !(vendorConsent[id] ?? false) }
    public func setVendorConsent(_ id: Int, _ granted: Bool) { vendorConsent[id] = granted }

    public func isVendorLegInt(_ id: Int) -> Bool { vendorLegInt[id] == true }
    public func toggleVendorLegInt(_ id: Int) { vendorLegInt[id] = !(vendorLegInt[id] ?? false) }
    public func setVendorLegInt(_ id: Int, _ granted: Bool) { vendorLegInt[id] = granted }

    // MARK: - special features

    public func isSpecialFeatureOptedIn(_ id: Int) -> Bool { specialFeatureOptIn[id] == true }
    public func toggleSpecialFeature(_ id: Int) { specialFeatureOptIn[id] = !(specialFeatureOptIn[id] ?? false) }
    public func setSpecialFeature(_ id: Int, _ granted: Bool) { specialFeatureOptIn[id] = granted }

    // MARK: - Google ATPs
    // A single consent axis with an idempotent value setter ONLY, no blind toggle - a Binding
    // can re-deliver the current value and must not flip the state.

    public func isAtpConsented(_ id: Int) -> Bool { atpConsent[id] == true }
    public func setAtpConsent(_ id: Int, _ granted: Bool) { atpConsent[id] = granted }

    // MARK: - bulk actions

    /// Turn every consent and special-feature flag ON, and legitimate interest ON only where
    /// v2.2 permits it (consent-only purposes are excluded). The Kotlin IabUiState
    /// applies the identical IabPolicy guard.
    public func acceptAll() {
        for id in purposeIds {
            purposeConsent[id] = true
            purposeLegInt[id] = IabPolicy.isLegitimateInterestPermissible(purposeId: id)
        }
        for id in vendorIds { vendorConsent[id] = true; vendorLegInt[id] = true }
        for id in specialFeatureIds { specialFeatureOptIn[id] = true }
        for id in atpIds { atpConsent[id] = true }
    }

    /// Turn every flag OFF.
    public func rejectAll() {
        for id in purposeIds { purposeConsent[id] = false; purposeLegInt[id] = false }
        for id in vendorIds { vendorConsent[id] = false; vendorLegInt[id] = false }
        for id in specialFeatureIds { specialFeatureOptIn[id] = false }
        for id in atpIds { atpConsent[id] = false }
    }

    /// Snapshot the current state as the id-list IabDecision the IabEmitter consumes: the ids
    /// whose flag is ON, ascending. A point-in-time copy - call at submit time.
    public func decision() -> IabDecision {
        IabDecision(
            purposeConsents: purposeIds.filter { isPurposeConsented($0) },
            purposeLegitimateInterests: purposeIds.filter { isPurposeLegInt($0) },
            vendorConsents: vendorIds.filter { isVendorConsented($0) },
            vendorLegitimateInterests: vendorIds.filter { isVendorLegInt($0) },
            specialFeatureOptins: specialFeatureIds.filter { isSpecialFeatureOptedIn($0) },
            // Every vendor the list rendered, not just the consented ones: this is the record of
            // what was shown to the user.
            vendorsDisclosed: vendorIds,
            // nil when no ATPs were served (never disclosed -> no AC string); empty when
            // served but none consented (all land in the dv segment).
            googleAcConsents: atpIds.isEmpty ? nil : atpIds.filter { isAtpConsented($0) }
        )
    }
}
