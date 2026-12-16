import Foundation

// Config contract models for the mobile config API.

/// Top-level response from GET /mobile/v1/{tenantId}/{containerId}/config.
public struct MobileConfigResponseV1: Codable, Sendable {
    public let version: String
    public let resolvedLanguage: String
    public let submitUrl: String
    /// Absolute IAB TCF encode endpoint (regional host model). The write path lives on a
    /// different regional host from the config endpoint, so the SDK uses this
    /// URL verbatim and never concatenates its config base URL. Nullable: omitted from the wire
    /// when the feature is off or the deployment is config-only. The IAB emitter no-ops gracefully
    /// when it is nil/empty.
    public let iabEncodeUrl: String?
    /// Absolute GPP encode endpoint. Used verbatim; nullable, no-ops when absent.
    public let gppEncodeUrl: String?
    /// Absolute ad-id measurement telemetry endpoint. Android-only in practice, but
    /// carried on the Swift model for contract round-trip parity. Nullable; used verbatim.
    public let adIdMeasurementUrl: String?
    /// Server-resolved geo region string (e.g. "US-CA"). Nil when the server did not resolve one
    /// (pre-geo payloads, or the field is explicitly null).
    ///
    /// The SDK never determines the device's location and never sends location on the config
    /// request. It does echo this server-supplied region back as `geoLocation` on every consent
    /// submission, so the recorded decision carries the region it was made under. That echo is why
    /// the privacy manifest declares coarse location.
    public let resolvedGeo: String?
    /// Licence key for the tenant (equals the tenantId). Transmitted on BannerSubmission as
    /// LicenseID (PascalCase) to match the server wire contract. Nullable only for
    /// pre-licenseID config responses; the submission builder throws (invalidConfig) when it is
    /// nil/empty - a blank licence key is an unrecoverable 400, so the SDK fails fast rather than
    /// submitting an empty value.
    public let licenseID: String?
    public let container: MobileConsentContainer
    public let iab: IabConfig?
    public let gpp: GppConfig?
    /// Resolved IAB MSPA (US National) configuration. Nil for pre-MSPA payloads, and inert when present but disabled: the
    /// server ANDs every gate (an enabled config row, category-level consent, and a resolved
    /// profile supporting IAB MSPA) into `enabled`, so a disabled block is a decision, not a
    /// partial config. The Do-Not-Sell surface is shown only when `isDoNotSellEnabled`.
    public let mspa: MspaConfig?
    /// Host the config was fetched from, stamped by `HttpConsentTransport`. Never on the wire, so a
    /// CDN response cannot supply it; nil for bundled and client-built configs, which are trusted.
    /// `ConsentClient` checks `submitUrl` against it.
    public internal(set) var cdnConfigHost: String? = nil

    /// Memberwise initialiser (the custom Decodable init suppresses the synthesised one).
    public init(
        version: String,
        resolvedLanguage: String,
        submitUrl: String,
        iabEncodeUrl: String? = nil,
        gppEncodeUrl: String? = nil,
        adIdMeasurementUrl: String? = nil,
        resolvedGeo: String? = nil,
        licenseID: String? = nil,
        container: MobileConsentContainer,
        iab: IabConfig? = nil,
        gpp: GppConfig? = nil,
        mspa: MspaConfig? = nil
    ) {
        self.version = version
        self.resolvedLanguage = resolvedLanguage
        self.submitUrl = submitUrl
        self.iabEncodeUrl = iabEncodeUrl
        self.gppEncodeUrl = gppEncodeUrl
        self.adIdMeasurementUrl = adIdMeasurementUrl
        self.resolvedGeo = resolvedGeo
        self.licenseID = licenseID
        self.container = container
        self.iab = iab
        self.gpp = gpp
        self.mspa = mspa
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        resolvedLanguage = try c.decode(String.self, forKey: .resolvedLanguage)
        submitUrl = try c.decode(String.self, forKey: .submitUrl)
        // Nullable absolute write-path URLs: omitted from the wire when absent.
        iabEncodeUrl = try c.decodeIfPresent(String.self, forKey: .iabEncodeUrl)
        gppEncodeUrl = try c.decodeIfPresent(String.self, forKey: .gppEncodeUrl)
        adIdMeasurementUrl = try c.decodeIfPresent(String.self, forKey: .adIdMeasurementUrl)
        resolvedGeo = try c.decodeIfPresent(String.self, forKey: .resolvedGeo)
        licenseID = try c.decodeIfPresent(String.self, forKey: .licenseID)
        container = try c.decode(MobileConsentContainer.self, forKey: .container)
        iab = try c.decodeIfPresent(IabConfig.self, forKey: .iab)
        gpp = try c.decodeIfPresent(GppConfig.self, forKey: .gpp)
        mspa = try c.decodeIfPresent(MspaConfig.self, forKey: .mspa)
    }

    enum CodingKeys: String, CodingKey {
        case version, resolvedLanguage, submitUrl
        case iabEncodeUrl, gppEncodeUrl, adIdMeasurementUrl
        case resolvedGeo, licenseID, container, iab, gpp, mspa
    }
}

/// US privacy (GPP) configuration block.
public struct GppConfig: Codable, Sendable {
    public let sections: [String]

    /// Explicit public initialiser: the synthesised memberwise one is internal, so without this a
    /// host (or a test in another module) can decode a `GppConfig` but not construct one.
    public init(sections: [String]) {
        self.sections = sections
    }
}

/// Resolved IAB MSPA (US National) configuration. Field-for-field across all producers, so they
/// stay interchangeable.
///
/// The three `*OptOut` fields are **category keys, not values**: they name the container category
/// whose consent drives each usnat opt-out axis. `GppOptOutMapper` turns them plus the live
/// decision map into the actual opt-out booleans. Nil means Not Applicable for that axis.
///
/// The notice and mode fields are trits following the IAB MSPA US National spec: 0 = Not
/// Applicable, 1 = Yes, 2 = No. Every field defaults so a partial or pre-MSPA payload still
/// decodes.
public struct MspaConfig: Codable, Sendable, Equatable {
    /// AND of every server-side gate. When false the block is inert and no MSPA data is emitted.
    public let enabled: Bool
    public let cmpId: Int
    /// Category key whose consent drives the sale opt-out axis. Nil = Not Applicable.
    public let saleOptOut: String?
    /// Category key whose consent drives the sharing opt-out axis. Nil = Not Applicable.
    public let sharingOptOut: String?
    /// Category key whose consent drives the targeted-advertising opt-out axis (usnat only; the
    /// usca section has no such axis). Nil = Not Applicable.
    public let targetedAdvertisingOptOut: String?
    public let sharingNotice: Int
    public let saleOptOutNotice: Int
    public let sharingOptOutNotice: Int
    public let targetedAdvertisingOptOutNotice: Int
    public let sensitiveDataProcessingOptOutNotice: Int
    public let sensitiveDataLimitUseNotice: Int
    public let mspaCoveredTransaction: Int
    public let mspaOptOutOptionMode: Int
    public let mspaServiceProviderMode: Int

    public init(
        enabled: Bool = false,
        cmpId: Int = 0,
        saleOptOut: String? = nil,
        sharingOptOut: String? = nil,
        targetedAdvertisingOptOut: String? = nil,
        sharingNotice: Int = 0,
        saleOptOutNotice: Int = 0,
        sharingOptOutNotice: Int = 0,
        targetedAdvertisingOptOutNotice: Int = 0,
        sensitiveDataProcessingOptOutNotice: Int = 0,
        sensitiveDataLimitUseNotice: Int = 0,
        mspaCoveredTransaction: Int = 0,
        mspaOptOutOptionMode: Int = 0,
        mspaServiceProviderMode: Int = 0
    ) {
        self.enabled = enabled
        self.cmpId = cmpId
        self.saleOptOut = saleOptOut
        self.sharingOptOut = sharingOptOut
        self.targetedAdvertisingOptOut = targetedAdvertisingOptOut
        self.sharingNotice = sharingNotice
        self.saleOptOutNotice = saleOptOutNotice
        self.sharingOptOutNotice = sharingOptOutNotice
        self.targetedAdvertisingOptOutNotice = targetedAdvertisingOptOutNotice
        self.sensitiveDataProcessingOptOutNotice = sensitiveDataProcessingOptOutNotice
        self.sensitiveDataLimitUseNotice = sensitiveDataLimitUseNotice
        self.mspaCoveredTransaction = mspaCoveredTransaction
        self.mspaOptOutOptionMode = mspaOptOutOptionMode
        self.mspaServiceProviderMode = mspaServiceProviderMode
    }

    /// Every field defaults, so a payload omitting any of them still decodes.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        cmpId = try c.decodeIfPresent(Int.self, forKey: .cmpId) ?? 0
        saleOptOut = try c.decodeIfPresent(String.self, forKey: .saleOptOut)
        sharingOptOut = try c.decodeIfPresent(String.self, forKey: .sharingOptOut)
        targetedAdvertisingOptOut = try c.decodeIfPresent(String.self, forKey: .targetedAdvertisingOptOut)
        sharingNotice = try c.decodeIfPresent(Int.self, forKey: .sharingNotice) ?? 0
        saleOptOutNotice = try c.decodeIfPresent(Int.self, forKey: .saleOptOutNotice) ?? 0
        sharingOptOutNotice = try c.decodeIfPresent(Int.self, forKey: .sharingOptOutNotice) ?? 0
        targetedAdvertisingOptOutNotice = try c.decodeIfPresent(Int.self, forKey: .targetedAdvertisingOptOutNotice) ?? 0
        sensitiveDataProcessingOptOutNotice = try c.decodeIfPresent(Int.self, forKey: .sensitiveDataProcessingOptOutNotice) ?? 0
        sensitiveDataLimitUseNotice = try c.decodeIfPresent(Int.self, forKey: .sensitiveDataLimitUseNotice) ?? 0
        mspaCoveredTransaction = try c.decodeIfPresent(Int.self, forKey: .mspaCoveredTransaction) ?? 0
        mspaOptOutOptionMode = try c.decodeIfPresent(Int.self, forKey: .mspaOptOutOptionMode) ?? 0
        mspaServiceProviderMode = try c.decodeIfPresent(Int.self, forKey: .mspaServiceProviderMode) ?? 0
    }
}

public extension MobileConfigResponseV1 {
    /// Whether the Do-Not-Sell surface should be shown: true only when the resolved MSPA block is
    /// present AND enabled AND there are GPP sections to render. Suppresses the surface when MSPA
    /// is absent or explicitly disabled.
    var isDoNotSellEnabled: Bool { mspa?.enabled == true && gpp != nil }
}

/// IAB TCF config block.
public struct IabConfig: Codable, Sendable {
    public let cmpId: Int
    public let cmpVersion: Int
    public let publisherCountryCode: String
    public let consentLanguage: String
    public let vendorListVersion: Int
    public let gvl: IabGvl
    /// Google Ad Technology Providers (ATPs) for the Additional Consent string, keyed by
    /// string id like the GVL maps. A sibling of `gvl`, never a GVL key: ATPs are by definition
    /// NOT IAB GVL vendors. Defaults to empty when omitted (pre-ATP payloads, or an ATP fetch
    /// failure on the server); the vendor-list ATP section renders only when non-empty.
    public let googleAtpProviders: [String: GoogleAtpProvider]
    /// Localised "Purposes" section metadata. Nil when the tenant authored none, in which case the
    /// SDK falls back to its UiCopy registry. The purpose LIST itself comes from `gvl.purposes` -
    /// these blocks carry only the section chrome.
    public let purposes: IabPurposesDto?
    /// Localised "Features" section metadata; see `purposes`.
    public let features: IabFeaturesDto?
    /// Localised "Special Purposes" section metadata; see `purposes`.
    public let specialPurposes: IabSpecialPurposesDto?
    /// Localised "Special Features" section metadata; see `purposes`.
    public let specialFeatures: IabSpecialFeaturesDto?
    /// Localised "Vendors" section metadata; see `purposes`.
    public let vendors: IabVendorsDto?

    /// Memberwise initialiser (the custom Decodable init suppresses the synthesised one).
    public init(
        cmpId: Int,
        cmpVersion: Int,
        publisherCountryCode: String,
        consentLanguage: String,
        vendorListVersion: Int,
        gvl: IabGvl,
        googleAtpProviders: [String: GoogleAtpProvider] = [:],
        purposes: IabPurposesDto? = nil,
        features: IabFeaturesDto? = nil,
        specialPurposes: IabSpecialPurposesDto? = nil,
        specialFeatures: IabSpecialFeaturesDto? = nil,
        vendors: IabVendorsDto? = nil
    ) {
        self.cmpId = cmpId
        self.cmpVersion = cmpVersion
        self.publisherCountryCode = publisherCountryCode
        self.consentLanguage = consentLanguage
        self.vendorListVersion = vendorListVersion
        self.gvl = gvl
        self.googleAtpProviders = googleAtpProviders
        self.purposes = purposes
        self.features = features
        self.specialPurposes = specialPurposes
        self.specialFeatures = specialFeatures
        self.vendors = vendors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cmpId = try c.decode(Int.self, forKey: .cmpId)
        cmpVersion = try c.decode(Int.self, forKey: .cmpVersion)
        publisherCountryCode = try c.decode(String.self, forKey: .publisherCountryCode)
        consentLanguage = try c.decode(String.self, forKey: .consentLanguage)
        vendorListVersion = try c.decode(Int.self, forKey: .vendorListVersion)
        gvl = try c.decode(IabGvl.self, forKey: .gvl)
        googleAtpProviders = try c.decodeIfPresent([String: GoogleAtpProvider].self, forKey: .googleAtpProviders) ?? [:]
        purposes = try c.decodeIfPresent(IabPurposesDto.self, forKey: .purposes)
        features = try c.decodeIfPresent(IabFeaturesDto.self, forKey: .features)
        specialPurposes = try c.decodeIfPresent(IabSpecialPurposesDto.self, forKey: .specialPurposes)
        specialFeatures = try c.decodeIfPresent(IabSpecialFeaturesDto.self, forKey: .specialFeatures)
        vendors = try c.decodeIfPresent(IabVendorsDto.self, forKey: .vendors)
    }

    enum CodingKeys: String, CodingKey {
        case cmpId, cmpVersion, publisherCountryCode, consentLanguage, vendorListVersion, gvl,
             googleAtpProviders, purposes, features, specialPurposes, specialFeatures, vendors
    }
}

// ---------------------------------------------------------------------------
// Authored IAB preference-centre copy.
//
// These blocks sit alongside `gvl` in the served `iab` object and carry SECTION CHROME only: the
// item lists always come from the GVL. Each block also carries a `data` array on the wire (the
// tenant's resolved item list) which these types deliberately do not decode - the SDK renders from
// the GVL so that what it displays and what it encodes cannot disagree.
//
// Only the `title` fields are rendered today, matching the Kotlin SDK. The remaining fields are
// decoded for cross-language contract parity and are not yet displayed on either platform.
// ---------------------------------------------------------------------------

/// Localised column headers for the per-vendor disclosures table. Nil fields fall back to the
/// SDK's own labels.
public struct IabDisclosuresHeadersDto: Codable, Sendable, Equatable {
    public let categories: String?
    public let domain: String?
    public let type: String?
    public let retention: String?

    public init(categories: String? = nil, domain: String? = nil, type: String? = nil, retention: String? = nil) {
        self.categories = categories
        self.domain = domain
        self.type = type
        self.retention = retention
    }
}

/// "Purposes" section metadata. The purpose list is rendered from `IabGvl.purposes`.
public struct IabPurposesDto: Codable, Sendable, Equatable {
    public let title: String
    public let body: String
    /// Heading for the GVL v3 purpose illustrations disclosure. Decode-only today.
    public let illustrationsTitle: String?

    public init(title: String, body: String, illustrationsTitle: String? = nil) {
        self.title = title
        self.body = body
        self.illustrationsTitle = illustrationsTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        // Authored as an empty string by real containers, and absent in older ones; neither is an
        // error, so it defaults rather than failing the whole config decode.
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        illustrationsTitle = try c.decodeIfPresent(String.self, forKey: .illustrationsTitle)
    }
}

/// "Features" section metadata. The feature list is rendered from `IabGvl.features`.
public struct IabFeaturesDto: Codable, Sendable, Equatable {
    public let title: String

    public init(title: String) { self.title = title }
}

/// "Special Purposes" section metadata. The list is rendered from `IabGvl.specialPurposes`.
public struct IabSpecialPurposesDto: Codable, Sendable, Equatable {
    public let title: String

    public init(title: String) { self.title = title }
}

/// "Special Features" section metadata. The list is rendered from `IabGvl.specialFeatures`.
public struct IabSpecialFeaturesDto: Codable, Sendable, Equatable {
    public let title: String

    public init(title: String) { self.title = title }
}

/// "Vendors" section metadata, plus labels for the per-vendor detail rows. The vendor list is
/// rendered from `IabGvl.vendors`.
public struct IabVendorsDto: Codable, Sendable, Equatable {
    public let title: String
    public let body: String
    public let purposesTitle: String
    public let featuresTitle: String
    public let specialPurposesTitle: String
    public let dataRetentionTitle: String
    public let disclosuresTitle: String
    public let dataDeclarationTitle: String?
    public let specialFeaturesTitle: String?
    public let vendorConsentLabel: String?
    public let disclosuresHeaders: IabDisclosuresHeadersDto?

    public init(
        title: String,
        body: String = "",
        purposesTitle: String = "",
        featuresTitle: String = "",
        specialPurposesTitle: String = "",
        dataRetentionTitle: String = "",
        disclosuresTitle: String = "",
        dataDeclarationTitle: String? = nil,
        specialFeaturesTitle: String? = nil,
        vendorConsentLabel: String? = nil,
        disclosuresHeaders: IabDisclosuresHeadersDto? = nil
    ) {
        self.title = title
        self.body = body
        self.purposesTitle = purposesTitle
        self.featuresTitle = featuresTitle
        self.specialPurposesTitle = specialPurposesTitle
        self.dataRetentionTitle = dataRetentionTitle
        self.disclosuresTitle = disclosuresTitle
        self.dataDeclarationTitle = dataDeclarationTitle
        self.specialFeaturesTitle = specialFeaturesTitle
        self.vendorConsentLabel = vendorConsentLabel
        self.disclosuresHeaders = disclosuresHeaders
    }

    /// Only `title` is required. The Kotlin model marks the other five strings non-null, but they
    /// are section labels rather than data: a container that omits one should render the SDK's own
    /// label, not fail to parse and take the entire IAB flow down with it.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        purposesTitle = try c.decodeIfPresent(String.self, forKey: .purposesTitle) ?? ""
        featuresTitle = try c.decodeIfPresent(String.self, forKey: .featuresTitle) ?? ""
        specialPurposesTitle = try c.decodeIfPresent(String.self, forKey: .specialPurposesTitle) ?? ""
        dataRetentionTitle = try c.decodeIfPresent(String.self, forKey: .dataRetentionTitle) ?? ""
        disclosuresTitle = try c.decodeIfPresent(String.self, forKey: .disclosuresTitle) ?? ""
        dataDeclarationTitle = try c.decodeIfPresent(String.self, forKey: .dataDeclarationTitle)
        specialFeaturesTitle = try c.decodeIfPresent(String.self, forKey: .specialFeaturesTitle)
        vendorConsentLabel = try c.decodeIfPresent(String.self, forKey: .vendorConsentLabel)
        disclosuresHeaders = try c.decodeIfPresent(IabDisclosuresHeadersDto.self, forKey: .disclosuresHeaders)
    }
}

/// A Google Ad Technology Provider (ATP) disclosed for the Additional Consent string.
/// Sourced from Google's published ATP list, not from the GVL.
public struct GoogleAtpProvider: Codable, Sendable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

/// The subset of the Global Vendor List the mobile UI renders from. Maps keyed by string id.
public struct IabGvl: Codable, Sendable {
    public let purposes: [String: IabPurpose]
    public let specialFeatures: [String: IabPurpose]
    public let vendors: [String: IabVendor]
    /// GVL v3 data categories (id -> name), referenced by vendors' dataDeclaration ids.
    /// Defaults to empty when omitted (backward compatibility).
    public let dataCategories: [String: IabPurpose]
    /// GVL v3 features (id -> name), declared by vendors' features ids.
    /// Defaults to empty when omitted (backward compatibility).
    public let features: [String: IabPurpose]
    /// GVL v3 special purposes (id -> name), declared by vendors' specialPurposes ids.
    /// Defaults to empty when omitted (backward compatibility).
    public let specialPurposes: [String: IabPurpose]
    /// GVL v3 stacks (id -> grouped purpose/special-feature ids).
    /// Defaults to empty when omitted (backward compatibility).
    public let stacks: [String: IabStack]

    /// Memberwise initialiser (the custom Decodable init suppresses the synthesised one).
    public init(
        purposes: [String: IabPurpose],
        specialFeatures: [String: IabPurpose],
        vendors: [String: IabVendor],
        dataCategories: [String: IabPurpose] = [:],
        features: [String: IabPurpose] = [:],
        specialPurposes: [String: IabPurpose] = [:],
        stacks: [String: IabStack] = [:]
    ) {
        self.purposes = purposes
        self.specialFeatures = specialFeatures
        self.vendors = vendors
        self.dataCategories = dataCategories
        self.features = features
        self.specialPurposes = specialPurposes
        self.stacks = stacks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        purposes = try c.decode([String: IabPurpose].self, forKey: .purposes)
        specialFeatures = try c.decode([String: IabPurpose].self, forKey: .specialFeatures)
        vendors = try c.decode([String: IabVendor].self, forKey: .vendors)
        dataCategories = try c.decodeIfPresent([String: IabPurpose].self, forKey: .dataCategories) ?? [:]
        features = try c.decodeIfPresent([String: IabPurpose].self, forKey: .features) ?? [:]
        specialPurposes = try c.decodeIfPresent([String: IabPurpose].self, forKey: .specialPurposes) ?? [:]
        stacks = try c.decodeIfPresent([String: IabStack].self, forKey: .stacks) ?? [:]
    }

    enum CodingKeys: String, CodingKey {
        case purposes, specialFeatures, vendors, dataCategories, features, specialPurposes, stacks
    }
}

/// A GVL v3 stack: a published grouping of purposes and special features the first layer may
/// present as one parent item (typed vendor-count extension). The id lists default to empty
/// when omitted, matching the Kotlin model.
public struct IabStack: Codable, Sendable {
    public let id: Int
    public let name: String
    public let description: String
    public let purposes: [Int]
    public let specialFeatures: [Int]

    /// Memberwise initialiser (the custom Decodable init suppresses the synthesised one).
    public init(
        id: Int,
        name: String,
        description: String,
        purposes: [Int] = [],
        specialFeatures: [Int] = []
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.purposes = purposes
        self.specialFeatures = specialFeatures
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decode(String.self, forKey: .description)
        purposes = try c.decodeIfPresent([Int].self, forKey: .purposes) ?? []
        specialFeatures = try c.decodeIfPresent([Int].self, forKey: .specialFeatures) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, purposes, specialFeatures
    }
}

/// A GVL purpose or special feature (same id/name/description shape). The GVL v3 illustrations
/// (concrete real-world examples surfaced on the second layer) default to empty when
/// omitted, matching the Kotlin model.
public struct IabPurpose: Codable, Sendable {
    public let id: Int
    public let name: String
    public let description: String
    public let illustrations: [String]

    /// Memberwise initialiser (the custom Decodable init suppresses the synthesised one).
    public init(
        id: Int,
        name: String,
        description: String,
        illustrations: [String] = []
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.illustrations = illustrations
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decode(String.self, forKey: .description)
        illustrations = try c.decodeIfPresent([String].self, forKey: .illustrations) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, illustrations
    }
}

/// A GVL vendor and the purpose/feature ids it declares, plus the GVL v3 vendor-disclosure
/// fields the TCF v2.2 vendor UI surfaces. The id lists default to empty and the
/// disclosure fields to nil when omitted, matching the Kotlin model.
public struct IabVendor: Codable, Sendable {
    public let id: Int
    public let name: String
    public let purposes: [Int]
    public let legIntPurposes: [Int]
    public let specialFeatures: [Int]
    // GVL v3 feature/special-purpose declarations. Default to empty when omitted, mirroring
    // dataDeclaration below.
    public let features: [Int]
    public let specialPurposes: [Int]
    public let policyUrl: String?
    public let legitimateInterestUrl: String?
    public let stdRetention: Int?
    public let dataDeclaration: [Int]
    public let deviceStorageDisclosureUrl: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        purposes = try c.decodeIfPresent([Int].self, forKey: .purposes) ?? []
        legIntPurposes = try c.decodeIfPresent([Int].self, forKey: .legIntPurposes) ?? []
        specialFeatures = try c.decodeIfPresent([Int].self, forKey: .specialFeatures) ?? []
        features = try c.decodeIfPresent([Int].self, forKey: .features) ?? []
        specialPurposes = try c.decodeIfPresent([Int].self, forKey: .specialPurposes) ?? []
        policyUrl = try c.decodeIfPresent(String.self, forKey: .policyUrl)
        legitimateInterestUrl = try c.decodeIfPresent(String.self, forKey: .legitimateInterestUrl)
        stdRetention = try c.decodeIfPresent(Int.self, forKey: .stdRetention)
        dataDeclaration = try c.decodeIfPresent([Int].self, forKey: .dataDeclaration) ?? []
        deviceStorageDisclosureUrl = try c.decodeIfPresent(String.self, forKey: .deviceStorageDisclosureUrl)
    }
}

/// Biometric consent gating configuration. `mode` is SYMMETRIC by
/// design: "resurface" gates re-opening the consent settings surface; "decisions" gates every
/// decision capture (grant and withdraw alike); "off" (or a nil
/// block) disables gating. The SDKs consume only the OS verdict, never biometric data.
public struct MobileBiometricGating: Codable, Sendable {
    public let mode: String
    public let allowDeviceCredentialFallback: Bool

    public init(mode: String, allowDeviceCredentialFallback: Bool = true) {
        self.mode = mode
        self.allowDeviceCredentialFallback = allowDeviceCredentialFallback
    }

    enum CodingKeys: String, CodingKey { case mode, allowDeviceCredentialFallback }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decode(String.self, forKey: .mode)
        allowDeviceCredentialFallback = try c.decodeIfPresent(Bool.self, forKey: .allowDeviceCredentialFallback) ?? true
    }
}

/// App Tracking Transparency prompt configuration (iOS-only surface; the block is null on
/// Android). Copy is served from the container so prompts are tenant-configurable server-side
/// The pre-prompt shows before the native ATT dialog has
/// ever been requested; the post-prompt shows once the status is determined, since iOS
/// presents the native dialog only once, and deep-links to device Settings instead.
public struct MobileAttConfig: Codable, Sendable {
    public let prePromptTitle: String
    public let prePromptBody: String
    public let prePromptContinueLabel: String
    public let prePromptCancelLabel: String
    public let postPromptTitle: String
    public let postPromptBody: String
    public let postPromptSettingsLabel: String
    /// Category whose consent follows the ATT outcome: denied/restricted forces it off,
    /// authorized lets it follow prior consent or the default model. Optional - copy can be
    /// served without linking a category.
    public let linkedCategoryId: String?

    public init(
        prePromptTitle: String,
        prePromptBody: String,
        prePromptContinueLabel: String,
        prePromptCancelLabel: String,
        postPromptTitle: String,
        postPromptBody: String,
        postPromptSettingsLabel: String,
        linkedCategoryId: String? = nil
    ) {
        self.prePromptTitle = prePromptTitle
        self.prePromptBody = prePromptBody
        self.prePromptContinueLabel = prePromptContinueLabel
        self.prePromptCancelLabel = prePromptCancelLabel
        self.postPromptTitle = postPromptTitle
        self.postPromptBody = postPromptBody
        self.postPromptSettingsLabel = postPromptSettingsLabel
        self.linkedCategoryId = linkedCategoryId
    }
}

/// Consent container configuration. consentModel: optIn | optOut | noticeOnly | none;
/// consentLevel: categories | services (plural, aligned with the web wire; kept as String, matching Kotlin).
///
/// Backward-compatible defaults (custom decoding, matching the Kotlin model exactly):
/// configVersion = 0, useIabTcf = false, useUsGpp = false when omitted, so fixtures and
/// older server responses that predate those fields parse unchanged.
public struct MobileConsentContainer: Codable, Sendable {
    public let containerId: String
    public let consentModel: String
    public let consentLevel: String
    public let consentExpiryDays: Int
    public let defaultConsent: [String: String]
    public let languages: [String]
    public let defaultLanguageCode: String
    public let consentStructureGuid: String
    public let configVersion: Int
    public let theme: MobileThemeTokens
    public let categories: [MobileConsentCategory]
    public let att: MobileAttConfig?
    /// tenant copy overrides for SDK UI surfaces, served
    /// language-resolved. Flat map keyed by the documented registry (see UiCopy in
    /// SyrenisConsentUI); the SDK falls back to built-in defaults per key. Nil when the tenant
    /// has no overrides.
    public let uiCopy: [String: String]?
    /// Biometric consent gating; nil when the tenant does not gate.
    public let biometricGating: MobileBiometricGating?
    public let useIabTcf: Bool
    public let useUsGpp: Bool
    /// Server-driven consent signal configuration: how consent vehicle states map
    /// to Google Consent Mode signals and GTM events. Nil when the container carries no block.
    ///
    /// A nil (or empty-triggers) config means NO signals are emitted at all. There is deliberately
    /// no hardcoded category fallback: the fallback in `ConsentSignalMapper.map` keys off
    /// "analytics" / "marketing", which server-driven containers do not use - their decisions are
    /// keyed by category GUID - so falling back would emit confidently wrong values instead of
    /// none. Matches the web banner (no matrixTriggers, no emission) and the Kotlin
    /// `MobileConsentContainer.consentSignals`.
    public let consentSignals: MobileConsentSignalsConfig?
    /// Layer 1 (banner) configuration: authored title, body and BUTTONS. Nil when the
    /// container has no banner configured, in which case the SDK cannot render layer 1 and the flow
    /// fails rather than inventing a surface.
    public let banner: MobileLayerOneDto?
    /// Preference centre (layer 2) configuration. Nil when none is configured.
    public let preferenceCenter: MobilePreferenceCenterDto?
    /// Imprint (legal notice) URL, rendered when the surface's `showImprint` is set.
    public let imprintUrl: String?
    /// Privacy policy URL, rendered when the surface's `showPrivacyPolicy` is set.
    public let privacyPolicyUrl: String?
    /// Granularity of the preference centre's toggles: "categories" or "services". Defaults to
    /// "categories", the safer of the two, since a services-level surface for a categories-level
    /// container would expose vehicles the tenant never meant to be individually switchable.
    public let detailLevel: String
    /// Headless mode: the SDK renders no built-in UI and the host drives its own surfaces from the
    /// authored config, calling `recordDecision` directly.
    public let headless: Bool

    /// Memberwise initialiser (the custom Decodable init suppresses the synthesised one).
    public init(
        containerId: String,
        consentModel: String,
        consentLevel: String,
        consentExpiryDays: Int,
        defaultConsent: [String: String],
        languages: [String],
        defaultLanguageCode: String,
        consentStructureGuid: String,
        configVersion: Int = 0,
        theme: MobileThemeTokens,
        categories: [MobileConsentCategory],
        att: MobileAttConfig? = nil,
        uiCopy: [String: String]? = nil,
        biometricGating: MobileBiometricGating? = nil,
        useIabTcf: Bool = false,
        useUsGpp: Bool = false,
        consentSignals: MobileConsentSignalsConfig? = nil,
        banner: MobileLayerOneDto? = nil,
        preferenceCenter: MobilePreferenceCenterDto? = nil,
        imprintUrl: String? = nil,
        privacyPolicyUrl: String? = nil,
        detailLevel: String = "categories",
        headless: Bool = false
    ) {
        self.containerId = containerId
        self.consentModel = consentModel
        self.consentLevel = consentLevel
        self.consentExpiryDays = consentExpiryDays
        self.defaultConsent = defaultConsent
        self.languages = languages
        self.defaultLanguageCode = defaultLanguageCode
        self.consentStructureGuid = consentStructureGuid
        self.configVersion = configVersion
        self.theme = theme
        self.categories = categories
        self.att = att
        self.uiCopy = uiCopy
        self.biometricGating = biometricGating
        self.useIabTcf = useIabTcf
        self.useUsGpp = useUsGpp
        self.consentSignals = consentSignals
        self.banner = banner
        self.preferenceCenter = preferenceCenter
        self.imprintUrl = imprintUrl
        self.privacyPolicyUrl = privacyPolicyUrl
        self.detailLevel = detailLevel
        self.headless = headless
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        containerId = try c.decode(String.self, forKey: .containerId)
        consentModel = try c.decode(String.self, forKey: .consentModel)
        consentLevel = try c.decode(String.self, forKey: .consentLevel)
        consentExpiryDays = try c.decode(Int.self, forKey: .consentExpiryDays)
        defaultConsent = try c.decode([String: String].self, forKey: .defaultConsent)
        languages = try c.decode([String].self, forKey: .languages)
        defaultLanguageCode = try c.decode(String.self, forKey: .defaultLanguageCode)
        consentStructureGuid = try c.decode(String.self, forKey: .consentStructureGuid)
        configVersion = try c.decodeIfPresent(Int.self, forKey: .configVersion) ?? 0
        theme = try c.decode(MobileThemeTokens.self, forKey: .theme)
        categories = try c.decode([MobileConsentCategory].self, forKey: .categories)
        att = try c.decodeIfPresent(MobileAttConfig.self, forKey: .att)
        uiCopy = try c.decodeIfPresent([String: String].self, forKey: .uiCopy)
        biometricGating = try c.decodeIfPresent(MobileBiometricGating.self, forKey: .biometricGating)
        useIabTcf = try c.decodeIfPresent(Bool.self, forKey: .useIabTcf) ?? false
        useUsGpp = try c.decodeIfPresent(Bool.self, forKey: .useUsGpp) ?? false
        consentSignals = try c.decodeIfPresent(MobileConsentSignalsConfig.self, forKey: .consentSignals)
        banner = try c.decodeIfPresent(MobileLayerOneDto.self, forKey: .banner)
        preferenceCenter = try c.decodeIfPresent(MobilePreferenceCenterDto.self, forKey: .preferenceCenter)
        imprintUrl = try c.decodeIfPresent(String.self, forKey: .imprintUrl)
        privacyPolicyUrl = try c.decodeIfPresent(String.self, forKey: .privacyPolicyUrl)
        detailLevel = try c.decodeIfPresent(String.self, forKey: .detailLevel) ?? "categories"
        headless = try c.decodeIfPresent(Bool.self, forKey: .headless) ?? false
    }
}

// ---------------------------------------------------------------------------
// Authored consent UI.
//
// The SDK renders exactly what the server provides: button labels, order and actions all come from
// the container, so a copy change ships without an app release.
// ---------------------------------------------------------------------------

/// A button in the banner or preference centre.
///
/// - `id`: semantic identifier ("accept_all", "manage_preferences", ...).
/// - `required`: TCF requirement flag. Informational: the SDK renders every button in the array,
///   in array order, and does not use this to decide what to show.
/// - `action`: what the tap does. One of "accept_all", "reject_all", "open_preference_center",
///   "save_preferences", "acknowledge", "opt_out_sale". An unrecognised action is inert rather than
///   fatal - a newer server should not be able to crash an older SDK.
/// - `label`: display text, already language-resolved by the server.
public struct BannerButtonDto: Codable, Sendable, Equatable {
    public let id: String
    public let required: Bool
    public let action: String
    public let label: String

    public init(id: String, required: Bool, action: String, label: String) {
        self.id = id
        self.required = required
        self.action = action
        self.label = label
    }

    /// Lenient decode, for the reason set out on `MobileLayerOneDto.init(from:)`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
        action = try c.decodeIfPresent(String.self, forKey: .action) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
    }
}

/// Layer 1 (banner) configuration.
public struct MobileLayerOneDto: Codable, Sendable, Equatable {
    public let title: String
    public let body: String
    public let forceInteraction: Bool
    public let buttons: [BannerButtonDto]
    public let showClose: Bool
    public let showImprint: Bool
    public let showPrivacyPolicy: Bool

    public init(
        title: String,
        body: String,
        forceInteraction: Bool = false,
        buttons: [BannerButtonDto] = [],
        showClose: Bool = true,
        showImprint: Bool = false,
        showPrivacyPolicy: Bool = false
    ) {
        self.title = title
        self.body = body
        self.forceInteraction = forceInteraction
        self.buttons = buttons
        self.showClose = showClose
        self.showImprint = showImprint
        self.showPrivacyPolicy = showPrivacyPolicy
    }

    /// Lenient decode. The memberwise defaults above do NOT apply to a synthesized `Decodable`:
    /// Swift's synthesis ignores default values entirely and throws `keyNotFound` for any absent
    /// non-Optional key. So a served banner omitting one flag - `showPrivacyPolicy`, say - would
    /// throw inside `MobileConsentContainer`'s `decodeIfPresent(MobileLayerOneDto...)`, failing the
    /// whole `MobileConfigResponseV1` decode, and the SDK would show no consent UI at all rather
    /// than a banner with one flag wrong.
    ///
    /// `MspaConfig` and the IAB DTOs decode leniently for the same reason.
    ///
    /// `title` and `body` default to empty rather than being required, deliberately: an empty
    /// banner is visible, debuggable and still collects consent, whereas a throw here takes the
    /// container down with it. Failing loudly is the right instinct in general, but not when the
    /// blast radius is every other field on the response.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        forceInteraction = try c.decodeIfPresent(Bool.self, forKey: .forceInteraction) ?? false
        buttons = try c.decodeIfPresent([BannerButtonDto].self, forKey: .buttons) ?? []
        showClose = try c.decodeIfPresent(Bool.self, forKey: .showClose) ?? true
        showImprint = try c.decodeIfPresent(Bool.self, forKey: .showImprint) ?? false
        showPrivacyPolicy = try c.decodeIfPresent(Bool.self, forKey: .showPrivacyPolicy) ?? false
    }
}

/// Preference centre (layer 2) configuration.
public struct MobilePreferenceCenterDto: Codable, Sendable, Equatable {
    public let title: String
    public let body: String
    public let footerCopy: String
    public let buttons: [BannerButtonDto]
    public let showClose: Bool
    public let showPrivacyPolicy: Bool
    public let showImprint: Bool
    public let forceInteraction: Bool

    public init(
        title: String,
        body: String,
        footerCopy: String = "",
        buttons: [BannerButtonDto] = [],
        showClose: Bool = true,
        showPrivacyPolicy: Bool = false,
        showImprint: Bool = false,
        forceInteraction: Bool = false
    ) {
        self.title = title
        self.body = body
        self.footerCopy = footerCopy
        self.buttons = buttons
        self.showClose = showClose
        self.showPrivacyPolicy = showPrivacyPolicy
        self.showImprint = showImprint
        self.forceInteraction = forceInteraction
    }

    /// Lenient decode, for the reason set out on `MobileLayerOneDto.init(from:)`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        footerCopy = try c.decodeIfPresent(String.self, forKey: .footerCopy) ?? ""
        buttons = try c.decodeIfPresent([BannerButtonDto].self, forKey: .buttons) ?? []
        showClose = try c.decodeIfPresent(Bool.self, forKey: .showClose) ?? true
        showPrivacyPolicy = try c.decodeIfPresent(Bool.self, forKey: .showPrivacyPolicy) ?? false
        showImprint = try c.decodeIfPresent(Bool.self, forKey: .showImprint) ?? false
        forceInteraction = try c.decodeIfPresent(Bool.self, forKey: .forceInteraction) ?? false
    }
}

/// A single consent category (e.g. necessary, analytics, marketing).
public struct MobileConsentCategory: Codable, Sendable {
    public let id: String
    public let key: String
    public let name: String
    public let description: String
    /// Nil when the category is optional. Non-nil when it is always active: the toggle is locked
    /// on and the string is the badge and VoiceOver text, so a blank string locks the category
    /// without showing or announcing anything, as on web. The SDK carries no fallback copy.
    public let required: String?
    public let sortOrder: Int
    public let services: [MobileConsentService]
    /// Whether this category is in scope for a Global Privacy Control signal. Decode-only here;
    /// the consent UI consumes it. Defaults false so fixtures omitting the key parse unchanged.
    public let gpcSensitive: Bool

    public init(
        id: String,
        key: String,
        name: String,
        description: String,
        required: String?,
        sortOrder: Int,
        services: [MobileConsentService],
        gpcSensitive: Bool = false
    ) {
        self.id = id
        self.key = key
        self.name = name
        self.description = description
        self.required = required
        self.sortOrder = sortOrder
        self.services = services
        self.gpcSensitive = gpcSensitive
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        key = try c.decode(String.self, forKey: .key)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decode(String.self, forKey: .description)
        required = try c.decodeIfPresent(String.self, forKey: .required)
        sortOrder = try c.decode(Int.self, forKey: .sortOrder)
        services = try c.decode([MobileConsentService].self, forKey: .services)
        gpcSensitive = try c.decodeIfPresent(Bool.self, forKey: .gpcSensitive) ?? false
    }
}

/// A service within a consent category.
public struct MobileConsentService: Codable, Sendable {
    public let serviceId: String
    public let serviceDefinitionId: String?
    public let name: String
    public let companyName: String?
    public let privacyPolicyUrl: String?
    /// Per-service GPC scope; see `MobileConsentCategory.gpcSensitive`.
    public let gpcSensitive: Bool

    public init(
        serviceId: String,
        serviceDefinitionId: String? = nil,
        name: String,
        companyName: String? = nil,
        privacyPolicyUrl: String? = nil,
        gpcSensitive: Bool = false
    ) {
        self.serviceId = serviceId
        self.serviceDefinitionId = serviceDefinitionId
        self.name = name
        self.companyName = companyName
        self.privacyPolicyUrl = privacyPolicyUrl
        self.gpcSensitive = gpcSensitive
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serviceId = try c.decode(String.self, forKey: .serviceId)
        serviceDefinitionId = try c.decodeIfPresent(String.self, forKey: .serviceDefinitionId)
        name = try c.decode(String.self, forKey: .name)
        companyName = try c.decodeIfPresent(String.self, forKey: .companyName)
        privacyPolicyUrl = try c.decodeIfPresent(String.self, forKey: .privacyPolicyUrl)
        gpcSensitive = try c.decodeIfPresent(Bool.self, forKey: .gpcSensitive) ?? false
    }
}

// ---------------------------------------------------------------------------
// Server-driven consent signalling.
//
// NOTE: customTags is intentionally absent - the mobile SDKs do not execute tenant-authored
// JavaScript. Mirrors the same omission in the Kotlin contract.
// ---------------------------------------------------------------------------

/// Server-driven consent signal configuration: how consent vehicle states map to Google Consent
/// Mode signals and GTM events.
///
/// - `consentStructureGuid`: the consent structure this config was authored against.
/// - `type`: granularity, "categories" or "services". Nil defaults to the container's consentLevel.
/// - `signalingMethods`: active adapters, "googleConsentMode" and/or "googleTagManager".
/// - `triggers`: vehicle-keyed trigger map. Each vehicle carries GCM and/or GTM triggers. Vehicle
///   keys are category GUIDs or service ids, NOT category keys.
public struct MobileConsentSignalsConfig: Codable, Sendable, Equatable {
    public let consentStructureGuid: String
    public let type: String?
    public let signalingMethods: [String]
    public let triggers: [String: MobileConsentVehicleTriggers]?

    public init(
        consentStructureGuid: String,
        type: String? = nil,
        signalingMethods: [String] = [],
        triggers: [String: MobileConsentVehicleTriggers]? = nil
    ) {
        self.consentStructureGuid = consentStructureGuid
        self.type = type
        self.signalingMethods = signalingMethods
        self.triggers = triggers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        consentStructureGuid = try c.decode(String.self, forKey: .consentStructureGuid)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        signalingMethods = try c.decodeIfPresent([String].self, forKey: .signalingMethods) ?? []
        triggers = try c.decodeIfPresent([String: MobileConsentVehicleTriggers].self, forKey: .triggers)
    }
}

/// Triggers for a single consent vehicle. A vehicle (category or service) can contribute to
/// multiple Consent Mode signals and fire multiple GTM events.
public struct MobileConsentVehicleTriggers: Codable, Sendable, Equatable {
    public let googleConsentMode: [MobileGoogleConsentModeTrigger]
    public let googleTagManager: [MobileGoogleTagManagerTrigger]

    public init(
        googleConsentMode: [MobileGoogleConsentModeTrigger] = [],
        googleTagManager: [MobileGoogleTagManagerTrigger] = []
    ) {
        self.googleConsentMode = googleConsentMode
        self.googleTagManager = googleTagManager
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        googleConsentMode = try c.decodeIfPresent([MobileGoogleConsentModeTrigger].self, forKey: .googleConsentMode) ?? []
        googleTagManager = try c.decodeIfPresent([MobileGoogleTagManagerTrigger].self, forKey: .googleTagManager) ?? []
    }
}

/// Consent Mode v2 signal binding. When this vehicle is granted it contributes to the named
/// signal. Multiple vehicles can contribute to one signal (N:1 AND: granted only when ALL
/// contributing vehicles are granted).
///
/// `consentType` is one of "ad_storage", "analytics_storage", "ad_user_data",
/// "ad_personalization". Any other value is authored-but-unemittable and is ignored.
public struct MobileGoogleConsentModeTrigger: Codable, Sendable, Equatable {
    public let consentType: String

    public init(consentType: String) {
        self.consentType = consentType
    }
}

/// Google Tag Manager event trigger. Fires an analytics event when the condition is met.
///
/// - `value`: the event name to fire.
/// - `trigger`: "always" (every update), "opt_in" (transition to granted), or "opt_out"
///   (transition to denied). Blank values are ignored.
public struct MobileGoogleTagManagerTrigger: Codable, Sendable, Equatable {
    public let value: String
    public let trigger: String

    public init(value: String, trigger: String) {
        self.value = value
        self.trigger = trigger
    }
}

/// Style tokens for the consent UI; these mirror the web banner's CSS custom properties.
public struct MobileThemeTokens: Codable, Sendable {
    public let primaryColor: String
    public let secondaryColor: String
    public let backgroundColor: String
    public let textColor: String
    // Integer pixels, matching the web banner's border radius; the UI converts to points.
    public let borderRadius: Int
    public let shadowLevel: String

    /// Public memberwise initialiser (the synthesised one is module-internal; hosts and the
    /// sample app construct fallback tokens).
    public init(primaryColor: String, secondaryColor: String, backgroundColor: String, textColor: String, borderRadius: Int, shadowLevel: String) {
        self.primaryColor = primaryColor
        self.secondaryColor = secondaryColor
        self.backgroundColor = backgroundColor
        self.textColor = textColor
        self.borderRadius = borderRadius
        self.shadowLevel = shadowLevel
    }
}

/// Shared parser entry point. Consumers use this rather than configuring decoders themselves.
public enum MobileContractsJson {
    /// The shared decoder, exposed like Kotlin's MobileContractsJson.json so advanced consumers
    /// can decode partial contract types with identical configuration. JSONDecoder ignores
    /// unknown keys by default, matching kotlinx ignoreUnknownKeys = true.
    public static func makeDecoder() -> JSONDecoder { JSONDecoder() }

    public static func parseConfigResponse(_ data: Data) throws -> MobileConfigResponseV1 {
        try makeDecoder().decode(MobileConfigResponseV1.self, from: data)
    }

    public static func parseContainer(_ data: Data) throws -> MobileConsentContainer {
        try makeDecoder().decode(MobileConsentContainer.self, from: data)
    }
}
