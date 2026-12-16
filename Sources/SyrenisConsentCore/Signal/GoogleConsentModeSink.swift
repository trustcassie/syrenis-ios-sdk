import Foundation

/// Applies mapped Consent Mode v2 signals to a consent backend. The seam exists so the sink can be
/// tested without Firebase, and so a host can substitute its own analytics stack.
public protocol ConsentModeApplier: Sendable {
    func apply(_ signals: [String: ConsentState])
}

/// Default applier: does nothing. Chosen deliberately as the default rather than a Firebase applier,
/// matching the Kotlin default chain - Firebase forwarding is opt-in via
/// `FirebaseConsentModeAutoApply`, so the SDK never silently writes to a host's analytics backend.
public struct NoOpConsentModeApplier: ConsentModeApplier {
    public init() {}
    public func apply(_ signals: [String: ConsentState]) {}
}

/// Maps a recorded decision to Consent Mode v2 signals and applies them.
///
/// **Emits nothing when the container carries no `consentSignals` block, when "googleConsentMode"
/// is not among its `signalingMethods`, or when it carries no triggers.** None of those is a
/// defensive guard; each is the contract. On the block and the triggers: the hardcoded fallback in
/// `ConsentSignalMapper.map` keys off "analytics" / "marketing", while a server-driven container
/// keys its decisions by category GUID, so falling back would emit confidently wrong values instead
/// of none. On the methods: see the gate in `onConsent`.
///
/// Matches the web banner, which is the reference implementation for all three, and the Android
/// SDK. Keep the `signalingMethods` gate: a tenant who deactivates the Google Consent Mode adapter
/// must get no Consent Mode signals, whatever triggers the matrix still holds.
public struct GoogleConsentModeSink: ConsentSink {

    private let applier: ConsentModeApplier

    public init(applier: ConsentModeApplier = NoOpConsentModeApplier()) {
        self.applier = applier
    }

    public func onConsent(decisions: [String: Bool], container: MobileConsentContainer) async throws {
        guard let config = container.consentSignals else {
            SdkLog.signal.debug("No consentSignals block on the container; emitting no Consent Mode signals")
            return
        }
        // `signalingMethods` is the active-adapter set and it is authoritative: the matrix can carry
        // triggers an admin authored but never activated, so trigger presence alone does not mean
        // the tenant wants Consent Mode signals written to their analytics backend. The web banner
        // is the reference implementation: it reports Consent Mode disabled unless
        // "googleConsentMode" is in the active set, even if matrix entries exist for it - and the
        // sibling GtmEventFirer already enforces its own equivalent gate here.
        //
        // No either/or here, unlike GTM. GTM deliberately activates on googleTagManager OR
        // googleConsentMode, because its lifecycle events need no tenant config; Consent Mode has
        // no such second stream, so it gates on its own method only. Do not "harmonise" the two.
        guard config.signalingMethods.contains("googleConsentMode") else {
            SdkLog.signal.debug("googleConsentMode not in signalingMethods; emitting no Consent Mode signals")
            return
        }
        guard let triggers = config.triggers, !triggers.isEmpty else {
            SdkLog.signal.debug("consentSignals carries no triggers; emitting no Consent Mode signals")
            return
        }
        let signals = ConsentSignalMapper.mapFromConfig(
            config: config, decisions: decisions, container: container
        )
        applier.apply(signals.asMap())
    }
}

/// Typed outcome of one reflective Firebase call.
enum FirebaseApplyOutcome: Sendable, Equatable {
    case applied
    case notApplied(reason: String)
}

/// The single place in the SDK that reaches into Firebase Analytics.
///
/// **No Firebase dependency.** Resolution is via the ObjC runtime (`NSClassFromString` /
/// `NSSelectorFromString`), so the SDK carries no Firebase import and a host without Firebase gets
/// a no-op rather than a link error. The class name, selectors and the "granted"/"denied" string
/// constants are Firebase's own documented values.
///
/// Both consent-forwarding paths funnel through here - this applier (used when a host wires it into
/// `GoogleConsentModeSink`) and `FirebaseConsentModeAutoApply` - so the awkward `objc_msgSend`
/// dispatch below exists once rather than twice.
public struct FirebaseConsentModeApplier: ConsentModeApplier {

    /// Injectable ObjC class lookup. Tests substitute it to exercise the not-applied paths without
    /// registering a stub class.
    private let classLookup: @Sendable (String) -> AnyClass?

    public init(classLookup: @escaping @Sendable (String) -> AnyClass? = { NSClassFromString($0) }) {
        self.classLookup = classLookup
    }

    /// Forwards `signals` to Firebase, discarding the outcome. Signalling failures must never
    /// affect consent enforcement, so there is nothing for a sink to do with a failure.
    public func apply(_ signals: [String: ConsentState]) {
        _ = applyWithResult(signals)
    }

    /// Forwards `signals` and reports what happened. Used by `FirebaseConsentModeAutoApply`, which
    /// surfaces the outcome to hosts and to the sample app's inspector.
    func applyWithResult(_ signals: [String: ConsentState]) -> FirebaseApplyOutcome {
        guard let firClass = classLookup("FIRAnalytics") else {
            return .notApplied(reason: "FIRAnalytics class not found; Firebase SDK is not linked")
        }
        let selector = NSSelectorFromString("setConsent:")
        guard firClass.responds(to: selector) else {
            return .notApplied(reason: "FIRAnalytics does not respond to setConsent: - Firebase version mismatch")
        }

        // Firebase's documented Consent Mode v2 keys and values.
        var consentDict: [String: String] = [:]
        for (key, state) in signals {
            consentDict[key] = state == .granted ? "granted" : "denied"
        }

        // `responds(to:)` proves the ObjC message path resolves, but `class_getClassMethod` returns
        // nil when the selector is served by forwarding rather than a real class-method entry, and
        // `method_getImplementation(nil)` is undefined behaviour. Guard before taking the IMP.
        guard let classMethod = class_getClassMethod(firClass, selector) else {
            return .notApplied(
                reason: "FIRAnalytics responds to setConsent: only via forwarding; direct class method entry required for safe IMP dispatch"
            )
        }

        // The third parameter MUST be NSDictionary, not the Swift [String: String] value type:
        // against real Firebase the compiled IMP expects an ObjC object pointer, and passing a
        // bridged Swift Dictionary is undefined behaviour. Casting through a @convention(c)
        // function pointer also avoids the compiler resolving to NSObject.perform(_:with:).
        typealias SetConsentFn = @convention(c) (AnyClass, Selector, NSDictionary) -> Void
        let fn = unsafeBitCast(method_getImplementation(classMethod), to: SetConsentFn.self)
        fn(firClass, selector, consentDict as NSDictionary)
        return .applied
    }
}
