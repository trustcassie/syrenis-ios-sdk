import SwiftUI
import SyrenisConsentCore

/// A button action the SDK knows how to perform.
///
/// Parsed from the authored `BannerButtonDto.action` string. An unrecognised action yields nil, and
/// the button is not rendered at all: a control that does nothing is worse than an absent one,
/// because the user taps it and concludes consent is broken. Mirrors Kotlin's `ButtonAction`.
public enum ConsentButtonAction: String, Sendable, Equatable, CaseIterable {
    /// Grant every optional category or service.
    case acceptAll = "accept_all"
    /// Deny every optional category or service.
    case rejectAll = "reject_all"
    /// Move from the banner to the preference centre.
    case openPreferenceCenter = "open_preference_center"
    /// Record whatever the toggles currently say.
    case savePreferences = "save_preferences"
    /// Acknowledge a notice: records the authored defaults, which is the only decision a
    /// notice-only container offers.
    case acknowledge
    /// Opt out of sale and sharing. Distinct from `rejectAll`: it denies only the `gpcSensitive`
    /// categories (services, in service mode) and leaves every other choice as it stands. The
    /// button's id is `do_not_sell`; the CDN sends its action as `opt_out_sale`.
    case doNotSell = "opt_out_sale"

    /// Nil for an action this SDK version does not know. A newer server must be able to author a new
    /// action without breaking an older SDK.
    public static func from(_ action: String) -> ConsentButtonAction? {
        ConsentButtonAction(rawValue: action)
    }
}

/// Renders the container's authored buttons.
///
/// The tenant owns the labels, the actions and which buttons exist at all, so a copy or CTA change
/// ships without an app release. The SDK owns only the layout and the styling.
///
/// **Ordering is not the authored array order.** Buttons are sorted so that everything else comes
/// first in its authored order, then `accept_all`, then `reject_all`, sorting on `id` rather
/// than `action`. This matches the Android SDK's behaviour.
///
/// A button whose action this SDK cannot perform is dropped rather than rendered inert.
struct DynamicButtonList: View {

    let buttons: [BannerButtonDto]
    let palette: ThemePalette
    let onAction: (ConsentButtonAction) -> Void

    /// Filled primary CTA for these two ids; outlined secondary for everything else. Keyed on id,
    /// as Kotlin does.
    private static let primaryCtaIds: Set<String> = ["accept_all", "reject_all", "acknowledge"]

    private var renderable: [(button: BannerButtonDto, action: ConsentButtonAction)] {
        buttons
            .compactMap { button in
                ConsentButtonAction.from(button.action).map { (button: button, action: $0) }
            }
            .enumerated()
            .sorted { lhs, rhs in
                let rank: (String) -> Int = { id in
                    switch id {
                    case "accept_all": return 1
                    case "reject_all": return 2
                    default: return 0
                    }
                }
                let l = rank(lhs.element.button.id), r = rank(rhs.element.button.id)
                // Ties keep authored order: `sorted` is not guaranteed stable, so the original index
                // is the tiebreak rather than a hope.
                return l == r ? lhs.offset < rhs.offset : l < r
            }
            .map(\.element)
    }

    /// The ids that would render, in render order. Exposed for tests: the ordering and the
    /// drop-unknown-actions rule are behaviour worth asserting, and asserting them through a
    /// rendered SwiftUI hierarchy is not possible in this package.
    var renderableIdsForTesting: [String] { renderable.map(\.button.id) }

    var body: some View {
        VStack(spacing: 10) {
            ForEach(renderable, id: \.button.id) { entry in
                Button {
                    onAction(entry.action)
                } label: {
                    Text(entry.button.label)
                        .font(.subheadline.weight(.semibold))
                        // 48pt minimum: WCAG 2.2 AA touch target, and the same minimum Kotlin sets.
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(RoundedRectangle(cornerRadius: palette.cornerRadius))
                }
                .buttonStyle(.plain)
                .foregroundColor(
                    Self.primaryCtaIds.contains(entry.button.id) ? palette.secondary : palette.primary
                )
                .background(
                    RoundedRectangle(cornerRadius: palette.cornerRadius)
                        .fill(Self.primaryCtaIds.contains(entry.button.id) ? palette.primary : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: palette.cornerRadius)
                        .stroke(
                            Self.primaryCtaIds.contains(entry.button.id)
                                ? .clear
                                : palette.primary.opacity(0.5),
                            lineWidth: 1
                        )
                )
                // Matches the Android testTag, so UI tests can use the same selector on both
                // platforms.
                .accessibilityIdentifier("consent-button-\(entry.button.id)")
            }
        }
    }
}
