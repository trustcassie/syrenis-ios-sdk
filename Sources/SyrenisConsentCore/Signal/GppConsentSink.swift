import Foundation

/// Emits the US-privacy GPP string on every recorded decision, so the `IABGPP_*` keys always
/// reflect current category consent.
///
/// This is why GPP emission needs no host call and no dedicated confirm button: it rides
/// `ConsentClient.recordDecision` like every other signal. There is no separate Do-Not-Sell
/// screen: a GPP container routes to the category sheet, whose toggles ARE the opt-out controls,
/// matching Android.
///
/// The usnat opt-out axes are derived from the container's authored MSPA opt-out category keys and
/// the live decision map by `GppOptOutMapper` (matching the web banner). Emission is gated
/// on `MobileConfigResponseV1.isDoNotSellEnabled`, so a non-MSPA or disabled container emits
/// nothing at all.
///
/// GPC is not set here: mobile has no browser Global Privacy Control signal and the SDK applies no
/// device-level one, so `GppDecision.gpc` stays at its `false` default. MSPA mode flags,
/// notice trits and offline retry are the emitter's concern, untouched by this sink.
///
/// Config-aware because `gppEncodeUrl` and `mspa` live on the resolved config, not the container.
public struct GppConsentSink: ConfigAwareConsentSink {

    /// The emit action, injected so the sink is testable without a transport and so a host can
    /// route emission through its own pipeline.
    private let emit: @Sendable (MobileConfigResponseV1, GppDecision) async -> Void

    public init(emit: @escaping @Sendable (MobileConfigResponseV1, GppDecision) async -> Void) {
        self.emit = emit
    }

    /// Production sink: emits through a `GppEmitter`, which persists the `IABGPP_*` keys on success
    /// and queues the encode for retry when offline.
    ///
    /// **Pass an emitter built on the same queue as the `ConsentClient`.** Both default to
    /// `UserDefaultsSubmissionQueue()`, so the default paths coincide, but a host that injects a
    /// custom queue into the client and takes this default gets two separate queues: the client's
    /// `flushPending` would not drain the GPP encodes, and - the part that matters - a consent
    /// withdrawal would not bump their clear epoch, so a queued encode could outlive the consent it
    /// was derived from.
    public static func `default`(emitter: GppEmitter = GppEmitter()) -> GppConsentSink {
        GppConsentSink { config, decision in
            _ = await emitter.emitGpp(
                containerId: config.container.containerId,
                encodeUrl: config.gppEncodeUrl,
                decision: decision,
                mspa: config.mspa
            )
        }
    }

    public func onConsent(decisions: [String: Bool], config: MobileConfigResponseV1) async throws {
        guard config.isDoNotSellEnabled, let mspa = config.mspa else {
            SdkLog.signal.debug("MSPA not enabled for this container; emitting no GPP string")
            return
        }
        await emit(config, GppDecision(usnat: GppOptOutMapper.usnatDecision(mspa: mspa, decisions: decisions)))
    }
}
