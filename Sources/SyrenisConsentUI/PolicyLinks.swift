import SwiftUI
import SyrenisConsentCore

/// The imprint and privacy-policy links, stacked and left-aligned. Rendered below the body copy on
/// the banner and below the categories in the preference centre, matching Kotlin's `PolicyLinks`.
///
/// A link renders only when its flag is set, its URL is non-nil, and that URL passes scheme
/// validation. The scheme check is the same `DisclosureUrlPolicy` the IAB vendor links use: these
/// URLs come from the tenant's own CDN config rather than a third party, so it is defence in depth
/// rather than a boundary, but a compromised config or admin account should not be able to hand the
/// system opener a `javascript:` or `file://` target.
///
/// **The SDK does not open the URL.** A tap notifies `ConsentEvents.addPolicyLinkListener` and the
/// host decides what to do with it - browser, in-app WebView, or a native screen. So a container
/// that authors links in an app with no listener registered renders them and does nothing on tap.
/// That is Android's behaviour too, not an oversight.
///
/// Labels are hardcoded, matching Kotlin. The contract carries no label field for either link and
/// the config response serves none, so there is nothing to resolve them from; the copy registry
/// has no key for them on either platform.
struct PolicyLinks: View {

    let showImprint: Bool
    let showPrivacyPolicy: Bool
    let imprintUrl: String?
    let privacyPolicyUrl: String?
    /// Link colour. The callers pass the primary token, as Kotlin's call sites do.
    let linkColor: Color

    /// Internal rather than private so the gating decision is unit-testable without rendering.
    var openableImprint: URL? {
        guard showImprint else { return nil }
        return DisclosureUrlPolicy.openableUrl(imprintUrl)
    }

    var openablePrivacyPolicy: URL? {
        guard showPrivacyPolicy else { return nil }
        return DisclosureUrlPolicy.openableUrl(privacyPolicyUrl)
    }

    /// Whether any link will render. Callers gate their own spacing on it, so a container with no
    /// links reserves no space for them.
    var hasLinks: Bool {
        openableImprint != nil || openablePrivacyPolicy != nil
    }

    var body: some View {
        // Nothing to show renders nothing at all, not an empty row that still takes vertical space.
        if hasLinks {
            VStack(alignment: .leading, spacing: 0) {
                if let imprint = openableImprint {
                    link(
                        "Imprint",
                        kind: .imprint,
                        url: imprint,
                        identifier: "consent-imprint-link"
                    )
                }
                if let privacy = openablePrivacyPolicy {
                    link(
                        "Your Privacy Choices",
                        kind: .privacyPolicy,
                        url: privacy,
                        identifier: "consent-privacy-policy-link"
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("consent-policy-links")
        }
    }

    /// A Button rather than a `Link`: the host owns the navigation, so the SDK must not hand the URL
    /// to the system opener itself.
    @ViewBuilder
    private func link(
        _ title: String,
        kind: PolicyLink,
        url: URL,
        identifier: String
    ) -> some View {
        Button {
            // The validated absoluteString, not the raw authored value, so a listener can never be
            // handed something the scheme check would have rejected.
            ConsentEvents.notifyPolicyLinkTapped(kind, url: url.absoluteString)
        } label: {
            Text(title)
                // The body copy's size at medium weight, matching Kotlin's bodyMedium + Medium.
                .font(.subheadline.weight(.medium))
                .underline()
                .foregroundColor(linkColor)
                // 24pt is the WCAG 2.2 AA target-size floor; the label alone is shorter than that.
                .frame(minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
