import Foundation

/// Canonical IAB UserDefaults key names read by ad SDKs after a CMP writes consent. Swift port
/// of the Kotlin TcfKeys; the in-app TCF spec keys are identical across platforms - only the
/// storage surface differs (NSUserDefaults here, default SharedPreferences on Android).
public enum TcfKeys {

    public static let tcString = "IABTCF_TCString"
    public static let gdprApplies = "IABTCF_gdprApplies"
    public static let cmpSdkId = "IABTCF_CmpSdkID"
    public static let cmpSdkVersion = "IABTCF_CmpSdkVersion"
    public static let policyVersion = "IABTCF_PolicyVersion"
    public static let purposeConsents = "IABTCF_PurposeConsents"
    public static let purposeLegitimateInterests = "IABTCF_PurposeLegitimateInterests"
    public static let vendorConsents = "IABTCF_VendorConsents"
    public static let vendorLegitimateInterests = "IABTCF_VendorLegitimateInterests"
    public static let specialFeaturesOptIns = "IABTCF_SpecialFeaturesOptIns"

    /// Google Additional Consent (AC) string. Emitted by the server-side encoder, gated on the
    /// decision's ATP consent input (googleAcConsents); a sibling of the TC string, never a TC
    /// segment.
    public static let additionalConsent = "IABTCF_AddtlConsent"

    // Publisher TC segment + disclosed vendors + GCM interop (encoder-emitted).
    public static let publisherConsent = "IABTCF_PublisherConsent"
    public static let publisherLegitimateInterests = "IABTCF_PublisherLegitimateInterests"
    public static let publisherCustomPurposesConsents = "IABTCF_PublisherCustomPurposesConsents"
    public static let publisherCustomPurposesLegitimateInterests = "IABTCF_PublisherCustomPurposesLegitimateInterests"
    public static let disclosedVendors = "IABTCF_DisclosedVendors"
    public static let enableAdvertiserConsentMode = "IABTCF_EnableAdvertiserConsentMode"

    /// IAB GPP header keys + legacy US Privacy - different prefixes, cleared explicitly.
    public static let gppString = "IABGPP_HDR_GppString"
    public static let gppSid = "IABGPP_GppSID"
    public static let usPrivacy = "IABUSPrivacy_String"

    /// All IABTCF_* keys in declaration order, for the bulk-clear sweep on consent withdrawal.
    /// Does not include the GPP/USP keys (different prefixes; swept explicitly by the emitter).
    public static let allTcfKeys: [String] = [
        tcString, gdprApplies, cmpSdkId, cmpSdkVersion, policyVersion,
        purposeConsents, purposeLegitimateInterests, vendorConsents,
        vendorLegitimateInterests, specialFeaturesOptIns, additionalConsent,
        publisherConsent, publisherLegitimateInterests,
        publisherCustomPurposesConsents, publisherCustomPurposesLegitimateInterests,
        disclosedVendors, enableAdvertiserConsentMode,
    ]
}
