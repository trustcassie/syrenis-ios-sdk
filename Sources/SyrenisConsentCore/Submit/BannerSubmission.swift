import Foundation

/// Top-level submission body sent to the banner submission endpoint.
/// Field names match the web wire contract exactly:
/// LicenseID is PascalCase (unusual but intentional), all others camelCase.
struct BannerSubmission: Encodable {
    let licenseID: String
    let visitGUID: String
    let websiteURL: String?
    let referrer: String?
    let structureId: String
    let structureVersion: Int
    let orderedNodeIds: [String]
    let timing: BannerTiming
    let consent: BannerConsent
    let metadata: BannerMetadata
    let userAgent: String?
    let geoLocation: String?
    let source: String
    let platform: String
    let sdkVersion: String
    let appId: String

    enum CodingKeys: String, CodingKey {
        case licenseID = "LicenseID"
        case visitGUID, websiteURL, referrer
        case structureId, structureVersion, orderedNodeIds
        case timing, consent, metadata
        case userAgent, geoLocation, source, platform, sdkVersion, appId
    }
}

/// Timing window for the submission: when it was submitted and (optionally) when consent expires.
struct BannerTiming: Encodable {
    /// ISO8601 UTC instant at which the decision was recorded.
    let submittedAt: String
    /// ISO8601 UTC expiry instant. Nil (omitted from JSON) when the container has no time-based
    /// expiry (consentExpiryDays <= 0).
    let expiresAt: String?

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(submittedAt, forKey: .submittedAt)
        // expiresAt is absent (not null) when nil.
        try c.encodeIfPresent(expiresAt, forKey: .expiresAt)
    }

    enum CodingKeys: String, CodingKey {
        case submittedAt, expiresAt
    }
}

/// Consent payload: the vehicle map and the optional IAB TC string.
struct BannerConsent: Encodable {
    /// Map of vehicle key to consent vehicle descriptor. Keys are category keys (for
    /// category-level containers) or service ids (for service-level containers).
    let vehicles: [String: ConsentVehicle]
    /// IAB TCF TC string. Nil (omitted) when IAB TCF is not active for this container.
    let iabTcString: String?

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vehicles, forKey: .vehicles)
        try c.encodeIfPresent(iabTcString, forKey: .iabTcString)
    }

    enum CodingKeys: String, CodingKey {
        case vehicles, iabTcString
    }
}

/// A single consent vehicle (category or service).
struct ConsentVehicle: Encodable {
    /// Display name of the category or service.
    let name: String
    /// "category" or "service".
    let type: String
    /// True when consent was granted for this vehicle.
    let granted: Bool
    /// The GUID of the parent category. Nil only when the container shape cannot supply one
    /// (should not occur in practice).
    let categoryGuid: String?

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encode(granted, forKey: .granted)
        try c.encodeIfPresent(categoryGuid, forKey: .categoryGuid)
    }

    enum CodingKeys: String, CodingKey {
        case name, type, granted, categoryGuid
    }
}

/// Banner and container metadata attached to every submission.
struct BannerMetadata: Encodable {
    /// Consent model (e.g. "optIn", "optOut", "noticeOnly").
    let mode: String
    /// Consent level ("categories" or "services").
    let level: String
    /// Container identifier.
    let containerId: String
    /// GPC signal. Nil (omitted) when GPC is not active. `Bool?` to match the Kotlin
    /// `BannerMetadata.gpcSignal`; both sides POST to the same endpoint, so the types must agree
    /// before anything starts populating this.
    let gpcSignal: Bool?
    /// Behavior profile ID. Nil (omitted): the mobile config does not carry it.
    let profile: String?
    /// Language code resolved at config fetch time.
    let languageCode: String
    /// Submission mode override. Nil (omitted) in standard flows.
    let submissionMode: String?

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encode(level, forKey: .level)
        try c.encode(containerId, forKey: .containerId)
        try c.encodeIfPresent(gpcSignal, forKey: .gpcSignal)
        try c.encodeIfPresent(profile, forKey: .profile)
        try c.encode(languageCode, forKey: .languageCode)
        try c.encodeIfPresent(submissionMode, forKey: .submissionMode)
    }

    enum CodingKeys: String, CodingKey {
        case mode, level, containerId, gpcSignal, profile, languageCode, submissionMode
    }
}
