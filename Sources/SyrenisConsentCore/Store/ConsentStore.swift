import Foundation

/// The current persisted consent state. In-process state, not a wire contract. `capturedAt` is
/// the literal ISO-8601 string as captured, so it round-trips without re-formatting.
/// `configVersion` mirrors the container's version at decision time; a mismatch on the next load
/// signals a republish and forces re-consent.
///
/// `resolvedGeo`: the geo region resolved at the time of the decision (from the config response).
/// Nil when the response did not carry a geo (pre-geo payloads, a nil server response, or the field
/// was absent). Backward compatible: existing persisted JSON without the field decodes to nil.
///
/// `consentModel`: the container's consentModel string at decision time ("optIn", "optOut", etc.)
/// Persisted so needsConsent() can detect a geo-driven model change (e.g. optIn->optOut on
/// region change). Nil when absent in older persisted JSON (backward compat).
public struct StoredConsent: Equatable, Sendable {
    public let consentStructureGuid: String
    public let decisions: [String: Bool]
    public let capturedAt: String
    public let configVersion: Int
    public let resolvedGeo: String?
    public let consentModel: String?

    public init(
        consentStructureGuid: String,
        decisions: [String: Bool],
        capturedAt: String,
        configVersion: Int = 0,
        resolvedGeo: String? = nil,
        consentModel: String? = nil
    ) {
        self.consentStructureGuid = consentStructureGuid
        self.decisions = decisions
        self.capturedAt = capturedAt
        self.configVersion = configVersion
        self.resolvedGeo = resolvedGeo
        self.consentModel = consentModel
    }
}

/// Persistence seam for the consent client: the latest decision, plus the small pieces of install
/// state that outlive it (ATT status, banner-shown, resolved geo).
///
/// Offline retry is deliberately NOT here. It lives in `SubmissionQueue`.
public protocol ConsentStore: Sendable {
    func getConsent() -> StoredConsent?
    func setConsent(_ consent: StoredConsent)
    /// Clears the stored decision only. Offline retry is not cleared here: it lives in
    /// `SubmissionQueue`, because receipts, IAB encodes and GPP encodes need one shared FIFO and
    /// one shared clear.
    func clearConsent()

    /// Last-logged device ATT status (AttAuthorizationStatus rawValue), used by
    /// checkAndLogAttStatus to detect changes. iOS-only surface: the Kotlin ConsentStore mirror
    /// deliberately has no counterpart (Android has no ATT).
    func lastAttStatus() -> String?
    func setLastAttStatus(_ status: String)

    /// Whether a consent surface (banner, sheet, or preference centre) has ever been shown on
    /// this install; backs ConsentClient.bannerShownState.
    /// Like the ATT status above, this deliberately SURVIVES clearConsent: "a surface was shown"
    /// is install history - a fact about what the SDK displayed - not a revocable decision, so
    /// withdrawing consent must not rewrite it.
    func bannerShown() -> Bool
    func setBannerShown(_ shown: Bool)

    // MARK: - Geo resolution

    /// The geo region resolved at the last successful config load (last data download location).
    /// Nil when loadConfig has not succeeded yet, or the response carried no geo.
    func lastDataDownloadedLocation() -> String?
    func setLastDataDownloadedLocation(_ region: String?)

    /// The geo region resolved at the time the user last recorded a consent decision
    /// (last user consented location). Nil when no decision has been recorded, or stored consent
    /// predates geo support.
    func lastUserConsentedLocation() -> String?
    // NOTE: setLastUserConsentedLocation is NOT on the protocol; it is stamped implicitly via
    // setConsent (the resolvedGeo field on StoredConsent) to keep the write paths coupled.
}


/// In-memory ConsentStore for tests and non-persistent hosts. Not thread-safe; mirror of the
/// Kotlin InMemoryConsentStore.
public final class InMemoryConsentStore: ConsentStore, @unchecked Sendable {
    private var consent: StoredConsent?
    private var attStatus: String?
    private var bannerWasShown = false
    private var _lastDataDownloadedLocation: String?

    public init() {}

    public func getConsent() -> StoredConsent? { consent }
    public func setConsent(_ consent: StoredConsent) { self.consent = consent }
    public func clearConsent() { consent = nil }

    public func lastAttStatus() -> String? { attStatus }
    public func setLastAttStatus(_ status: String) { attStatus = status }

    public func bannerShown() -> Bool { bannerWasShown }
    public func setBannerShown(_ shown: Bool) { bannerWasShown = shown }

    public func lastDataDownloadedLocation() -> String? { _lastDataDownloadedLocation }
    public func setLastDataDownloadedLocation(_ region: String?) { _lastDataDownloadedLocation = region }

    /// The last-consented location is read from the stored consent's resolvedGeo field, matching
    /// how UserDefaultsConsentStore derives it (single source of truth: the stored decision).
    public func lastUserConsentedLocation() -> String? { consent?.resolvedGeo }
}
