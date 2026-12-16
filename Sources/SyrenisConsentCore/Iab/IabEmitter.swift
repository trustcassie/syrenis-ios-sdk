import Foundation

/// A TCF decision the host wants encoded and persisted. Id arrays are 1-indexed IAB ids; an
/// absent dimension is an empty list.
public struct IabDecision: Sendable, Equatable, Encodable {
    public let purposeConsents: [Int]
    public let purposeLegitimateInterests: [Int]
    public let vendorConsents: [Int]
    public let vendorLegitimateInterests: [Int]
    public let specialFeatureOptins: [Int]
    /// Every vendor id that was DISCLOSED to the user, consented or not. Distinct from
    /// `vendorConsents`, which is the subset they agreed to: the TCF disclosed-vendors dimension
    /// records what the user was actually shown, so a vendor absent from both lists was never
    /// presented rather than refused. The encoder writes it to `IABTCF_DisclosedVendors`.
    ///
    /// Defaults to empty for source compatibility, but a real IAB flow should always populate it -
    /// an empty list against a rendered vendor list means the SDK is claiming it disclosed nothing.
    public let vendorsDisclosed: [Int]
    /// Consented Google ATP ids for the Additional Consent string. Tri-state by design:
    /// nil means ATPs were never disclosed to the user (no ATP map served) and the field is
    /// OMITTED from the wire (JSONEncoder drops nil optionals), so no IABTCF_AddtlConsent is
    /// emitted; an EMPTY list means "asked, none consented" - the encoder emits the key with
    /// every disclosed ATP in the dv segment. Emitting an AC string for an undisclosed list
    /// would be invented data.
    public let googleAcConsents: [Int]?

    public init(
        purposeConsents: [Int] = [],
        purposeLegitimateInterests: [Int] = [],
        vendorConsents: [Int] = [],
        vendorLegitimateInterests: [Int] = [],
        specialFeatureOptins: [Int] = [],
        vendorsDisclosed: [Int] = [],
        googleAcConsents: [Int]? = nil
    ) {
        self.purposeConsents = purposeConsents
        self.purposeLegitimateInterests = purposeLegitimateInterests
        self.vendorConsents = vendorConsents
        self.vendorLegitimateInterests = vendorLegitimateInterests
        self.specialFeatureOptins = specialFeatureOptins
        self.vendorsDisclosed = vendorsDisclosed
        self.googleAcConsents = googleAcConsents
    }
}

/// A typed IAB key value: the in-app TCF spec stores ints as Int and strings as String.
public enum IabKeyValue: Equatable, Sendable {
    case int(Int)
    case string(String)
}

/// Outcome of an IabEmitter.emitTcf call.
public enum IabEmitResult: Sendable {
    /// The encoder answered and the IABTCF_* keys were written.
    case written([String: IabKeyValue])
    /// The network was unavailable; the request was queued for a later retry.
    case queued
    /// The encoder answered non-success or with an unusable body; nothing written.
    case encoderError(Int?)
    /// Consent was cleared (`clearPersistedKeys`, or a queue `clear()` for a queued result) while
    /// the encode was in flight. Nothing was written or queued: the decision predates the clear.
    case superseded
}

/// A response from the IAB encode endpoint: the HTTP status and the (possibly empty) body.
public struct IabEncodeResponse: Sendable {
    public let statusCode: Int
    public let body: String
    public init(statusCode: Int, body: String) {
        self.statusCode = statusCode
        self.body = body
    }
}

/// Network seam for the IAB encode call. Throws URLError when the request could not be
/// completed (no network) so the emitter can queue; a non-success HTTP status is reported via
/// the returned statusCode so it is distinguishable from "no network".
public protocol IabEncodeTransport: Sendable {
    func encode(url: String, decisionJson: String) async throws -> IabEncodeResponse
}

/// Production IabEncodeTransport over URLSession.
public struct HttpIabEncodeTransport: IabEncodeTransport, Sendable {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func encode(url: String, decisionJson: String) async throws -> IabEncodeResponse {
        guard let requestUrl = URL(string: url) else {
            return IabEncodeResponse(statusCode: 0, body: "")
        }
        var request = URLRequest(url: requestUrl)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(decisionJson.utf8)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return IabEncodeResponse(statusCode: status, body: String(decoding: data, as: UTF8.self))
    }
}

/// Encodes a TCF decision server-side (POST /mobile/v1/iab/encode) and persists the
/// returned IABTCF_* keys to UserDefaults - the surface IAB-certified ad SDKs read on iOS -
/// with the in-app TCF spec's typing (ints as Int, strings as String). Behavioural port of the
/// Android IabEmitter: the volatile bit-packing lives server-side; the SDK only relays a
/// decision and writes the result. On a network failure the request is queued (URL + JSON,
/// verbatim) so flushPending can complete it later.
public final class IabEmitter: @unchecked Sendable {

    private let transport: IabEncodeTransport
    private let defaults: UserDefaults
    private let lock = NSLock()
    /// Bumped by `clearPersistedKeys`. An encode captures it before its network await and writes
    /// only if it is unchanged, so a clear that lands mid-encode is not undone by the old keys.
    private var clearGeneration = 0
    /// Offline retry lives in the shared queue: ordering across receipts and encodes is only
    /// meaningful if they share one queue.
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

    /// Test-only seam: the suite this emitter persists IABTCF_* keys to. There is no other way to
    /// prove `SyrenisConsent.client(defaults:)` threads its suite here without a live encode
    /// round-trip, which the unit suite must not depend on.
    var defaultsForTesting: UserDefaults { defaults }

    /// Encode `decision` for `containerId` against the ABSOLUTE `encodeUrl` (regional
    /// host model: the config response carries the write-path URL on a different regional host;
    /// the SDK uses it verbatim and never concatenates its config base URL) and persist the
    /// resulting IABTCF_* keys.
    ///
    /// GRACEFUL SKIP: when `encodeUrl` is nil or empty (IAB encode off / config-only deployment),
    /// the call no-ops and returns `.encoderError(nil)` (nothing written, no status) - never a
    /// crash, never a concatenated base URL.
    public func emitTcf(containerId: String, encodeUrl: String?, decision: IabDecision) async -> IabEmitResult {
        guard let url = encodeUrl, !url.isEmpty else { return .encoderError(nil) }
        let requestJson = Self.buildRequestJson(containerId: containerId, decision: decision)
        let generation = currentClearGeneration()
        let queueEpoch = queue.currentEpoch()

        let response: IabEncodeResponse
        do {
            response = try await transport.encode(url: url, decisionJson: requestJson)
        } catch is URLError {
            guard queue.enqueueIfEpochMatches(.iabEncode(encodeUrl: url, requestJson: requestJson), expectedEpoch: queueEpoch) else {
                return .superseded
            }
            // Arm the background drain, as ConsentClient does for a queued receipt. The queue is
            // shared, so the arming has to be: otherwise an encode queued offline would wait for
            // the next foreground flush while a receipt queued in the same session got a
            // background slot.
            BackgroundDrain.schedule()
            return .queued
        } catch {
            return .encoderError(nil)
        }

        // A 5xx is a transient encoder outage, so queue it rather than return an error with
        // nothing written and nothing retried. Left unqueued, the IABTCF_* keys would stay absent
        // and a downstream ad SDK would read no TC string at all rather than the consent the user
        // just gave. performQueuedEncode below classifies 5xx as retryable too.
        if case .retry = ReceiptSubmitOutcome.classify(status: response.statusCode) {
            guard queue.enqueueIfEpochMatches(.iabEncode(encodeUrl: url, requestJson: requestJson), expectedEpoch: queueEpoch) else {
                return .superseded
            }
            BackgroundDrain.schedule()
            return .queued
        }
        guard (200...299).contains(response.statusCode) else {
            return .encoderError(response.statusCode)
        }
        guard let keys = Self.parseIabKeys(response.body) else {
            return .encoderError(response.statusCode)
        }
        guard writeKeys(keys, ifGeneration: generation) else { return .superseded }
        return .written(keys)
    }

    /// Perform one queued encode and classify the outcome.
    ///
    /// Called by the `SubmissionHandler` conformance, so the queue owns retry policy and ordering
    /// and this only has to say what happened.
    func performQueuedEncode(url: String, requestJson: String) async -> SubmitResult {
        await performQueuedEncodeReturningTcString(url: url, requestJson: requestJson).result
    }

    /// As `performQueuedEncode`, but also hands back the encoded TC string on success.
    ///
    /// The hybrid path needs the string to stamp onto the category receipt it builds
    /// afterwards. Returned directly rather than read back out of UserDefaults: the value is right
    /// here, and a read-back would be a second source of truth that could disagree with what was
    /// just written.
    ///
    /// `tcString` is nil for every non-success outcome, and can also be nil on success if the
    /// encoder's key set somehow omits it - the receipt then carries no string rather than a
    /// fabricated one.
    func performQueuedEncodeReturningTcString(
        url: String,
        requestJson: String
    ) async -> (result: SubmitResult, tcString: String?) {
        guard !url.isEmpty else { return (.permanentFailure(reason: "encodeUrl is blank"), nil) }
        guard !requestJson.isEmpty else { return (.permanentFailure(reason: "requestJson is blank"), nil) }
        let generation = currentClearGeneration()

        let response: IabEncodeResponse
        do {
            response = try await transport.encode(url: url, decisionJson: requestJson)
        } catch is URLError {
            return (.retry, nil)
        } catch {
            return (.permanentFailure(reason: "transport error that is not a URLError"), nil)
        }

        switch ReceiptSubmitOutcome.classify(status: response.statusCode) {
        case .retry:
            return (.retry, nil)
        case .rejected(let reason):
            return (.permanentFailure(reason: reason), nil)
        case .accepted:
            guard let keys = Self.parseIabKeys(response.body) else {
                // 2xx with a body we cannot use. Retrying re-sends the same request for the same
                // unusable answer, so this is permanent.
                return (.permanentFailure(reason: "encoder returned 2xx with an unusable body"), nil)
            }
            guard writeKeys(keys, ifGeneration: generation) else {
                return (.permanentFailure(reason: "consent was cleared during the encode"), nil)
            }
            if case .string(let tc) = keys[TcfKeys.tcString] {
                return (.success, tc)
            }
            return (.success, nil)
        }
    }

    /// Remove every persisted IABTCF_* key. Network-free. The IABGPP_* and IABUSPrivacy_* keys
    /// belong to `GppEmitter.clearPersistedKeys`; `ConsentClient.clearAllConsent` calls both.
    public func clearPersistedKeys() {
        lock.lock(); defer { lock.unlock() }
        clearGeneration += 1
        // Sweeping by prefix rather than a fixed list catches TCF keys the encoder adds later,
        // which ad SDKs would otherwise still read as live consent.
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("IABTCF_") {
            defaults.removeObject(forKey: key)
        }
        // NOT the submission queue: it is shared with category receipts and GPP encodes, so
        // clearing it belongs to whoever withdraws consent (ConsentClient.clearConsent), not to a
        // key-wipe on one surface.
    }

    // MARK: - request / response shaping

    /// The encode request body for `decision`, as sent to the encoder.
    ///
    /// Public because the hybrid path hands this JSON to the queue rather than
    /// POSTing it here: the request has to survive process death alongside the receipt metadata it
    /// will be paired with. Exposed as the SAME function the inline path uses, so a queued hybrid
    /// encode and a direct `emitTcf` cannot send differently-shaped bodies.
    public static func encodeRequestJson(containerId: String, decision: IabDecision) -> String {
        buildRequestJson(containerId: containerId, decision: decision)
    }

    private static func buildRequestJson(containerId: String, decision: IabDecision) -> String {
        struct EncodeRequest: Encodable {
            let containerId: String
            let decision: IabDecision
        }
        let data = (try? JSONEncoder().encode(EncodeRequest(containerId: containerId, decision: decision))) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Extract the `iabKeys` object into a typed map: integer-valued entries as .int, everything
    /// else as .string. Returns nil if the body has no usable iabKeys object.
    private static func parseIabKeys(_ body: String) -> [String: IabKeyValue]? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let keysObj = root["iabKeys"] as? [String: Any],
              !keysObj.isEmpty else { return nil }
        var out: [String: IabKeyValue] = [:]
        for (key, value) in keysObj {
            // Key allowlist: the encoder response is server-controlled, so
            // a compromised/malicious encoder could inject arbitrary keys into UserDefaults. Only
            // persist keys with a known IAB prefix; anything else is discarded. The TCF encode
            // endpoint legitimately writes IABTCF_* keys plus the GPP header / legacy US Privacy
            // keys it shares with the GPP surface, so all three prefixes are allowed.
            guard isAllowedIabKey(key) else { continue }
            switch value {
            case let number as NSNumber where !(value is Bool):
                out[key] = .int(number.intValue)
            case let string as String:
                out[key] = .string(string)
            default:
                out[key] = .string(String(describing: value))
            }
        }
        return out.isEmpty ? nil : out
    }

    /// True when `key` is an expected IAB persistence key. The TCF encode endpoint writes only keys
    /// with the `IABTCF_`, `IABGPP_`, or `IABUSPrivacy_` prefixes, so any other key in the encoder
    /// response is unexpected and must not be written.
    private static func isAllowedIabKey(_ key: String) -> Bool {
        key.hasPrefix("IABTCF_") || key.hasPrefix("IABGPP_") || key.hasPrefix("IABUSPrivacy_")
    }

    private func currentClearGeneration() -> Int {
        lock.lock(); defer { lock.unlock() }
        return clearGeneration
    }

    /// Writes `keys` unless a clear has run since `generation` was captured. The check and the
    /// write share the lock `clearPersistedKeys` takes, so a clear cannot slip between them.
    private func writeKeys(_ keys: [String: IabKeyValue], ifGeneration generation: Int) -> Bool {
        lock.lock()
        guard clearGeneration == generation else {
            lock.unlock()
            return false
        }
        for (key, value) in keys {
            switch value {
            case .int(let i): defaults.set(i, forKey: key)
            case .string(let s): defaults.set(s, forKey: key)
            }
        }
        lock.unlock()
        // Change event: fires only on a successful write (Android IabConsentGate
        // semantics - never on Queued/EncoderError), with a fresh snapshot of the surface the
        // keys were just written to. Outside the lock: listeners may re-enter the reader.
        ConsentEvents.notifyIabConsentChanged(IabConsentReader(defaults: defaults).snapshot())
        return true
    }
}
