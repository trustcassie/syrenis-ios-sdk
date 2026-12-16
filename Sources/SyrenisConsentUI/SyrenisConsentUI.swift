import SwiftUI
import SyrenisConsentCore

/// The SDK's consent UI: one view, and the host is done.
///
/// Deliberately thin. Everything that decides anything - loading, routing, gating, submission -
/// lives in `ConsentFlowModel`, so this type only maps a phase to a surface. That split is what
/// lets the UIKit presenter be the same flow rather than a second implementation of it.
///
/// ```swift
/// SyrenisConsentUI(client: client, containerId: containerId) { decisions in
///     // consent recorded (or restored); react if you want to
/// }
/// ```
public struct SyrenisConsentUI: View {

    @StateObject private var model: ConsentFlowModel

    /// Builds the flow. `client` should already carry its sinks, so signalling happens as a side
    /// effect of recording a decision.
    public init(
        client: ConsentClient,
        containerId: String,
        store: ConsentStore = UserDefaultsConsentStore(),
        region: String? = nil,
        forceShow: Bool = false,
        attProvider: AttStatusProviding = SystemAttStatusProvider(),
        biometricAuthenticator: BiometricAuthenticating = SystemBiometricAuthenticator(),
        onComplete: @escaping ([String: Bool]) -> Void = { _ in },
        onFailed: @escaping (String) -> Void = { _ in }
    ) {
        _model = StateObject(wrappedValue: ConsentFlowModel(
            client: client,
            containerId: containerId,
            store: store,
            region: region,
            forceShow: forceShow,
            attProvider: attProvider,
            biometricAuthenticator: biometricAuthenticator,
            onComplete: onComplete,
            onFailed: onFailed
        ))
    }

    /// Drives an externally-owned model. Used by the UIKit presenter, which needs to hold the model
    /// to observe completion, and by hosts that want to call `reopen()` themselves.
    public init(model: ConsentFlowModel) {
        _model = StateObject(wrappedValue: model)
    }

    public var body: some View {
        ZStack {
            // `.task` hangs off this zero-size anchor rather than `content`, because modifiers on
            // an `EmptyView` never run, and `.loading` renders one: the load would never start.
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .task { await model.start() }
            content
        }
            // Applied here rather than in the UIKit presenter so BOTH entry points honour it: a
            // SwiftUI host presenting this in a .sheet gets the same guarantee as a UIKit host.
            //
            // blocksInteractiveDismissal, not requiresInteraction: the gesture can be made on the
            // preference centre, whose own forceInteraction / showClose the banner-derived flag
            // cannot see. The close BUTTON stays per-layer, in ConsentSheet.canDismiss.
            .interactiveDismissDisabled(model.phase.blocksInteractiveDismissal)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            // Nothing until there is a surface to show. A spinner here sits over the host's own
            // screen for the whole config fetch, and for a user who needs no banner at all it is
            // the only thing the SDK ever draws.
            EmptyView()

        case .needsConsent(let config, let state):
            // iabConfig is what makes the hybrid sheet render its TCF half; the state alone carries
            // the decision, not the vendor list it was built from.
            ConsentSheet(
                state: state,
                // A resurface opens on layer 2: the user already answered the banner.
                startAtPreferenceCenter: model.startAtPreferenceCentre,
                iabConfig: config.iab,
                // Nil when the container forces a decision, which is what removes the close control.
                onDismiss: model.requiresInteraction ? nil : { model.dismiss() },
                onAcknowledge: { Task { await model.acknowledge(state) } }
            ) { _, submissionMode in
                // The sheet hands back its own decision map, but the model reads it from the state
                // so the ATT pass and the hybrid branch see exactly what was on screen.
                Task { await model.submit(state, submissionMode: submissionMode) }
            }
            .accessibilityIdentifier("syrenis-consent-sheet")

        case .needsNotice(_, let state):
            // Same sheet as any other container. A notice is not a distinct surface - it is a
            // container that authors a banner and no preference centre, so layer 1 IS the notice
            // and the authored `acknowledge` button is what completes it. Mirrors Kotlin's
            // ConsentUiOrchestrator, whose NeedsNotice branch renders ConsentSheet with no iabConfig
            // and no jump to layer 2.
            ConsentSheet(
                state: state,
                startAtPreferenceCenter: false,
                iabConfig: nil,
                onDismiss: model.requiresInteraction ? nil : { model.dismiss() },
                onAcknowledge: { Task { await model.acknowledge(state) } }
            ) { _, submissionMode in
                Task { await model.submit(state, submissionMode: submissionMode) }
            }
            .accessibilityIdentifier("syrenis-consent-sheet")

        case .done:
            // Nothing: the flow is over and the host was told. A "consent recorded" placeholder
            // here would leave SDK text on screen instead of the host's app.
            EmptyView()

        case .failed(let message):
            // Equally quiet. The host got onFailed and owns what the user sees; the SDK putting its
            // own error screen over the app would be worse than showing nothing.
            EmptyView()
                .accessibilityIdentifier("syrenis-failed")
                .accessibilityLabel(message)
        }
    }
}
