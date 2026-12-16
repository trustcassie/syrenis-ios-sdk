import Foundation
import SyrenisConsentCore

/// The copy key registry. Raw values are the wire keys served in the container's `uiCopy` map;
/// the values below are the SDK's own strings. Customer-facing copy is US English. Placeholders
/// use `{name}` and are substituted by `UiCopy.text(_:_:)`.
///
/// The SDK renders the copy in the config it is given; a tenant wanting bespoke wording authors it
/// on the container, or uses headless mode. This registry holds only the strings with no config
/// field to read from:
///  - the IAB preference-centre section headers and row templates, and the vendor-list row strings.
///    The config carries titles for five IAB sections (`purposes`, `features`, `specialFeatures`,
///    `specialPurposes`, `vendors`) and those are read first; the two LEGITIMATE-INTEREST headers
///    have no config field on either platform, so they can only come from here.
///  - `biometric.promptSubtitle`, fed to `LAContext` as the localizedReason.
///
/// Do not add keys. Anything new belongs on the container.
public enum UiCopyKey: String, CaseIterable, Sendable {
    // IAB preference centre (second layer)
    case iabPcPurposesHeader = "iabPc.purposesHeader"
    case iabPcLegIntPurposesHeader = "iabPc.legIntPurposesHeader"
    case iabPcVendorsLegIntHeader = "iabPc.vendorsLegIntHeader"
    case iabPcFeaturesHeader = "iabPc.featuresHeader"
    case iabPcSpecialPurposesHeader = "iabPc.specialPurposesHeader"
    case iabPcSpecialFeaturesHeader = "iabPc.specialFeaturesHeader"
    case iabPcVendorsHeader = "iabPc.vendorsHeader"
    case iabPcVendorCountConsent = "iabPc.vendorCountConsent"
    case iabPcVendorCountLegInt = "iabPc.vendorCountLegInt"
    case iabPcIllustrationsLabel = "iabPc.illustrationsLabel"
    // IAB vendor list
    case vendorListConsentPurposes = "vendorList.consentPurposes"
    case vendorListLegIntPurposes = "vendorList.legIntPurposes"
    case vendorListDataRetention = "vendorList.dataRetention"
    case vendorListDataCollected = "vendorList.dataCollected"
    case vendorListPrivacyPolicy = "vendorList.privacyPolicy"
    case vendorListLegIntClaim = "vendorList.legIntClaim"
    case vendorListStorageDisclosure = "vendorList.storageDisclosure"
    case vendorListGoogleAtpHeader = "vendorList.googleAtpHeader"
    // Biometric gate prompt. iOS feeds this to LAContext as the localizedReason.
    case biometricPromptSubtitle = "biometric.promptSubtitle"
}

/// Resolves UI copy: the container's `uiCopy` override wins per key, the registry default
/// otherwise; `{placeholder}` substitution applies to whichever source supplied the string.
public struct UiCopy: Sendable {

    private let overrides: [String: String]

    public init(overrides: [String: String]?) {
        self.overrides = overrides ?? [:]
    }

    public init(container: MobileConsentContainer) {
        self.init(overrides: container.uiCopy)
    }

    /// Substitution values must not themselves contain `{placeholder}` tokens: replacement is
    /// sequential per placeholder, so braces inside an earlier value would be re-substituted by
    /// a later pass. Current call sites only substitute counts/days/joined names into templates
    /// with a single placeholder each, which is safe.
    public func text(_ key: UiCopyKey, _ substitutions: [String: String] = [:]) -> String {
        var result = overrides[key.rawValue] ?? Self.defaultText(for: key)
        for (name, value) in substitutions {
            result = result.replacingOccurrences(of: "{\(name)}", with: value)
        }
        return result
    }

    /// The built-in default for a key. Exposed so tests can pin the registry contract.
    public static func defaultText(for key: UiCopyKey) -> String {
        switch key {
        case .iabPcPurposesHeader: return "Purposes"
        case .iabPcLegIntPurposesHeader: return "Legitimate Interest Purposes"
        case .iabPcVendorsLegIntHeader: return "Vendors Legitimate Interest"
        case .iabPcFeaturesHeader: return "Features"
        case .iabPcSpecialPurposesHeader: return "Special purposes"
        case .iabPcSpecialFeaturesHeader: return "Special features"
        case .iabPcVendorsHeader: return "Vendors"
        case .iabPcVendorCountConsent: return "{count} partner(s) seek consent"
        case .iabPcVendorCountLegInt: return "{count} rely on legitimate interest"
        case .iabPcIllustrationsLabel: return "Examples"
        case .vendorListConsentPurposes: return "Consent purposes: {list}"
        case .vendorListLegIntPurposes: return "Legitimate interest purposes: {list}"
        case .vendorListDataRetention: return "Data retention: {days} days"
        case .vendorListDataCollected: return "Data collected: {categories}"
        case .vendorListPrivacyPolicy: return "Privacy policy"
        case .vendorListLegIntClaim: return "Legitimate interest claim"
        case .vendorListStorageDisclosure: return "Device storage disclosure"
        case .vendorListGoogleAtpHeader: return "Google Ad Technology Providers"
        case .biometricPromptSubtitle: return "Verify it is you before this choice is saved."
        }
    }
}
