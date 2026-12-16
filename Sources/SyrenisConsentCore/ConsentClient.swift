import Foundation

/// Tri-state answer to "has a consent surface ever been shown on this install?", typed rather
/// than expressed as magic ints. There is no cross-device state: this SDK has no cross-device
/// consent.
public enum BannerShownState: Sendable, Equatable {
    /// loadConfig has not succeeded yet.
    case notInitialized
    /// The SDK is initialised but no consent surface has ever been shown on this install (0).
    case neverShown
    /// A consent surface has been shown on this install at least once (1).
    case shown
}

/// Orchestrates the mobile consent lifecycle on top of two seams: ConsentTransport (fetch config,
/// submit receipts) and ConsentStore (persist the decision, queue receipts that fail to submit).
///
/// Lifecycle: loadConfig -> needsConsent -> recordDecision; flushPending drains the offline-retry
/// queue once connectivity returns. An actor, so concurrent hosts get serialisation for free.
///
/// After persisting a decision the client fans out to its ConsentSink chain (signal and
/// enforcement layers), so signalling needs no host call. See fireSinks.
public actor ConsentClient {

    private let transport: ConsentTransport
    private let store: ConsentStore
    /// Unified offline-retry queue: receipts, IAB encodes and GPP encodes share one FIFO and one
    /// clear.
    private let queue: SubmissionQueue
    /// Signal/enforcement chain, fanned out to after persist. Order is the order
    /// supplied: sinks are not independent in practice, since two of them can write the same
    /// Consent Mode keys, so the caller's ordering is honoured rather than normalised.
    private let sinks: [ConsentSink]
    /// Handlers for the encode kinds, held rather than constructed per drain, so a drained encode
    /// uses the same encode transport and defaults suite as an inline one. An emitter built per
    /// drain would take its defaults (`HttpIabEncodeTransport` and `UserDefaults.standard`)
    /// whatever the host had configured.
    private let iabEmitter: IabEmitter
    private let gppEmitter: GppEmitter

    /// The outcome of the most recent receipt submit, or nil before one has been attempted.
    ///
    /// Exposed because "accepted" and "permanently rejected" are indistinguishable from outside:
    /// both leave the queue empty, so an observer inferring success from an empty queue reports a
    /// discarded 4xx as accepted. Telling those apart is the whole point of the outcome
    /// classification, and nothing else surfaced it.
    ///
    /// Updated by `recordDecision` and by `flushPending` whenever it drains an entry that CARRIES a
    /// receipt. An encode-only entry leaves it alone: it is not a receipt submit, and overwriting it
    /// with an encode's outcome would make the property lie about what it names.
    ///
    /// `recordHybridDecision` resets it to nil, because a hybrid submits nothing inline - its
    /// receipt is built by the queue handler.
    public private(set) var lastSubmitOutcome: ReceiptSubmitOutcome?
    /// Time source for consent-expiry checks and submission timestamps. Injectable so expiry
    /// and submission timing are deterministically testable.
    private let now: @Sendable () -> Date
    private var loadedConfig: MobileConfigResponseV1?
    /// Shared encoder: allocated once on the actor rather than per recordDecision call.
    /// Actor isolation makes this safe without additional locking.
    private let encoder = JSONEncoder()
    private var attStatusProvider: AttStatusProviding
    private var noticePending = false
    private var onLoadSubmit: Task<Void, Never>?
    private let allowLoopbackSubmit: Bool

    func awaitOnLoadSubmit() async { await onLoadSubmit?.value }

    /// Pass `iabEmitter` / `gppEmitter` whenever the host has configured a non-default encode
    /// transport or defaults suite, so the drain path uses the same ones the inline path does.
    /// Omitted, they default to the queue-sharing emitters on `UserDefaults.standard`.
    public init(
        transport: ConsentTransport = HttpConsentTransport(),
        store: ConsentStore = InMemoryConsentStore(),
        now: @escaping @Sendable () -> Date = { Date() },
        queue: SubmissionQueue? = nil,
        sinks: [ConsentSink] = [],
        iabEmitter: IabEmitter? = nil,
        gppEmitter: GppEmitter? = nil,
        attStatusProvider: AttStatusProviding = SystemAttStatusProvider(),
        allowLoopbackSubmit: Bool? = nil
    ) {
        let resolvedQueue = queue ?? UserDefaultsSubmissionQueue()
        self.transport = transport
        self.store = store
        self.now = now
        self.queue = resolvedQueue
        self.sinks = sinks
        self.iabEmitter = iabEmitter ?? IabEmitter(queue: resolvedQueue)
        self.gppEmitter = gppEmitter ?? GppEmitter(queue: resolvedQueue)
        self.attStatusProvider = attStatusProvider
        self.allowLoopbackSubmit = SubmitUrlPolicy.resolveAllowLoopback(
            requested: allowLoopbackSubmit, isDebugBuild: SubmitUrlPolicy.isDebugBuild
        )
    }

    /// Test-only seam: see `IabEmitter.defaultsForTesting` / `GppEmitter.defaultsForTesting`. The
    /// only way `SyrenisConsent.client(defaults:)` threading into the emitters it builds can be
    /// proven without a live encode round-trip.
    var iabEmitterDefaultsForTesting: UserDefaults { iabEmitter.defaultsForTesting }
    var gppEmitterDefaultsForTesting: UserDefaults { gppEmitter.defaultsForTesting }

    /// The persisted IAB consent, read from the SAME defaults suite this client's emitters write
    /// to. Counterpart of Kotlin's `SyrenisConsent.iabConsent(context).snapshot()`.
    ///
    /// Reading through the client rather than letting a caller construct `IabConsentReader` is the
    /// point: a host on an App Group suite has its `IABTCF_*` keys in that suite, and a reader
    /// built against `.standard` would silently report no consent at all - which, for the
    /// resurface seeding this exists to feed, would look exactly like a user who had granted
    /// nothing.
    public func iabConsentSnapshot() -> IabConsentSnapshot {
        IabConsentReader(defaults: iabEmitter.defaultsForTesting).snapshot()
    }

    /// Errors specific to the orchestration (transport errors propagate unchanged).
    public enum ClientError: Error, Sendable {
        /// loadConfig(containerId:) must be called before this operation.
        case configNotLoaded
        /// capturedAtIso is not a valid ISO-8601 UTC instant, or gate params are half-supplied.
        case invalidInput(String)
        /// A required config field is missing or empty (e.g. licenseID).
        case invalidConfig(String)
    }

    /// Fetch config via the transport, cache it, and return it. Transport errors (URLError for
    /// no-network, ConsentConfigError.httpStatus for non-2xx) propagate unchanged.
    ///
    /// Persists `resolvedGeo` from the response as the last-data-downloaded location.
    /// The ATT status source applied to defaults recorded on load.
    public func useAttStatusProvider(_ provider: AttStatusProviding) {
        attStatusProvider = provider
    }

    public func loadConfig(containerId: String, region: String? = nil) async throws -> MobileConfigResponseV1 {
        let config = try await transport.fetchConfig(containerId: containerId, region: region)
        loadedConfig = config
        // Persist the geo resolved at fetch time (last data download location).
        store.setLastDataDownloadedLocation(config.resolvedGeo)
        noticePending = false
        await recordDefaultsOnLoad(config)
        return config
    }

    private func recordDefaultsOnLoad(_ config: MobileConfigResponseV1) async {
        let container = config.container
        guard ConsentModelResolver.recordsOnLoad(container), !hasCurrentDecision(config) else { return }
        let defaults = AttPolicy.sanitisedDecisions(
            ConsentModelResolver.defaultDecisions(container), container: container, status: attStatusProvider.currentStatus()
        )
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let receipt = try? await persistAndSignal(
            decisions: defaults, capturedAtIso: formatter.string(from: now()), submissionMode: SubmissionMode.autoInit
        ) {
            onLoadSubmit = Task { await self.submitReceipt(receipt) }
        }
        noticePending = !ConsentModelResolver.isNoUiModel(container)
    }

    /// True when consent must be (re-)collected. Triggers, in evaluation order:
    ///  1. no decision stored; 2. structure GUID changed (republish); 3. configVersion bumped;
    ///  4. the stored decision aged past consentExpiryDays;
    ///  5. geo-change re-prompt: stored consentModel is non-nil and differs from the current
    ///     container's consentModel (a region change flipped e.g. optIn -> optOut).
    ///     A nil stored model (pre-geo persisted consent) does NOT trigger: re-prompting on every
    ///     upgrade would be disruptive and is not the intent.
    ///
    /// `none`-model interplay:
    ///   - The current `none` short-circuit fires BEFORE the geo check (trigger 5), so a container
    ///     currently reporting model "none" always returns false regardless of the stored model.
    ///   - Stored `consentModel` of "none" is not written by normal SDK flows: `needsConsent`
    ///     returns false for `none`-model containers, so the consent surface is never shown and
    ///     `recordDecision` is never called on behalf of those regions. A stored "none" value can
    ///     only exist if a host calls `recordDecision` directly on a `none`-model container.
    ///   - A stored decision made under model X loaded later with current model "none" returns
    ///     false (the `none` short-circuit), so the user is NOT re-prompted. This is correct:
    ///     the region no longer requires consent.
    ///   - A stored decision made under model "none" (if written directly) loaded later with
    ///     current model "optIn" DOES re-prompt, because "none" != "optIn" and the stored model
    ///     is non-nil. This is correct: the region now requires an explicit opt-in choice.
    public func needsConsent() throws -> Bool {
        let config = try requireLoaded()
        if ConsentModelResolver.isNoUiModel(config.container) { return false }
        return !hasCurrentDecision(config)
    }

    private func hasCurrentDecision(_ config: MobileConfigResponseV1) -> Bool {
        guard let stored = store.getConsent() else { return false }
        let container = config.container
        if stored.consentStructureGuid != container.consentStructureGuid { return false }
        if stored.configVersion != container.configVersion { return false }
        if let storedModel = stored.consentModel, storedModel != container.consentModel { return false }
        return !isExpired(capturedAtRaw: stored.capturedAt, expiryDays: container.consentExpiryDays)
    }

    /// Host-facing alias for needsConsent.
    public func shouldShowBanner() throws -> Bool { try noticePending || needsConsent() }

    /// Build, persist, and submit a consent decision using the BannerSubmission wire shape.
    ///
    /// The decision is persisted BEFORE the network call so the user's choice is recorded
    /// regardless of connectivity. A rejected (non-2xx) or network-failed submit enqueues the
    /// submission JSON for a later flushPending. An invalid capturedAtIso fails fast before
    /// anything is persisted or sent.
    ///
    /// The IAB TC string (when active for this container) is read from UserDefaults at call time.
    ///
    public func recordDecision(
        decisions: [String: Bool],
        capturedAtIso: String,
        submissionMode: String? = nil
    ) async throws {
        if submissionMode != SubmissionMode.autoInit { noticePending = false }
        let receipt = try await persistAndSignal(decisions: decisions, capturedAtIso: capturedAtIso, submissionMode: submissionMode)
        await submitReceipt(receipt)
    }

    private func persistAndSignal(
        decisions: [String: Bool],
        capturedAtIso: String,
        submissionMode: String?
    ) async throws -> BuiltReceipt {
        let config = try requireLoaded()
        guard CapturedAtValidator.isValid(capturedAtIso) else {
            throw ClientError.invalidInput("capturedAtIso '\(capturedAtIso)' is not a valid ISO-8601 UTC instant.")
        }

        let container = config.container

        // Read the IAB TC string from UserDefaults when IAB is active for this container.
        //
        // A container that is both IAB and category-driven goes through `recordHybridDecision`,
        // which queues the encode and the receipt as one entry, so its receipt carries the TC
        // string that encode returned. This path reads the stored string without awaiting an
        // encode, because persisting the user's choice must not depend on connectivity.
        var iabTcString: String? = nil
        if config.iabEncodeUrl != nil {
            iabTcString = UserDefaults.standard.string(forKey: "IABTCF_TCString")
        }

        let visitGUID = UUID().uuidString
        let submission = try BannerSubmissionBuilder.build(
            config: config,
            decisions: decisions,
            visitGUID: visitGUID,
            now: now(),
            iabTcString: iabTcString,
            submissionMode: submissionMode
        )
        let submissionData = try encoder.encode(submission)
        guard let submissionJson = String(data: submissionData, encoding: .utf8) else {
            throw ClientError.invalidInput("Submission JSON could not be encoded as UTF-8.")
        }

        // Persist first: the user's decision is recorded regardless of network outcome.
        // configVersion is stamped so needsConsent() can detect a subsequent version bump.
        // resolvedGeo and consentModel are stamped so needsConsent() can detect a geo-driven
        // model change (e.g. optIn -> optOut on region change).
        store.setConsent(StoredConsent(
            consentStructureGuid: container.consentStructureGuid,
            decisions: decisions,
            capturedAt: capturedAtIso,
            configVersion: container.configVersion,
            // Use the local `config` variable (the result of requireLoaded()) rather than the
            // `loadedConfig` optional: `config` is always non-nil at this point and matches
            // the Kotlin pattern where `config.resolvedGeo` is used directly - avoids the
            // redundant optional chain that the instance-level loadedConfig introduces.
            resolvedGeo: config.resolvedGeo,
            consentModel: container.consentModel
        ))

        // Signal fan-out, then the host-facing event. Both happen after persist and before the
        // receipt is submitted, so signalling is independent of the submit outcome.
        //
        // Sinks run BEFORE the listener notification because that is the Kotlin default chain's
        // order: GateNotifierSink sits after the signalling sinks. It matters in one case - a host
        // that wires a real ConsentModeApplier AND enables FirebaseConsentModeAutoApply gets two
        // writers for the same four keys, and the adapter (a listener) writing last means its
        // hardcoded map wins over the container-authored one. That is Kotlin's behaviour too;
        // matching it is deliberate, so the two SDKs cannot disagree about the emitted values.
        await fireSinks(decisions: decisions, config: config)

        // Change event: fires on every recorded decision, post-persist, regardless of
        // the submit outcome - the Android ConsentGate semantics.
        ConsentEvents.notifyConsentChanged(decisions)

        return BuiltReceipt(
            submitUrl: config.submitUrl,
            json: submissionJson,
            rejection: submitUrlRejection(config)
        )
    }

    /// A receipt with the verdict on its submit URL, decided from the config that built it. A reload
    /// between building and sending must not change which config the URL is judged against.
    private struct BuiltReceipt {
        let submitUrl: String
        let json: String
        let rejection: String?
    }

    /// Only a URL the CDN supplied is checked. A config with no stamp (bundled or client-built) is
    /// left alone.
    private func submitUrlRejection(_ config: MobileConfigResponseV1) -> String? {
        guard let host = config.cdnConfigHost else { return nil }
        return SubmitUrlPolicy.rejectionReason(submitUrl: config.submitUrl, configHost: host, allowLoopback: allowLoopbackSubmit)
    }

    private func submitReceipt(_ receipt: BuiltReceipt) async {
        let submitUrl = receipt.submitUrl
        let submissionJson = receipt.json
        if let reason = receipt.rejection {
            SdkLog.submission.warning("Consent receipt dropped, submit URL rejected: \(reason, privacy: .public)")
            lastSubmitOutcome = .rejected(reason: reason)
            return
        }
        // Classify the submit outcome. A network failure or a 5xx is retryable and
        // enqueues; a 4xx (or any other non-2xx) is a permanent rejection and is DISCARDED rather
        // than enqueued, because requeueing it would both never succeed and block every receipt
        // behind it in the FIFO queue. Programming errors still propagate.
        let outcome: ReceiptSubmitOutcome
        do {
            let status = try await transport.submitReceipt(submitUrl: submitUrl, receiptJson: submissionJson)
            outcome = ReceiptSubmitOutcome.classify(status: status)
        } catch is URLError {
            outcome = .retry(status: nil)
        } catch {
            // Anything else the transport can throw. `HttpConsentTransport.submitReceipt` raises
            // ConsentConfigError.invalidResponse for a non-HTTPURLResponse and for a submitUrl
            // that will not parse. It is caught here because the decision has already been
            // persisted and signalled: otherwise the error would propagate out of recordDecision
            // for a decision that was recorded, and the receipt would be neither queued nor
            // counted as discarded.
            //
            // Classified as a permanent rejection rather than a retry, matching
            // CategoryReceiptHandler's treatment of the identical error on the drain path. A
            // malformed URL or a non-HTTP response will not fix itself, and requeueing it would
            // block every receipt behind it in the FIFO.
            outcome = .rejected(reason: "transport error: \(error)")
        }
        lastSubmitOutcome = outcome
        switch outcome {
        case .accepted:
            break
        case .retry:
            queue.enqueue(.categoryReceipt(submitUrl: submitUrl, receiptJson: submissionJson))
            // Auto-arm the background drain, mirroring Android's onQueuedSubmission hook. A no-op
            // when the host has not registered a task identifier.
            BackgroundDrain.schedule()
        case .rejected(let reason):
            // Logged so that every discarded receipt is traceable.
            SdkLog.submission.warning("Discarding consent receipt, not retrying: \(reason, privacy: .public)")
        }
    }

    /// Record a decision for a HYBRID container - one that is both IAB and category-driven.
    ///
    /// Differs from `recordDecision` in one respect that matters: it does not submit the category
    /// receipt. A hybrid receipt has to carry the TC string, which does not exist until the IAB
    /// encode returns, so both are handed to the queue as ONE `hybridIabThenReceipt` entry and the
    /// handler builds the receipt afterwards. Everything before that - validation, persistence, the
    /// sink fan-out, the change event - is identical and happens in the same order.
    ///
    /// Queue-first by necessity rather than choice here: there is no inline path that could submit a
    /// receipt before knowing the TC string.
    ///
    /// - Parameters:
    ///   - iabEncodeRequestJson: the encode request body, already built by `IabEmitter`'s request
    ///     shaping from the user's `IabDecision`.
    ///   - encodeUrl: the ABSOLUTE encode URL from the config response.
    public func recordHybridDecision(
        decisions: [String: Bool],
        iabEncodeRequestJson: String,
        encodeUrl: String,
        capturedAtIso: String,
        submissionMode: String? = nil
    ) async throws {
        noticePending = false
        let config = try requireLoaded()
        guard CapturedAtValidator.isValid(capturedAtIso) else {
            throw ClientError.invalidInput("capturedAtIso '\(capturedAtIso)' is not a valid ISO-8601 UTC instant.")
        }
        guard !encodeUrl.isEmpty else {
            throw ClientError.invalidConfig("iabEncodeUrl is required for a hybrid submission")
        }
        // Cleared AFTER validation, so a rejected call leaves the previous outcome intact rather
        // than blanking it on a decision that never happened. Nothing is submitted inline on this
        // path - the receipt is built by the queue handler - so carrying the previous decision's
        // outcome forward would attribute it to this one.
        lastSubmitOutcome = nil
        let container = config.container

        // Capture the receipt inputs BEFORE persisting, so a missing licence key fails the call
        // rather than leaving a persisted decision with an unbuildable receipt behind it.
        let metadata = try HybridReceiptMetadata.capture(
            config: config,
            decisions: decisions,
            visitGuid: UUID().uuidString,
            submittedAtIso: capturedAtIso,
            sdkVersion: SdkInfo.sdkVersion,
            submissionMode: submissionMode
        )

        // Persist first: the user's decision is recorded regardless of what the encode or the
        // submission do next.
        store.setConsent(StoredConsent(
            consentStructureGuid: container.consentStructureGuid,
            decisions: decisions,
            capturedAt: capturedAtIso,
            configVersion: container.configVersion,
            resolvedGeo: config.resolvedGeo,
            consentModel: container.consentModel
        ))

        await fireSinks(decisions: decisions, config: config)
        ConsentEvents.notifyConsentChanged(decisions)

        if let reason = submitUrlRejection(config) {
            // The encode still runs so the IAB keys are written; only the receipt is withheld.
            SdkLog.submission.warning("Consent receipt dropped, submit URL rejected: \(reason, privacy: .public)")
            queue.enqueue(.iabEncode(encodeUrl: encodeUrl, requestJson: iabEncodeRequestJson))
        } else {
            queue.enqueue(.hybridIabThenReceipt(
                encodeUrl: encodeUrl,
                requestJson: iabEncodeRequestJson,
                receipt: metadata
            ))
        }
        BackgroundDrain.schedule()
    }

    /// Type names of the installed sinks, in order. Diagnostic only.
    ///
    /// Exists because the sink chain is otherwise invisible: a host that accidentally constructs the
    /// client with no sinks sees a working SDK that signals nothing.
    var sinkTypeNames: [String] {
        sinks.map { String(describing: type(of: $0)) }
    }

    /// Fan a recorded decision out to the sink chain. A ConfigAwareConsentSink receives the whole
    /// resolved config; every other sink receives the container only.
    ///
    /// Each sink is isolated: one that throws is logged and skipped, and the sinks after it still
    /// run. The decision has already been persisted by the time this is called, so no sink failure
    /// can cost the user the choice they just made.
    private func fireSinks(decisions: [String: Bool], config: MobileConfigResponseV1) async {
        for sink in sinks {
            do {
                if let configAware = sink as? ConfigAwareConsentSink {
                    try await configAware.onConsent(decisions: decisions, config: config)
                } else {
                    try await sink.onConsent(decisions: decisions, container: config.container)
                }
            } catch {
                // Deliberately swallowed: signalling must never break consent recording. Logged so
                // a silently non-emitting sink is diagnosable. Sink types are not sensitive; the
                // decision map is, and is not logged.
                SdkLog.signal.warning(
                    "Consent sink \(String(describing: type(of: sink)), privacy: .public) threw; skipping it"
                )
            }
        }
    }

    /// Drain every queued submission in FIFO order. Stops at the first RETRYABLE failure so order
    /// is preserved for the next attempt. Network failures (URLError) stop the drain quietly;
    /// programming errors propagate, matching the Kotlin IOException-only catch.
    ///
    /// A permanently-rejected entry (a 4xx, or any other non-2xx) is discarded and the drain
    /// CONTINUES - it must not become a poison head that stalls the queue indefinitely.
    ///
    /// Each queued kind picks its own handler, so receipts, IAB encodes and GPP encodes all drain
    /// through this one loop. It reads no config, so it is safe to call on a client that has never
    /// loaded one - which is what a background drain does.
    ///
    /// - Returns: the number of entries that LEFT the queue in this call, counting both accepted
    ///   and discarded ones. This mirrors Android, where `DrainResult.Success` and
    ///   `DrainResult.Discarded` both advance the same drain counter. It is therefore "how many
    ///   were dealt with", not "how many the server accepted"; a caller wanting the latter should
    ///   observe the discard log rather than infer it from this count.
    public func flushPending() async throws -> Int {
        var drained = 0
        // Drain every kind, not just receipts: the queue is shared, so an IAB or GPP encode
        // queued while offline is retried by the same loop. Each kind picks its own handler.
        // `peek()` decides only WHETHER there is work, never WHAT it is. Selecting the handler
        // from a peeked value would race `drainOne`, which re-takes the head under the lock: a
        // concurrent background drain, or an `enqueue` at capacity evicting the oldest entry,
        // could swap it in between, and a mismatched handler's `.permanentFailure` would discard
        // a valid receipt. `RoutingSubmissionHandler` chooses from the entry the queue actually
        // hands it, inside the lock's protection.
        while queue.peek() != nil {
            let router = RoutingSubmissionHandler(
                categoryReceipt: CategoryReceiptHandler(transport: transport),
                iabEncode: iabEmitter,
                gppEncode: gppEmitter,
                hybrid: HybridSubmissionHandler(emitter: iabEmitter, queue: queue)
            )
            // Only the kinds that actually SUBMIT a receipt may move `lastSubmitOutcome`.
            //
            // A hybrid entry does not: `HybridSubmissionHandler` enqueues its receipt and returns
            // the ENCODE's outcome from every arm. Treating it as receipt-carrying would read an
            // encode result as a receipt result: a failed encode still queues its receipt
            // deliberately, so reporting `.rejected` there would describe a receipt that was queued
            // and will most likely be accepted. The derived `.categoryReceipt` sets the outcome
            // when it actually drains.
            let result = await queue.drainOne(handler: router)
            // Read AFTER the drain, from the router, so it describes the entry that was actually
            // taken rather than the one that happened to be peeked.
            let carriesReceipt = router.handledCarriedReceipt

            switch result {
            case .success:
                if carriesReceipt { lastSubmitOutcome = .accepted }
                // Both leave the queue, so both advance the count (Android counts them together).
                drained += 1
            case .discarded(let reason):
                // Covers a server rejection AND the epoch guard invalidating an in-flight entry;
                // the reason string says which, and both are "did not land".
                if carriesReceipt { lastSubmitOutcome = .rejected(reason: reason) }
                drained += 1
            case .retry:
                if carriesReceipt { lastSubmitOutcome = .retry(status: nil) }
                // Transient: stop so FIFO order is preserved for the next attempt.
                return drained
            case .queueEmpty:
                return drained
            }
        }
        return drained
    }

    /// Drop the stored decision AND every queued submission.
    ///
    /// The queue clear is not incidental: queued submissions belong to a decision that no longer
    /// stands, and `clear()` bumps the epoch so anything already in flight is discarded rather
    /// than re-inserted.
    public func clearConsent() {
        store.clearConsent()
        queue.clear()
    }

    /// Full reset to first-launch state: `clearConsent()` plus every persisted IABTCF_*, IABGPP_*
    /// and IABUSPrivacy_* key on this client's defaults. Listeners are not notified; the host
    /// re-runs its consent flow, which notifies on the next recorded decision.
    ///
    /// An `updateIabConsent` / `updateUsConsent` (or a sink's encode) still awaiting the encoder
    /// when this runs neither writes its keys nor queues a retry afterwards; it returns
    /// `.superseded`. The emitters and the queue each hold a clear generation that this bumps.
    public func clearAllConsent() {
        clearConsent()
        iabEmitter.clearPersistedKeys()
        gppEmitter.clearPersistedKeys()
    }

    /// Encode and persist an IAB TCF decision without the UI, using the loaded container and its
    /// IAB encode URL. Listeners fire on `.written` only. Throws `configNotLoaded` before
    /// `loadConfig`. Returns `.superseded`, having written and queued nothing, when
    /// `clearAllConsent` (or `clearConsent`, for an encode that would have been queued) ran while
    /// the encode was in flight.
    public func updateIabConsent(decision: IabDecision) async throws -> IabEmitResult {
        let config = try requireLoaded()
        return await iabEmitter.emitTcf(
            containerId: config.container.containerId,
            encodeUrl: config.iabEncodeUrl,
            decision: decision
        )
    }

    /// Encode and persist a US privacy (GPP) decision without the UI, using the loaded container,
    /// its GPP encode URL and MSPA block. Throws `configNotLoaded` before `loadConfig`. Returns
    /// `.superseded` under the same conditions as `updateIabConsent`.
    public func updateUsConsent(decision: GppDecision) async throws -> GppEmitResult {
        let config = try requireLoaded()
        return await gppEmitter.emitGpp(
            containerId: config.container.containerId,
            encodeUrl: config.gppEncodeUrl,
            decision: decision,
            mspa: config.mspa
        )
    }

    /// Compares the device ATT status against the last-logged one; on a change, persists the new status and,
    /// when the change is to denied/restricted and the container links a category that is
    /// currently granted, forces that category off through recordDecision - so the backend sync
    /// rides the existing category submission. Call it on every app
    /// foreground/start: the user can flip tracking permission in device Settings at any time.
    ///
    /// authorized never auto-grants; the linked category follows prior consent or the model
    /// defaults (used when no decision is stored yet).
    @discardableResult
    public func checkAndLogAttStatus(
        _ status: AttAuthorizationStatus,
        capturedAtIso: String
    ) async throws -> AttSyncOutcome {
        let config = try requireLoaded()

        guard store.lastAttStatus() != status.rawValue else { return .unchanged(status) }

        let container = config.container
        let current = store.getConsent()?.decisions ?? ConsentModelResolver.defaultDecisions(container)
        let outcome: AttSyncOutcome
        if let key = AttPolicy.enforcementTarget(
            container: container, status: status, currentDecisions: current
        ) {
            var enforced = current
            enforced[key] = false
            // recordDecision swallows network failures (queued for retry); only programming
            // errors (bad capturedAt) propagate past this point.
            try await recordDecision(decisions: enforced, capturedAtIso: capturedAtIso)
            outcome = .loggedAndEnforced(status, categoryKey: key)
        } else {
            outcome = .logged(status)
        }
        // Persist the status only AFTER enforcement succeeded: persisting first would make the
        // next call return .unchanged and silently skip enforcement forever if recordDecision
        // threw (the enforcement guarantee must survive error paths).
        store.setLastAttStatus(status.rawValue)
        return outcome
    }

    /// Whether a consent surface (banner, sheet, or
    /// preference centre) has ever been shown on this install. Answers `.notInitialized` before
    /// loadConfig has succeeded - deliberately a state rather than a throw, so hosts can poll it
    /// at any point in the lifecycle. The shown/never-shown answer is read from the persisted
    /// store slot, which hosts set via markBannerShown when they first present a surface.
    public func bannerShownState() -> BannerShownState {
        guard loadedConfig != nil else { return .notInitialized }
        return store.bannerShown() ? .shown : .neverShown
    }

    /// Record that a consent surface has been shown on this install. Call it when a banner,
    /// sheet, or preference centre is first presented. The flag is install history and survives
    /// clearConsent (see ConsentStore.bannerShown for the reasoning).
    public func markBannerShown() {
        noticePending = false
        store.setBannerShown(true)
    }

    // MARK: - Geo resolution

    /// The geo region resolved at the last successful loadConfig call.
    /// Nil before the first successful loadConfig or when the response carried no geo.
    public func getLastDataDownloadedLocation() -> String? {
        store.lastDataDownloadedLocation()
    }

    /// The geo region resolved at the time the user last recorded a consent decision.
    /// Nil when no decision has been recorded, or stored consent predates geo support.
    public func getLastUserConsentedLocation() -> String? {
        store.lastUserConsentedLocation()
    }

    // MARK: - internals

    private func requireLoaded() throws -> MobileConfigResponseV1 {
        guard let config = loadedConfig else { throw ClientError.configNotLoaded }
        return config
    }

    /// True when a stored decision has aged past the expiry window. Non-positive expiry means no
    /// time-based expiry. An unparseable capturedAt is treated as expired: re-prompting is the
    /// safe default for a corrupt timestamp.
    private func isExpired(capturedAtRaw: String, expiryDays: Int) -> Bool {
        guard expiryDays > 0 else { return false }
        guard let capturedAt = Self.parseInstant(capturedAtRaw) else { return true }
        let expiresAt = capturedAt.addingTimeInterval(TimeInterval(expiryDays) * 86_400)
        return now() >= expiresAt
    }

    /// Parse an ISO-8601 UTC instant with or without fractional seconds (Kotlin Instant.parse
    /// accepts both shapes; both appear in real capturedAt values).
    private static func parseInstant(_ raw: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: raw) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: raw)
    }
}
