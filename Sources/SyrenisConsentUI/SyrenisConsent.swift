import Combine
import SwiftUI
import SyrenisConsentCore
#if canImport(UIKit)
import UIKit
#endif

/// The SDK's public facade: one entry point per host style.
///
/// SwiftUI hosts embed `SyrenisConsentUI` directly. UIKit hosts call `present(from:)` and never
/// touch `UIHostingController` - which is the point. UIKit remains common in enterprise iOS, and
/// leaving those hosts to wrap the SwiftUI view themselves would give them more integration work
/// than any Android host has.
///
/// Both paths build the same `ConsentFlowModel`, so there is one flow with two doors.
public enum SyrenisConsent {

    /// Build a `ConsentClient` wired to the production transport, store and **default sink chain**.
    ///
    /// This is the entry point a host should use. `ConsentClient(sinks:)` defaults to an EMPTY chain,
    /// so a host constructing the client directly gets no Consent Mode signals, no GTM events and no
    /// GPP emission - everything appears to work and nothing is signalled. The Android SDK
    /// installs the same defaults; this is its counterpart.
    ///
    /// The chain:
    ///  - `GoogleConsentModeSink` with a NO-OP applier. Deliberate: the SDK must never write to a
    ///    host's analytics backend uninvited. Pass `consentModeApplier: FirebaseConsentModeApplier()`
    ///    to opt in, or use the `FirebaseConsentModeAutoApply` adapter.
    ///  - `GtmEventSink`, primed from stored consent so a fresh session does not re-announce consent
    ///    the user gave weeks ago.
    ///  - `GppConsentSink`, which short-circuits for non-MSPA containers and is therefore safe in the
    ///    default chain.
    ///
    /// iOS notifies `ConsentEvents` directly from `recordDecision` rather than through a sink.
    ///
    /// - Parameter defaults: the suite `store`, `queue` and both emitters default to when the
    ///   caller does not pass one explicitly. Defaults to `.standard`. A host on an App Group
    ///   suite MUST pass it here, or `IabEmitter`/`GppEmitter` write IABTCF_*/IABGPP_* keys to
    ///   `.standard` regardless of where the rest of the SDK's state lives. Whichever suite is
    ///   passed becomes the exposure boundary for TCF/GPP/US-Privacy strings and queued
    ///   submissions: an App Group suite shared with extensions or a companion app makes that
    ///   consent state readable by those processes too.
    /// - Parameter queue: shared by the client AND the GPP sink's emitter. They must be the same
    ///   queue: with two, a consent withdrawal would not bump the clear epoch of the queued GPP
    ///   encodes, so one could outlive the consent it derived from.
    /// - Parameter bundledConfigURL: a config JSON shipped in the app. When set, a config fetch that
    ///   fails with a `URLError` (no network) is answered from this file; a server error never is.
    ///   The sink chain is the same with or without it. A file that cannot be read or parsed counts
    ///   as no bundle, so the offline error surfaces rather than a decode error.
    public static func client(
        configBaseUrl: String? = nil,
        tenantId: String? = nil,
        defaults: UserDefaults = .standard,
        store: ConsentStore? = nil,
        queue: SubmissionQueue? = nil,
        consentModeApplier: ConsentModeApplier = NoOpConsentModeApplier(),
        gtmEmitter: GtmEventEmitter = FirebaseGtmEventEmitter(),
        additionalSinks: [ConsentSink] = [],
        iabEmitter: IabEmitter? = nil,
        gppEmitter: GppEmitter? = nil,
        attStatusProvider: AttStatusProviding = SystemAttStatusProvider(),
        bundledConfigURL: URL? = nil
    ) -> ConsentClient {
        let resolvedStore = store ?? UserDefaultsConsentStore(defaults: defaults)
        let resolvedQueue = queue ?? UserDefaultsSubmissionQueue(defaults: defaults)
        // ONE emitter each, shared between the sink that emits inline and the client that drains
        // the queue. Two instances would be two configurations, the sink's and the drain's, and a
        // host on a non-default defaults suite could get its inline and drained emissions in
        // different places.
        let resolvedIabEmitter = iabEmitter ?? IabEmitter(defaults: defaults, queue: resolvedQueue)
        let resolvedGppEmitter = gppEmitter ?? GppEmitter(defaults: defaults, queue: resolvedQueue)
        let http = HttpConsentTransport(configBaseUrl: configBaseUrl, tenantId: tenantId)
        let transport: ConsentTransport
        if let bundledConfigURL {
            transport = BundleFallbackConsentTransport(delegate: http) {
                try? BundledConfig.load(from: bundledConfigURL)
            }
        } else {
            transport = http
        }
        return ConsentClient(
            transport: transport,
            store: resolvedStore,
            queue: resolvedQueue,
            sinks: [
                GoogleConsentModeSink(applier: consentModeApplier),
                GtmEventSink(firer: GtmEventFirer(emitter: gtmEmitter), store: resolvedStore),
                GppConsentSink.default(emitter: resolvedGppEmitter),
            ] + additionalSinks,
            iabEmitter: resolvedIabEmitter,
            gppEmitter: resolvedGppEmitter,
            attStatusProvider: attStatusProvider,
            allowLoopbackSubmit: isDebugBuild
        )
    }

    // The Android factory enables the same loopback exception for a debuggable host. SwiftPM compiles
    // this module in the host app's configuration, so DEBUG here is the host's Debug build.
    private static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// Whether `categoryKey` is granted in the recorded decision. False for an unknown category or
    /// when nothing has been recorded: the gate reads the recorded decision only, so nothing is
    /// granted before the user acts.
    public static func isGranted(_ categoryKey: String, defaults: UserDefaults = .standard) -> Bool {
        categoryConsents(defaults: defaults)[categoryKey] == true
    }

    /// Whether a decision has been recorded on this install, to tell a first launch from a return.
    public static func hasStoredDecision(defaults: UserDefaults = .standard) -> Bool {
        UserDefaultsConsentStore(defaults: defaults).getConsent() != nil
    }

    /// The recorded per-category decisions, empty when none has been recorded.
    public static func categoryConsents(defaults: UserDefaults = .standard) -> [String: Bool] {
        UserDefaultsConsentStore(defaults: defaults).getConsent()?.decisions ?? [:]
    }

    /// Consent Mode v2 signals derived from the recorded decisions with the default four-category
    /// mapping. All denied when nothing has been recorded.
    public static func consentModeSignals(defaults: UserDefaults = .standard) -> ConsentSignals {
        ConsentSignalMapper.map(categoryConsents(defaults: defaults))
    }

    /// Build the flow model, for a host that wants to own presentation itself.
    @MainActor
    public static func flow(
        client: ConsentClient,
        containerId: String,
        store: ConsentStore = UserDefaultsConsentStore(),
        region: String? = nil,
        forceShow: Bool = false,
        onComplete: @escaping ([String: Bool]) -> Void = { _ in },
        onFailed: @escaping (String) -> Void = { _ in }
    ) -> ConsentFlowModel {
        ConsentFlowModel(
            client: client,
            containerId: containerId,
            store: store,
            region: region,
            forceShow: forceShow,
            onComplete: onComplete,
            onFailed: onFailed
        )
    }

    #if canImport(UIKit) && !os(watchOS)

    /// Present the consent flow modally from a UIKit view controller.
    ///
    /// The SDK owns the hosting controller, the presentation and the dismissal. Dismissal is driven
    /// by the flow reaching a terminal phase, not by the host: a host that had to dismiss us itself
    /// would be back to orchestrating.
    ///
    /// `forceInteraction` and `showClose: false` are honoured inside `SyrenisConsentUI`, which
    /// disables interactive dismissal while a decision is outstanding - so the guarantee holds for a
    /// SwiftUI host presenting the view itself, not just for this presenter.
    ///
    /// Teardown runs through one path for every terminal outcome, success and failure alike. That is
    /// the case most likely to leave a hosting controller retained on screen over the host's UI.
    ///
    /// - Returns: the presented controller, for a host that needs to inspect or tear it down early.
    @discardableResult
    @MainActor
    public static func present(
        from presenter: UIViewController,
        client: ConsentClient,
        containerId: String,
        store: ConsentStore = UserDefaultsConsentStore(),
        region: String? = nil,
        forceShow: Bool = false,
        animated: Bool = true,
        onComplete: @escaping ([String: Bool]) -> Void = { _ in },
        onFailed: @escaping (String) -> Void = { _ in }
    ) -> UIViewController {
        // Declared before the model so the completion handlers can capture it. Assigned exactly
        // once, below.
        //
        // WEAK, and it has to be. The controller owns the model - `SyrenisConsentUI` holds it in a
        // @StateObject and the controller holds the view - and the model reaches back here through
        // `onComplete`/`onFailed`, which capture `dismiss`, which captures this variable's box. A
        // strong reference would therefore close a model <-> controller cycle and leak both for the
        // lifetime of the process, once per presentation, with the sheet's whole object graph
        // attached. Nothing outside would ever notice: the sheet dismisses correctly either way.
        //
        // Weak is safe because UIKit owns the controller for exactly as long as this needs it: a
        // presenting view controller retains what it presented. If it has already gone, `dismiss`
        // takes the nil branch below and still runs `afterwards()`, so the host is told either way.
        weak var hosting: UIViewController?

        // One teardown path for every terminal outcome, so a dismissal cannot be missed on the
        // failure branch and leave the sheet on screen over the host's UI.
        let dismiss: @MainActor (@escaping () -> Void) -> Void = { afterwards in
            guard let controller = hosting, controller.presentingViewController != nil else {
                afterwards()
                return
            }
            controller.dismiss(animated: animated) { afterwards() }
        }

        let model = ConsentFlowModel(
            client: client,
            containerId: containerId,
            store: store,
            region: region,
            forceShow: forceShow,
            onComplete: { decisions in
                MainActor.assumeIsolated { dismiss { onComplete(decisions) } }
            },
            onFailed: { message in
                MainActor.assumeIsolated { dismiss { onFailed(message) } }
            }
        )

        // `.interactiveDismissDisabled` inside SyrenisConsentUI governs SwiftUI-owned
        // presentations. It does NOT reach a UIHostingController presented by UIKit, which honours
        // `isModalInPresentation` instead - so without the tracking below a user could swipe away a
        // sheet the tenant marked `forceInteraction` (or `showClose: false`) and record no decision,
        // no withdrawal and no receipt. Both mechanisms are kept: each covers the door the other
        // cannot see.
        let controller = ConsentHostingController(rootView: SyrenisConsentUI(model: model))

        // Set explicitly rather than left to the subscription below. `@Published` does republish
        // its current value to a new subscriber, so the sink would seed this anyway, but relying
        // on that would make the starting state depend on an emission detail of Combine rather
        // than on something this function states.
        controller.isModalInPresentation = model.phase.blocksInteractiveDismissal

        // Tracked rather than set once, in BOTH directions. Set-once would miss a container that
        // turns out to force interaction (the phase is still `.loading` here, so nothing is known
        // yet); release is just as load-bearing, because a completed flow whose terminal phase
        // permits dismissal would otherwise stay stuck on screen.
        //
        // Deliberately the same rule as the SwiftUI door's `.interactiveDismissDisabled`, loading
        // window included: locking during the load would fail closed, but it would also strand a
        // user behind a spinner for as long as the config fetch takes, and it would make the two
        // entry points behave differently - which is the thing this presenter exists to avoid.
        //
        // The cancellable is owned by the controller, so the subscription dies with the sheet, and
        // the closure captures neither the model nor the controller strongly. `[weak controller]`
        // is the important half: the controller owns this subscription, so a strong capture would
        // be a self-reference that outlives every external owner. Reading the phase off the
        // argument rather than through `model` keeps the model out of the closure entirely - see
        // the note on `hosting` above for why a reference back to the controller is a cycle.
        controller.phaseTracking = model.$phase.sink { [weak controller] newPhase in
            MainActor.assumeIsolated {
                controller?.isModalInPresentation = newPhase.blocksInteractiveDismissal
            }
        }

        hosting = controller
        presenter.present(controller, animated: animated)
        return controller
    }

    /// `UIHostingController` that owns the `$phase` subscription keeping `isModalInPresentation` in
    /// step with the flow. A plain hosting controller has nowhere to put the cancellable, and
    /// letting it deallocate immediately would silently stop the tracking - the flag would freeze
    /// at whatever the `.loading` phase implied and never follow the resolved container.
    ///
    /// Deliberately concrete rather than generic over `Content`: this presenter only ever hosts
    /// `SyrenisConsentUI`, and a non-generic subclass keeps initialiser inheritance from
    /// `UIHostingController` trivially unambiguous.
    private final class ConsentHostingController: UIHostingController<SyrenisConsentUI> {
        var phaseTracking: AnyCancellable?
    }

    #endif
}
