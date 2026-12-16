import Foundation

/// One US GPP section's opt-out decision. targetedAdvertisingOptOut only applies to usnat;
/// the usca wire body never carries it (no such GPP field for California).
public struct UsSectionDecision: Sendable, Equatable {
    public let saleOptOut: Bool
    public let sharingOptOut: Bool
    public let targetedAdvertisingOptOut: Bool

    public init(saleOptOut: Bool, sharingOptOut: Bool, targetedAdvertisingOptOut: Bool = false) {
        self.saleOptOut = saleOptOut
        self.sharingOptOut = sharingOptOut
        self.targetedAdvertisingOptOut = targetedAdvertisingOptOut
    }
}

/// A US-privacy GPP decision. Nil sections are omitted from the wire body entirely; gpc is sent
/// unconditionally as a top-level boolean.
public struct GppDecision: Sendable, Equatable {
    public let usnat: UsSectionDecision?
    public let usca: UsSectionDecision?
    public let gpc: Bool

    public init(usnat: UsSectionDecision? = nil, usca: UsSectionDecision? = nil, gpc: Bool = false) {
        self.usnat = usnat
        self.usca = usca
        self.gpc = gpc
    }
}

/// Outcome of a GppEmitter.emitGpp call. Keys are String-to-String: the in-app GPP spec stores
/// every IABGPP_*/IABUSPrivacy key as String (numeric encoder values are stringified).
public enum GppEmitResult: Sendable {
    case written([String: String])
    case queued
    case encoderError(Int?)
    /// Consent was cleared (`clearPersistedKeys`, or a queue `clear()` for a queued result) while
    /// the encode was in flight. Nothing was written or queued: the decision predates the clear.
    case superseded
}

/// Encodes a US-privacy GPP decision server-side (POST /mobile/v1/gpp/encode) and
/// persists the returned IABGPP_* / IABUSPrivacy_* keys to UserDefaults. Structural twin of
/// IabEmitter; the differences are the endpoint path, the response key ("gppKeys"), the queue
/// key, and STRING-ONLY persistence - the in-app GPP spec mandates String for every key (a
/// non-String value breaks ad SDKs reading via string getters).
///
/// Reuses the IabEncodeTransport seam: the two encode calls have an identical contract, so the
/// Swift side shares one protocol where Android declares a structural twin.
public final class GppEmitter: @unchecked Sendable {

    private let transport: IabEncodeTransport
    private let defaults: UserDefaults
    private let lock = NSLock()
    /// Bumped by `clearPersistedKeys`; see `IabEmitter.clearGeneration`.
    private var clearGeneration = 0

    /// Offline retry lives in the shared queue.
    private let queue: SubmissionQueue

    public init(
        transport: IabEncodeTransport = HttpIabEncodeTransport(),
        defaults: UserDefaults = .standard,
        queue: SubmissionQueue? = nil
    ) {
        self.transport = transport
        self.defaults = defaults
        self.queue = queue ?? UserDefaultsSubmissionQueue(defaults: defaults)
    }

    /// Test-only seam: the suite this emitter persists IABGPP_*/IABUSPrivacy_* keys to. See
    /// `IabEmitter.defaultsForTesting`.
    var defaultsForTesting: UserDefaults { defaults }

    /// Encode `decision` for `containerId` against the ABSOLUTE `encodeUrl` (regional
    /// host model: the config response carries the write-path URL on a different regional host;
    /// the SDK uses it verbatim and never concatenates its config base URL).
    ///
    /// GRACEFUL SKIP: when `encodeUrl` is nil or empty (GPP encode off / config-only deployment),
    /// the call no-ops and returns `.encoderError(nil)` (nothing written, no status) - never a
    /// crash, never a concatenated base URL.
    /// - Parameter mspa: the container's resolved MSPA block. When non-nil AND enabled, the
    ///   request carries a top-level `mspa` object of mode flags and notice trits; a nil or
    ///   disabled block omits it entirely. Mirrors the
    ///   Kotlin `emitGpp(..., mspa:)`.
    public func emitGpp(
        containerId: String,
        encodeUrl: String?,
        decision: GppDecision,
        mspa: MspaConfig? = nil
    ) async -> GppEmitResult {
        guard let url = encodeUrl, !url.isEmpty else { return .encoderError(nil) }
        let requestJson = Self.buildRequestJson(containerId: containerId, decision: decision, mspa: mspa)
        let generation = currentClearGeneration()
        let queueEpoch = queue.currentEpoch()

        let response: IabEncodeResponse
        do {
            response = try await transport.encode(url: url, decisionJson: requestJson)
        } catch is URLError {
            // Offline: hand it to the shared queue.
            guard queue.enqueueIfEpochMatches(.gppEncode(encodeUrl: url, requestJson: requestJson), expectedEpoch: queueEpoch) else {
                return .superseded
            }
            // Arm the background drain - see the equivalent in IabEmitter.
            BackgroundDrain.schedule()
            return .queued
        } catch {
            return .encoderError(nil)
        }

        // Classify rather than treating every non-2xx alike. A 5xx is a transient encoder
        // outage, so it is queued for retry: otherwise the IABGPP_*/IABUSPrivacy_* keys would
        // stay unwritten and an ad SDK reading them would see no signal rather than the user's
        // opt-out. GppConsentSink, which is in the default chain from SyrenisConsent.client,
        // discards this result entirely, so nothing downstream would retry it either.
        //
        // performQueuedEncode below classifies 5xx as retryable too. A 4xx stays permanent:
        // requeueing it would never succeed and would block the FIFO behind it.
        if case .retry = ReceiptSubmitOutcome.classify(status: response.statusCode) {
            guard queue.enqueueIfEpochMatches(.gppEncode(encodeUrl: url, requestJson: requestJson), expectedEpoch: queueEpoch) else {
                return .superseded
            }
            BackgroundDrain.schedule()
            return .queued
        }
        guard (200...299).contains(response.statusCode) else { return .encoderError(response.statusCode) }
        guard let keys = Self.parseGppKeys(response.body) else { return .encoderError(response.statusCode) }
        guard writeKeys(keys, ifGeneration: generation) else { return .superseded }
        return .written(keys)
    }

    /// Perform one queued GPP encode and classify the outcome.
    ///
    /// Called by the `SubmissionHandler` conformance.
    func performQueuedEncode(url: String, requestJson: String) async -> SubmitResult {
        guard !url.isEmpty else { return .permanentFailure(reason: "encodeUrl is blank") }
        guard !requestJson.isEmpty else { return .permanentFailure(reason: "requestJson is blank") }
        let generation = currentClearGeneration()

        let response: IabEncodeResponse
        do {
            response = try await transport.encode(url: url, decisionJson: requestJson)
        } catch is URLError {
            return .retry
        } catch {
            return .permanentFailure(reason: "transport error that is not a URLError")
        }

        switch ReceiptSubmitOutcome.classify(status: response.statusCode) {
        case .retry:
            return .retry
        case .rejected(let reason):
            return .permanentFailure(reason: reason)
        case .accepted:
            guard let keys = Self.parseGppKeys(response.body) else {
                return .permanentFailure(reason: "encoder returned 2xx with an unusable body")
            }
            guard writeKeys(keys, ifGeneration: generation) else {
                return .permanentFailure(reason: "consent was cleared during the encode")
            }
            return .success
        }
    }

    /// Remove every persisted GPP key: anything with a prefix `isAllowedGppKey` accepts, so the
    /// clear covers every key a write could have stored, including sections no fixed list names.
    ///
    /// NOT the submission queue: it is shared with category receipts and IAB encodes, so
    /// clearing it belongs to whoever withdraws consent, not to a key-wipe on one surface.
    public func clearPersistedKeys() {
        let l = lock; l.lock(); defer { l.unlock() }
        clearGeneration += 1
        for key in defaults.dictionaryRepresentation().keys where Self.isAllowedGppKey(key) {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: - request / response shaping

    /// The `mspa` object carries mode flags and notice trits ONLY. The opt-out axes live in the
    /// `decision` block, derived by `GppOptOutMapper`; emitting them here too would duplicate the
    /// signal in two places on the wire.
    private static func buildRequestJson(
        containerId: String,
        decision: GppDecision,
        mspa: MspaConfig?
    ) -> String {
        var body: [String: Any] = ["gpc": decision.gpc]
        if let usnat = decision.usnat {
            body["usnat"] = [
                "saleOptOut": usnat.saleOptOut,
                "sharingOptOut": usnat.sharingOptOut,
                "targetedAdvertisingOptOut": usnat.targetedAdvertisingOptOut,
            ]
        }
        if let usca = decision.usca {
            // targetedAdvertisingOptOut deliberately omitted: no such field in the GPP usca spec.
            body["usca"] = [
                "saleOptOut": usca.saleOptOut,
                "sharingOptOut": usca.sharingOptOut,
            ]
        }
        var root: [String: Any] = ["containerId": containerId, "decision": body]
        // usnat only, matching the Kotlin emitter and the web banner.
        if let mspa, mspa.enabled {
            root["mspa"] = [
                "mspaCoveredTransaction": mspa.mspaCoveredTransaction,
                "mspaOptOutOptionMode": mspa.mspaOptOutOptionMode,
                "mspaServiceProviderMode": mspa.mspaServiceProviderMode,
                "sharingNotice": mspa.sharingNotice,
                "saleOptOutNotice": mspa.saleOptOutNotice,
                "sharingOptOutNotice": mspa.sharingOptOutNotice,
                "targetedAdvertisingOptOutNotice": mspa.targetedAdvertisingOptOutNotice,
                "sensitiveDataProcessingOptOutNotice": mspa.sensitiveDataProcessingOptOutNotice,
                "sensitiveDataLimitUseNotice": mspa.sensitiveDataLimitUseNotice,
            ]
        }
        let data = (try? JSONSerialization.data(withJSONObject: root)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Extract `gppKeys` with every value stringified (numbers included) - the persistence
    /// surface is String-only per the in-app GPP spec.
    private static func parseGppKeys(_ body: String) -> [String: String]? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let keysObj = root["gppKeys"] as? [String: Any],
              !keysObj.isEmpty else { return nil }
        var out: [String: String] = [:]
        for (key, value) in keysObj {
            // Key allowlist: the encoder response is server-controlled, so
            // a compromised/malicious encoder could inject arbitrary keys into UserDefaults. Only
            // persist keys with a known GPP/USP prefix; anything else is discarded before it reaches
            // UserDefaults.
            guard isAllowedGppKey(key) else { continue }
            switch value {
            case let string as String: out[key] = string
            case let number as NSNumber: out[key] = number.stringValue
            default: out[key] = String(describing: value)
            }
        }
        return out.isEmpty ? nil : out
    }

    /// True when `key` is an expected GPP/USP persistence key. The in-app GPP spec writes only keys
    /// with the `IABGPP_` or `IABUSPrivacy_` prefixes, so any other key in the encoder response is
    /// unexpected and must not be written.
    private static func isAllowedGppKey(_ key: String) -> Bool {
        key.hasPrefix("IABGPP_") || key.hasPrefix("IABUSPrivacy_")
    }

    private func currentClearGeneration() -> Int {
        lock.lock(); defer { lock.unlock() }
        return clearGeneration
    }

    /// Writes `keys` unless a clear has run since `generation` was captured, under the lock
    /// `clearPersistedKeys` takes.
    private func writeKeys(_ keys: [String: String], ifGeneration generation: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard clearGeneration == generation else { return false }
        for (key, value) in keys { defaults.set(value, forKey: key) }
        return true
    }
}
