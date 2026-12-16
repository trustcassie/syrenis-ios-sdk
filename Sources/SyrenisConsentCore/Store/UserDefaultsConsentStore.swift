import Foundation

/// UserDefaults-backed ConsentStore: the iOS analog of the Android SharedPreferencesConsentStore.
///
/// Keys: `syrenis_consent_state` (JSON-encoded StoredConsent), plus the ATT status, banner-shown
/// and last-download-location keys below. A corrupt payload reads as nil/empty (re-prompting is
/// the safe default) rather than crashing the host app.
///
/// **`syrenis_consent_pending` is purged on init.** Offline retry lives in the shared
/// `SubmissionQueue`, and nothing reads this key, so any value under it is removed rather than
/// left to sit in a user's defaults forever.
///
/// It is purged rather than migrated because it cannot be migrated faithfully: the key holds a
/// bare JSON array of receipt strings, and `PendingSubmission.categoryReceipt` needs a `submitUrl`
/// those entries do not carry.
///
/// All operations take an internal lock (the analog of the Android store's class-level LOCK):
/// the ConsentClient actor serialises ITS calls, but the store is also reachable directly by
/// hosts.
public final class UserDefaultsConsentStore: ConsentStore, @unchecked Sendable {

    private static let consentKey = "syrenis_consent_state"
    private static let attStatusKey = "syrenis_att_last_status"
    private static let bannerShownKey = "syrenis_banner_shown"
    private static let lastDataDownloadedLocationKey = "syrenis_last_data_dl_location"
    /// A key nothing reads. Retained only so it can be purged; see the type doc.
    private static let legacyPendingKey = "syrenis_consent_pending"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Cheap and idempotent: a no-op once the key is gone, which for most installs is on the
        // first construction.
        defaults.removeObject(forKey: Self.legacyPendingKey)
    }

    public func getConsent() -> StoredConsent? {
        lock.lock(); defer { lock.unlock() }
        guard let raw = defaults.string(forKey: Self.consentKey),
              let data = raw.data(using: .utf8),
              let dto = try? JSONDecoder().decode(StoredConsentDto.self, from: data) else { return nil }
        return StoredConsent(
            consentStructureGuid: dto.consentStructureGuid,
            decisions: dto.decisions,
            capturedAt: dto.capturedAt,
            configVersion: dto.configVersion ?? 0,
            resolvedGeo: dto.resolvedGeo,
            consentModel: dto.consentModel
        )
    }

    public func setConsent(_ consent: StoredConsent) {
        lock.lock(); defer { lock.unlock() }
        let dto = StoredConsentDto(
            consentStructureGuid: consent.consentStructureGuid,
            decisions: consent.decisions,
            capturedAt: consent.capturedAt,
            configVersion: consent.configVersion,
            resolvedGeo: consent.resolvedGeo,
            consentModel: consent.consentModel
        )
        // try! is deliberate: the DTO is Strings/Bools/Ints only and provably encodable; a silent
        // no-op here would mean a recorded decision that quietly fails to persist (the worse bug).
        let data = try! JSONEncoder().encode(dto)
        defaults.set(String(decoding: data, as: UTF8.self), forKey: Self.consentKey)
    }

    public func clearConsent() {
        lock.lock(); defer { lock.unlock() }
        defaults.removeObject(forKey: Self.consentKey)
    }

    public func lastAttStatus() -> String? {
        lock.lock(); defer { lock.unlock() }
        return defaults.string(forKey: Self.attStatusKey)
    }

    public func setLastAttStatus(_ status: String) {
        lock.lock(); defer { lock.unlock() }
        defaults.set(status, forKey: Self.attStatusKey)
    }

    public func bannerShown() -> Bool {
        lock.lock(); defer { lock.unlock() }
        // An absent key reads as false: no surface has been shown on this install yet.
        return defaults.bool(forKey: Self.bannerShownKey)
    }

    public func setBannerShown(_ shown: Bool) {
        lock.lock(); defer { lock.unlock() }
        defaults.set(shown, forKey: Self.bannerShownKey)
    }

    public func lastDataDownloadedLocation() -> String? {
        lock.lock(); defer { lock.unlock() }
        return defaults.string(forKey: Self.lastDataDownloadedLocationKey)
    }

    public func setLastDataDownloadedLocation(_ region: String?) {
        lock.lock(); defer { lock.unlock() }
        if let region {
            defaults.set(region, forKey: Self.lastDataDownloadedLocationKey)
        } else {
            defaults.removeObject(forKey: Self.lastDataDownloadedLocationKey)
        }
    }

    /// The last-consented location is derived from the stored consent's resolvedGeo field.
    public func lastUserConsentedLocation() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let raw = defaults.string(forKey: Self.consentKey),
              let data = raw.data(using: .utf8),
              let dto = try? JSONDecoder().decode(StoredConsentDto.self, from: data) else { return nil }
        return dto.resolvedGeo
    }

    private struct StoredConsentDto: Codable {
        let consentStructureGuid: String
        let decisions: [String: Bool]
        let capturedAt: String
        let configVersion: Int?
        /// Backward compatible: nil when absent in older persisted JSON.
        let resolvedGeo: String?
        /// Backward compatible: nil when absent in older persisted JSON.
        let consentModel: String?
    }
}
