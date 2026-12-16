import Foundation
import SyrenisConsentCore

/// Owns the consent flow: config load, routing, and submission.
///
/// The iOS counterpart of Kotlin's `ConsentUiOrchestrator`, with one deliberate structural
/// difference: the state machine lives in this observable object rather than inside a view. A
/// SwiftUI view cannot be unit-tested here, and the routing below carries five outcomes, two early
/// exits and a `forceShow` mode - the branching where bugs actually live. `SyrenisConsentUI` and
/// `SyrenisConsent.present(from:)` are both thin wrappers over this type, which is what makes them
/// provably the same flow rather than two implementations of it.
///
/// Host-facing contract: build it, call `start()`, observe `phase`, and act on `onComplete` /
/// `onFailed`. Nothing else is required of the host.
@MainActor
public final class ConsentFlowModel: ObservableObject {

    /// Where the flow currently is. There is deliberately no GPP phase: a GPP-enabled container
    /// routes to the category sheet, matching Android, so opt-out controls appear in context and
    /// `GppConsentSink` emits on the resulting decision.
    public enum Phase {
        case loading
        /// The category sheet. `ConsentSheetState.iabState` is non-nil for a hybrid container, in
        /// which case the sheet also renders the TCF surfaces.
        case needsConsent(MobileConfigResponseV1, ConsentSheetState)
        /// Acknowledge-only notice for a `noticeOnly` container with no GPP.
        case needsNotice(MobileConfigResponseV1, ConsentSheetState)
        case done([String: Bool])
        case failed(String)
    }

    @Published public private(set) var phase: Phase = .loading

    private let client: ConsentClient
    private let store: ConsentStore
    private let containerId: String
    private let region: String?
    private let forceShow: Bool

    /// Whether the sheet should open on layer 2 rather than the banner.
    ///
    /// True when a decision is already stored for this container, which is what makes the showing a
    /// RESURFACE: the user has consented and come back to change it, so the banner is a layer they
    /// have already answered and re-asking is a step backwards.
    ///
    /// Kotlin keys this on `forceShow` alone. This is deliberately stricter: `forceShow` with
    /// nothing stored is a first-time user, and they should still meet the banner first.
    public private(set) var startAtPreferenceCentre = false
    private let attProvider: AttStatusProviding
    private let biometricAuthenticator: BiometricAuthenticating
    private let now: @Sendable () -> Date
    private let onComplete: ([String: Bool]) -> Void
    private let onFailed: (String) -> Void

    /// Verdict from a passed resurface gate, held so the submit that follows does not prompt twice.
    private var resurfaceGateMethod: String?

    /// Test-only seam: whether a resurface-gate verdict is currently stashed. `submit(_:)` has no
    /// phase guard, so proving `dismiss()` clears this in isolation from `load()`'s equivalent
    /// clear needs a direct read - the two modes a container's `biometricGating` supports are
    /// mutually exclusive, so no sequence without a config reload can make a "decision" gate
    /// observably fire from a stashed "resurface" verdict.
    var resurfaceGateMethodForTesting: String? { resurfaceGateMethod }

    /// How the last biometric gate was satisfied ("faceID", "touchID", "unavailable:...", ...), or
    /// nil if none has run.
    ///
    /// Exposed because the SDK runs the gate itself, so the host has no other way to observe the
    /// verdict. The submission deliberately does not carry it (`metadata.authentication` is not on
    /// the wire), so this is purely observational.
    @Published public private(set) var lastGateMethod: String?

    /// The loaded config, kept so `submit` does not have to re-read it from the phase.
    private var config: MobileConfigResponseV1?

    /// The config the flow loaded, once it has. Exposed for a host that needs container detail the
    /// phase does not carry. Nil before the first load.
    public var loadedConfig: MobileConfigResponseV1? { config }

    public init(
        client: ConsentClient,
        containerId: String,
        store: ConsentStore = UserDefaultsConsentStore(),
        region: String? = nil,
        forceShow: Bool = false,
        attProvider: AttStatusProviding = SystemAttStatusProvider(),
        biometricAuthenticator: BiometricAuthenticating = SystemBiometricAuthenticator(),
        now: @escaping @Sendable () -> Date = { Date() },
        onComplete: @escaping ([String: Bool]) -> Void = { _ in },
        onFailed: @escaping (String) -> Void = { _ in }
    ) {
        self.client = client
        self.containerId = containerId
        self.store = store
        self.region = region
        self.forceShow = forceShow
        self.attProvider = attProvider
        self.biometricAuthenticator = biometricAuthenticator
        self.now = now
        self.onComplete = onComplete
        self.onFailed = onFailed
    }

    /// Whether the user must decide before the surface can be dismissed.
    ///
    /// True when the authored surface sets `forceInteraction`, or withholds a close affordance with
    /// `showClose: false` - either way the container is saying "no decision, no dismissal", and a
    /// swipe-away would be a silent non-decision. False in every terminal phase, so a completed flow
    /// can always be torn down.
    public var requiresInteraction: Bool { phase.requiresInteraction }

    // MARK: - load and route

    /// Whether `start()` has already run. The SwiftUI view calls it from `.task`, which fires again
    /// whenever the view reappears - and a second run would reset a REOPENED flow straight back
    /// through the already-decided early exit, closing the sheet the user just asked for.
    private var hasStarted = false

    /// Load the container and route to a phase.
    ///
    /// Runs once. Call `restart()` to deliberately re-run it (after clearing consent, say).
    public func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        await load()
    }

    /// Re-run the load and routing from scratch, whatever state the flow is in. For a host that has
    /// cleared consent and wants the flow to behave as it would on a fresh install.
    public func restart() async {
        hasStarted = true
        await load()
    }

    private func load() async {
        // A resurface gate only ever stands in for the reopen it followed. Clearing it here as
        // well as in dismiss() closes the gap between the two: a load reached via restart() (after
        // a dismissed reopen) must not inherit a verdict from a cycle that never finished.
        resurfaceGateMethod = nil
        phase = .loading
        do {
            await client.useAttStatusProvider(attProvider)
            let config = try await client.loadConfig(containerId: containerId, region: region)
            self.config = config
            let container = config.container

            if !forceShow, try await client.shouldShowBanner() == false, let stored = store.getConsent() {
                finish(stored.decisions)
                return
            }

            // Everything below renders UI, which needs an authored banner. A container without one
            // is a server-side configuration error, not something to paper over with a default
            // surface the tenant never wrote.
            //
            // Except under forceShow. That is a host asking to reopen the preference centre, which
            // is a request to show something, not a claim that consent is outstanding - so a
            // container with nothing to show is a no-op, and the host keeps whatever decision is
            // already stored.
            guard container.banner != nil else {
                if forceShow {
                    if let stored = store.getConsent() {
                        finish(stored.decisions)
                    } else {
                        finish([:])
                    }
                    return
                }
                if ConsentModelResolver.recordsOnLoad(container), let stored = store.getConsent() {
                    finish(stored.decisions)
                    return
                }
                fail("Container missing banner configuration")
                return
            }

            // Stored state is only pre-loaded for a resurface: on a first run the sheet must show
            // the authored defaults, not an empty decision map.
            let storedDecisions = forceShow ? store.getConsent()?.decisions : nil
            // Seeded on the SAME condition as storedDecisions above, and for the same reason. The
            // two halves of a hybrid sheet have to agree about whether this is a resurface:
            // otherwise a save that never touches the TCF section would re-encode every purpose
            // and vendor as denied. Matches Kotlin's
            // `forceShow && config.iab != null` gate in ConsentUiOrchestrator.
            let storedIabConsent = forceShow && config.iab != nil
                ? await client.iabConsentSnapshot()
                : nil
            let iabState = config.iab.map { IabUiState(iab: $0, storedConsent: storedIabConsent) }
            if container.consentModel == ConsentModelResolver.noticeOnly, !config.isDoNotSellEnabled {
                // Notice-only, and not GPP: acknowledge-only surface. A GPP-enabled notice-only
                // container deliberately falls through to the sheet instead, so the user still gets
                // opt-out controls rather than having authored defaults submitted on their behalf.
                phase = .needsNotice(config, ConsentSheetState(container: container))
            } else {
                // `forceShow &&`, not a stored decision alone. Execution only reaches here when
                // forceShow is set OR something went stale, and on the stale path - a structure
                // republish, a configVersion bump, an expiry, a geo-driven consent-model change -
                // a decision IS stored. Keying on that alone would skip the tenant's authored
                // layer-1 disclosure on exactly the re-prompts that disclosure exists for.
                //
                // It also has to agree with `storedDecisions` above, which keys the same question
                // on `forceShow`; otherwise a sheet opened at layer 2 could show authored defaults
                // rather than the stored decision.
                startAtPreferenceCentre = forceShow && store.getConsent() != nil
                phase = .needsConsent(config, ConsentSheetState(
                    container: container,
                    iabState: iabState,
                    storedDecisions: storedDecisions
                ))
            }
            await client.markBannerShown()
        } catch {
            fail(String(describing: error))
        }
    }

    // MARK: - submit

    /// Record the decision currently held in the sheet state and finish the flow.
    ///
    /// Handles the biometric decision gate, the ATT enforcement pass, and the choice between a
    /// hybrid and a category-only submission. Abandoning the gate leaves the phase untouched, so the
    /// surface stays where it is and no decision is recorded.
    public func submit(_ state: ConsentSheetState, submissionMode: String? = nil) async {
        guard let config else { return }

        // The gate runs FIRST: abandoning it must mean the decision never happened.
        //
        // A resurface gate that already passed is consumed here rather than prompting again - the
        // user authenticated to reopen the sheet moments ago, and asking twice for one action reads
        // as a bug. The verdict itself is not carried onto the submission:
        // `metadata.authentication` is not on the wire, so it exists only to suppress the second
        // prompt.
        if resurfaceGateMethod != nil {
            resurfaceGateMethod = nil
        } else if BiometricGatePolicy.requiresGate(container: config.container, action: "decision") {
            let result = await biometricAuthenticator.authenticate(
                allowDeviceCredentialFallback: config.container.biometricGating?.allowDeviceCredentialFallback ?? true,
                reason: UiCopy(overrides: config.container.uiCopy).text(.biometricPromptSubtitle)
            )
            guard case .proceed(let method) = result else { return }
            lastGateMethod = method
        }

        // ATT enforcement: a category linked to ATT cannot be granted while the device permission
        // withholds it, whatever the sheet says.
        let decisions = AttPolicy.sanitisedDecisions(
            state.decisions(), container: config.container, status: attProvider.currentStatus()
        )

        do {
            if let iabState = state.iabState {
                // A container that carries an IAB state but no encode URL is a server-side
                // configuration error: the sheet should never have rendered TCF surfaces against a
                // container that cannot encode. Falling through to a category-only submit would
                // report success on a decision the user never actually got to finish making, so
                // this fails the flow rather than silently downgrading it.
                guard let encodeUrl = config.iabEncodeUrl, !encodeUrl.isEmpty else {
                    SdkLog.signal.warning(
                        "Consent sheet carries an IAB state but the container has no iabEncodeUrl; failing rather than submitting category-only"
                    )
                    fail("Container is configured for IAB consent but carries no iabEncodeUrl")
                    return
                }
                try await client.recordHybridDecision(
                    decisions: decisions,
                    iabEncodeRequestJson: IabEmitter.encodeRequestJson(
                        containerId: config.container.containerId, decision: iabState.decision()
                    ),
                    encodeUrl: encodeUrl,
                    capturedAtIso: isoNow(),
                    submissionMode: submissionMode
                )
            } else {
                try await client.recordDecision(
                    decisions: decisions, capturedAtIso: isoNow(), submissionMode: submissionMode
                )
            }
            finish(decisions)
        } catch {
            fail(String(describing: error))
        }
    }

    /// Dismiss without deciding.
    ///
    /// Completes with an EMPTY map, which is the honest answer: the user declined to choose, and that
    /// is not the same as choosing nothing. Matches Kotlin, whose dismiss path calls
    /// `onComplete(emptyMap())` while its early exits pass real decisions.
    ///
    /// Refused outright while `requiresInteraction` holds, so a container that forces a decision
    /// cannot be dismissed by a host calling this directly.
    public func dismiss() {
        guard !requiresInteraction else { return }
        resurfaceGateMethod = nil
        if let container = config?.container, ConsentModelResolver.recordsOnLoad(container) {
            finish(store.getConsent()?.decisions ?? [:])
            return
        }
        phase = .done([:])
        onComplete([:])
    }

    public func acknowledge(_ state: ConsentSheetState) async {
        guard let config else { return }
        if ConsentModelResolver.recordsOnLoad(config.container) {
            finish(store.getConsent()?.decisions ?? [:])
        } else {
            await submit(state)
        }
    }


    /// Re-open the flow so the user can change a recorded decision, gated when the container's mode
    /// is "resurface". A passed gate is stashed so `submit` does not prompt a second time; an
    /// abandoned one leaves the flow exactly where it was.
    public func reopen() async -> Bool {
        guard let config else { return false }
        if BiometricGatePolicy.requiresGate(container: config.container, action: "resurface") {
            let result = await biometricAuthenticator.authenticate(
                allowDeviceCredentialFallback: config.container.biometricGating?.allowDeviceCredentialFallback ?? true,
                reason: UiCopy(overrides: config.container.uiCopy).text(.biometricPromptSubtitle)
            )
            guard case .proceed(let method) = result else { return false }
            resurfaceGateMethod = method
            lastGateMethod = method
        }
        let storedDecisions = store.getConsent()?.decisions
        startAtPreferenceCentre = storedDecisions != nil
        // Seeded unconditionally here, unlike load()'s forceShow gate: reopen() IS the resurface
        // (it is what a host wires to "Change consent choices"). The category half is restored
        // from storedDecisions, so the TCF half is restored too rather than rebuilt all-off.
        let storedIabConsent = config.iab != nil ? await client.iabConsentSnapshot() : nil
        phase = .needsConsent(config, ConsentSheetState(
            container: config.container,
            iabState: config.iab.map { IabUiState(iab: $0, storedConsent: storedIabConsent) },
            storedDecisions: storedDecisions
        ))
        await client.markBannerShown()
        return true
    }

    // MARK: - private

    /// Terminal success: publish the phase and tell the host.
    ///
    /// ATT enforcement happens HERE, at the single boundary every success path funnels through,
    /// rather than at each of them. The stored-decision exits are why: `needsConsent()` answers on
    /// structure, config version, consent model and expiry, and knows nothing about ATT, so a user
    /// who granted the linked category while ATT was authorized and later revoked it in Settings
    /// is not stale by any of those tests. That exit would otherwise hand the host a granted
    /// linked category on every launch thereafter, and the host would enable tracking the OS
    /// permission withholds.
    ///
    /// `checkAndLogAttStatus` does not close this. It has no call site inside the SDK - it is
    /// entirely host-opt-in - it only acts on a CHANGE of status, and it enforces via
    /// `AttPolicy.enforcementTarget`, which covers denied and restricted but not `notDetermined`.
    /// Sanitising here is not a substitute for it: that API still owns durable enforcement and the
    /// audit receipt that goes with it. This owns the narrower guarantee that nothing this model
    /// reports to a host can claim a grant the device permission currently withholds.
    ///
    /// Deliberately does NOT rewrite the stored record. The user's actual choice stays on file, so
    /// re-authorising ATT restores it without re-prompting, which is what `sanitisedDecisions`
    /// means by "authorized -> the user's choice stands". Persisting from here would also mean a
    /// write and a queued receipt on an ordinary no-op launch. Idempotent, so the paths that
    /// already sanitised before persisting (the headless exit, the interactive submit) pass
    /// through unchanged.
    private func finish(_ decisions: [String: Bool]) {
        let reported: [String: Bool]
        if let container = config?.container {
            reported = AttPolicy.sanitisedDecisions(
                decisions, container: container, status: attProvider.currentStatus()
            )
        } else {
            // No config means no container to resolve a linked category against, so there is
            // nothing to enforce. Reachable only for `finish([:])`-shaped exits.
            reported = decisions
        }
        phase = .done(reported)
        onComplete(reported)
    }

    private func fail(_ message: String) {
        phase = .failed(message)
        onFailed(message)
    }

    private func isoNow() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: now())
    }
}

extension ConsentFlowModel.Phase {

    /// Whether this phase forbids dismissal without a decision.
    ///
    /// Lives on the phase rather than the model because it is a pure function of the phase, and
    /// because both consumers need it that way. `ConsentFlowModel.requiresInteraction` reads it for
    /// the current phase; the UIKit presenter reads it for the phase `$phase` is PUBLISHING.
    /// `@Published` fires in `willSet`, so a subscriber that reached back through the model would
    /// see the outgoing phase and set `isModalInPresentation` one transition behind - harmless on
    /// the way in, but on the way out it would leave a finished sheet permanently undismissable.
    ///
    /// Keeping it off the model also keeps the presenter's subscription from capturing the model:
    /// the model already reaches the hosting controller through its completion handlers, so a
    /// closure capturing the model back would close a retain cycle and leak the sheet.
    /// Whether an interactive (swipe) dismissal must be blocked.
    ///
    /// Deliberately a WIDER test than `requiresInteraction`, and the two are not interchangeable.
    /// `requiresInteraction` answers "did the host get a dismissal path at all", which is resolved
    /// once, from the banner, before any layer is on screen. A swipe, though, can happen on layer
    /// 2, where the preference centre's own `forceInteraction` / `showClose` apply - and those are
    /// invisible to a banner-only test, so a container forcing a decision on layer 2 could be
    /// swiped away with nothing recorded.
    ///
    /// So this ORs the two layers: the gesture is disabled if EITHER surface forbids dismissal.
    /// It does not over-restrict layer 1, because the close BUTTON is a separate decision made per
    /// layer in `ConsentSheet.canDismiss`. A layer-1 user of such a container keeps their close
    /// control and only loses the swipe, which is an ordinary iOS pattern; a layer-2 user loses
    /// both, which is what the tenant asked for.
    var blocksInteractiveDismissal: Bool {
        switch self {
        case .needsConsent(let config, _), .needsNotice(let config, _):
            if requiresInteraction { return true }
            guard let pc = config.container.preferenceCenter else { return false }
            return pc.forceInteraction || !pc.showClose
        case .loading, .done, .failed:
            return false
        }
    }

    var requiresInteraction: Bool {
        switch self {
        case .needsConsent(let config, _):
            // A GPP container forces interaction whatever the banner says. Dismissing without a
            // decision leaves the IABGPP_* keys unwritten, so an ad SDK reading them sees NO signal
            // rather than an opt-out. Kotlin does this by passing a nil onDismiss for the same
            // reason.
            if config.isDoNotSellEnabled, !ConsentModelResolver.recordsOnLoad(config.container) { return true }
            guard let banner = config.container.banner else { return false }
            return banner.forceInteraction || !banner.showClose
        case .needsNotice(let config, _):
            guard let banner = config.container.banner else { return false }
            return banner.forceInteraction || !banner.showClose
        case .loading, .done, .failed:
            return false
        }
    }
}
