import Foundation

/// TCF v2.2 policy facts the UI surfaces enforce.
public enum IabPolicy {

    /// Purposes that are CONSENT-ONLY under TCF v2.2: purpose 1 (storage) has always been
    /// consent-only, and v2.2 removed legitimate interest as a basis for the advertising
    /// purposes 3-6. Purpose 2 (select basic ads) deliberately RETAINS legitimate interest in
    /// v2.2 and is excluded from this set on purpose - do not "fix" it in. UI surfaces must not
    /// offer an LI toggle for the members of this set.
    public static let consentOnlyPurposes: Set<Int> = [1, 3, 4, 5, 6]

    public static func isLegitimateInterestPermissible(purposeId: Int) -> Bool {
        !consentOnlyPurposes.contains(purposeId)
    }

    /// Number of GVL vendors declaring `purposeId` under CONSENT - the per-purpose vendor
    /// count the v2.2 second layer must disclose.
    public static func vendorCount(seeking purposeId: Int, in gvl: IabGvl) -> Int {
        gvl.vendors.values.filter { $0.purposes.contains(purposeId) }.count
    }

    /// Number of GVL vendors declaring `purposeId` under LEGITIMATE INTEREST, disclosed
    /// alongside the consent count on the second layer.
    public static func legIntVendorCount(seeking purposeId: Int, in gvl: IabGvl) -> Int {
        gvl.vendors.values.filter { $0.legIntPurposes.contains(purposeId) }.count
    }

    // Typed vendor-count queries for the GVL's remaining declaration kinds: features, special
    // features, special purposes, and stacks. These queries are typed, so an unparseable id
    // cannot arise - unknown ids simply count zero vendors.

    /// Number of GVL vendors declaring `featureId`.
    public static func vendorCount(featureId: Int, in gvl: IabGvl) -> Int {
        // Registry-gated: an id not published in the GVL catalogue counts zero, even if a
        // vendor mis-declares it. Kotlin's featureVendorCount mirrors this exactly (the
        // platforms use different naming idioms - label-form overloads here, distinct names
        // there - but the semantics are identical).
        guard gvl.features[String(featureId)] != nil else { return 0 }
        return gvl.vendors.values.filter { $0.features.contains(featureId) }.count
    }

    /// Number of GVL vendors declaring `specialFeatureId`.
    public static func vendorCount(specialFeatureId: Int, in gvl: IabGvl) -> Int {
        guard gvl.specialFeatures[String(specialFeatureId)] != nil else { return 0 }
        return gvl.vendors.values.filter { $0.specialFeatures.contains(specialFeatureId) }.count
    }

    /// Number of GVL vendors declaring `specialPurposeId`.
    public static func vendorCount(specialPurposeId: Int, in gvl: IabGvl) -> Int {
        guard gvl.specialPurposes[String(specialPurposeId)] != nil else { return 0 }
        return gvl.vendors.values.filter { $0.specialPurposes.contains(specialPurposeId) }.count
    }

    /// Aggregated vendor count for `stackId`: vendors declaring ANY of the stack's purposes
    /// (under consent or legitimate interest) or any of its special features. Unknown stack ids
    /// count zero vendors.
    public static func vendorCount(stackId: Int, in gvl: IabGvl) -> Int {
        guard let stack = gvl.stacks[String(stackId)] else { return 0 }
        return gvl.vendors.values.filter { vendor in
            stack.purposes.contains { vendor.purposes.contains($0) || vendor.legIntPurposes.contains($0) }
                || stack.specialFeatures.contains { vendor.specialFeatures.contains($0) }
        }.count
    }
}
