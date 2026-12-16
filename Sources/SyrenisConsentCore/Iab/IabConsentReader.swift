import Foundation

/// A typed point-in-time view of the persisted IAB consent surface.
public struct IabConsentSnapshot: Equatable, Sendable {
    public let tcString: String?
    public let gdprApplies: Bool
    public let purposeConsents: [Int]
    public let purposeLegitimateInterests: [Int]
    /// Set (not Array) because the GVL can reach ~800 vendors; O(1) lookup avoids O(n) scans.
    public let vendorConsents: Set<Int>
    /// Set (not Array); see vendorConsents.
    public let vendorLegitimateInterests: Set<Int>
    public let specialFeatureOptIns: [Int]
    public let additionalConsent: String?
    public let gppString: String?
    /// IAB GPP applicable-sections string (e.g. "7,8"); nil until the GPP encoder writes it.
    public let gppSid: String?
    public let usPrivacyString: String?

    public init(
        tcString: String?, gdprApplies: Bool,
        purposeConsents: [Int], purposeLegitimateInterests: [Int],
        vendorConsents: Set<Int>, vendorLegitimateInterests: Set<Int>,
        specialFeatureOptIns: [Int], additionalConsent: String?,
        gppString: String?, gppSid: String?, usPrivacyString: String?
    ) {
        self.tcString = tcString
        self.gdprApplies = gdprApplies
        self.purposeConsents = purposeConsents
        self.purposeLegitimateInterests = purposeLegitimateInterests
        self.vendorConsents = vendorConsents
        self.vendorLegitimateInterests = vendorLegitimateInterests
        self.specialFeatureOptIns = specialFeatureOptIns
        self.additionalConsent = additionalConsent
        self.gppString = gppString
        self.gppSid = gppSid
        self.usPrivacyString = usPrivacyString
    }
}

/// Reads the IAB consent signals from UserDefaults - the programmatic read API,
/// mirroring the Android IabConsentReader. The persisted IABTCF_* keys ARE the single source
/// of truth: there is no parallel store to drift.
///
/// All reads are point-in-time: construct a fresh reader (they are cheap) to re-read.
public struct IabConsentReader {

    private let defaults: UserDefaults

    /// `UserDefaults.standard` is the surface IAB-certified ad SDKs read for IABTCF_* keys.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Full snapshot of the persisted IAB surface. Missing keys resolve to their zero-value
    /// (nil / false / empty), which the IAB in-app spec treats as not-set (all-denied).
    public func snapshot() -> IabConsentSnapshot {
        IabConsentSnapshot(
            tcString: defaults.string(forKey: TcfKeys.tcString),
            gdprApplies: readGdprApplies(),
            purposeConsents: TcfBinaryString.idsOf(defaults.string(forKey: TcfKeys.purposeConsents)),
            purposeLegitimateInterests: TcfBinaryString.idsOf(defaults.string(forKey: TcfKeys.purposeLegitimateInterests)),
            vendorConsents: Set(TcfBinaryString.idsOf(defaults.string(forKey: TcfKeys.vendorConsents))),
            vendorLegitimateInterests: Set(TcfBinaryString.idsOf(defaults.string(forKey: TcfKeys.vendorLegitimateInterests))),
            specialFeatureOptIns: TcfBinaryString.idsOf(defaults.string(forKey: TcfKeys.specialFeaturesOptIns)),
            additionalConsent: defaults.string(forKey: TcfKeys.additionalConsent),
            gppString: defaults.string(forKey: TcfKeys.gppString),
            gppSid: defaults.string(forKey: TcfKeys.gppSid),
            usPrivacyString: defaults.string(forKey: TcfKeys.usPrivacy)
        )
    }

    // Single-axis convenience queries: each reads only the one binary string it needs (hot
    // paths such as per-SDK gating checks).

    public func isPurposeConsented(_ id: Int) -> Bool {
        TcfBinaryString.isSet(defaults.string(forKey: TcfKeys.purposeConsents), id: id)
    }

    public func isPurposeLegitimateInterest(_ id: Int) -> Bool {
        TcfBinaryString.isSet(defaults.string(forKey: TcfKeys.purposeLegitimateInterests), id: id)
    }

    public func isVendorConsented(_ id: Int) -> Bool {
        TcfBinaryString.isSet(defaults.string(forKey: TcfKeys.vendorConsents), id: id)
    }

    public func isVendorLegitimateInterest(_ id: Int) -> Bool {
        TcfBinaryString.isSet(defaults.string(forKey: TcfKeys.vendorLegitimateInterests), id: id)
    }

    public func isSpecialFeatureOptedIn(_ id: Int) -> Bool {
        TcfBinaryString.isSet(defaults.string(forKey: TcfKeys.specialFeaturesOptIns), id: id)
    }

    public func tcString() -> String? { defaults.string(forKey: TcfKeys.tcString) }

    /// gdprApplies is written as an Int (1/0) by the emitter, but a String form may exist from
    /// other writers; both are accepted (the Android reader's ClassCastException-fallback
    /// mirror). Absent resolves to false.
    private func readGdprApplies() -> Bool {
        guard let value = defaults.object(forKey: TcfKeys.gdprApplies) else { return false }
        if let intValue = value as? Int { return intValue == 1 }
        if let stringValue = value as? String { return stringValue.trimmingCharacters(in: .whitespaces) == "1" }
        return false
    }
}
