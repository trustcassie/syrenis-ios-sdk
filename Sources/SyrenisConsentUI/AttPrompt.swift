import SwiftUI
import SyrenisConsentCore
#if canImport(UIKit)
import UIKit
#endif

/// Observable state behind the managed ATT prompt surface. Mirrors the device status via the
/// AttStatusProviding seam, selects the pre/post prompt, and runs the native authorization
/// request. Owned by the presenting view as a @StateObject.
@MainActor
public final class AttUiState: ObservableObject, Identifiable {

    @Published public private(set) var status: AttAuthorizationStatus
    public let copy: MobileAttConfig
    private let provider: AttStatusProviding

    public init(copy: MobileAttConfig, provider: AttStatusProviding) {
        self.copy = copy
        self.provider = provider
        self.status = provider.currentStatus()
    }

    /// Pre-prompt while the native dialog has never been answered; post-prompt otherwise.
    public var promptKind: AttPromptKind { AttPolicy.promptKind(for: status) }

    /// Pre-prompt Continue: trigger the native ATT dialog and follow its outcome. Safe to call
    /// when the status is already determined - the system resolves immediately without showing
    /// the dialog (the system shows it at most once per install).
    @discardableResult
    public func continueTapped() async -> AttAuthorizationStatus {
        status = await provider.requestAuthorization()
        return status
    }

    /// Re-read the device status. Call on scene activation: the user can change the tracking
    /// permission in device Settings at any time.
    public func refresh() {
        status = provider.currentStatus()
    }
}

/// The managed ATT prompt. Auto-selects:
///  - PRE-prompt (status not determined): container-served education copy, a Continue CTA that
///    triggers the native ATT dialog, and a cancel action.
///  - POST-prompt (status determined): the system does not show the native dialog again, so
///    this explains the current state and deep-links to device Settings.
///
/// ALL copy comes from the container att block - nothing is hardcoded. CTAs take the raw
/// `primary` token (see ThemePalette) and share one text treatment.
public struct AttPromptView: View {

    @ObservedObject private var state: AttUiState
    private let palette: ThemePalette
    /// Called with the final status after the pre-prompt resolves the native dialog, after the
    /// user cancels the pre-prompt (status unchanged), or when the post-prompt is dismissed.
    /// Hosts pass the status straight to ConsentClient.checkAndLogAttStatus.
    private let onComplete: (AttAuthorizationStatus) -> Void

    @Environment(\.openURL) private var openURL

    public init(
        state: AttUiState,
        palette: ThemePalette,
        onComplete: @escaping (AttAuthorizationStatus) -> Void
    ) {
        self.state = state
        self.palette = palette
        self.onComplete = onComplete
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch state.promptKind {
            case .prePrompt: prePrompt
            case .postPrompt: postPrompt
            }
        }
        .padding(20)
        .background(palette.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("att-prompt")
    }

    @ViewBuilder
    private var prePrompt: some View {
        Text(state.copy.prePromptTitle)
            .font(.title2.weight(.semibold))
            .foregroundColor(palette.text)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("att-pre-title")
        Text(state.copy.prePromptBody)
            .font(.body)
            .foregroundColor(palette.text)
            .accessibilityIdentifier("att-pre-body")

        VStack(spacing: 10) {
            Button {
                Task {
                    let outcome = await state.continueTapped()
                    onComplete(outcome)
                }
            } label: {
                Text(state.copy.prePromptContinueLabel)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.primary)
            .accessibilityIdentifier("att-continue")

            // Matching text treatment: same font, size, and weight as the primary CTA.
            Button {
                onComplete(state.status)
            } label: {
                Text(state.copy.prePromptCancelLabel)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .tint(palette.primary)
            .accessibilityIdentifier("att-cancel")
        }
    }

    @ViewBuilder
    private var postPrompt: some View {
        Text(state.copy.postPromptTitle)
            .font(.title2.weight(.semibold))
            .foregroundColor(palette.text)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("att-post-title")
        Text(state.copy.postPromptBody)
            .font(.body)
            .foregroundColor(palette.text)
            .accessibilityIdentifier("att-post-body")

        Button {
            #if canImport(UIKit)
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
            #endif
            onComplete(state.status)
        } label: {
            Text(state.copy.postPromptSettingsLabel)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.primary)
        .accessibilityIdentifier("att-open-settings")
    }
}
