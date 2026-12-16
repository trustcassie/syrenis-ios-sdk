import Foundation

/// Decides whether the native consent signals may be injected into a loaded web-view page.
///
/// A web view can end up on a page the host never intended: a redirect, a tapped link, or a
/// third-party iframe. Handing it the user's consent would leak an audit-bearing signal to an
/// origin the host does not control, so injection is gated on origin trust:
///
/// - Injection is allowed only when the page URL is `https` AND its host is trusted.
/// - When the host configures an explicit allowlist, those hosts are the trusted set.
/// - When the host configures none, the policy is "first-origin only": the host of the FIRST
///   `https` page loaded is captured and becomes the sole trusted origin. Later navigations to
///   other hosts are never trusted.
///
/// Each allowlist entry may be a bare host (`example.com`) or a scheme+host
/// (`https://example.com`); both match an `https` page on that host. Non-https pages are never
/// trusted, even on a matching host.
///
/// **Why this lives in Swift rather than in the injected JavaScript.** First-origin trust needs
/// memory that survives a navigation to another origin. A check inside the page would have to keep
/// it in page storage such as `sessionStorage`, which is per-origin, so every new origin would find
/// it empty, conclude it was the first, and trust itself. Holding the state here, in the app,
/// avoids that, as Android does. It also makes the rule unit-testable, which a JavaScript string
/// is not.
///
/// Not thread-safe: callers create one instance per web view and touch it only on the main thread
/// from the navigation delegate, matching the WebKit threading contract.
public final class OriginInjectionPolicy {

    /// Configured trusted hosts (lower-cased, scheme stripped). Empty selects first-origin mode.
    private let configuredHosts: Set<String>

    /// In first-origin mode, the host captured from the first `https` load; nil until captured.
    private var firstOriginHost: String?

    public init(allowedOrigins: Set<String>) {
        self.configuredHosts = Set(allowedOrigins.compactMap(Self.hostOf))
    }

    /// True when consent may be injected into `url`: it must be `https` and its host must be
    /// trusted. In first-origin mode the first `https` page seen captures the trusted host.
    public func shouldInject(url: URL?) -> Bool {
        trustedHost(for: url) != nil
    }

    /// The lower-cased host of `url` when consent may be injected into it, or nil when it may not.
    /// Same rule and first-origin capture as `shouldInject(url:)`. Pass the result to
    /// `WebViewConsent.injectConsent(into:trustedHost:defaults:completion:)`, which writes only if
    /// the page is still on this host.
    public func trustedHost(for url: URL?) -> String? {
        guard let url else { return nil }
        guard url.scheme?.lowercased() == "https" else { return nil }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }

        if !configuredHosts.isEmpty {
            return configuredHosts.contains(host) ? host : nil
        }

        // First-origin fallback: capture the first https host seen, then trust only that host.
        guard let captured = firstOriginHost else {
            firstOriginHost = host
            return host
        }
        return host == captured ? host : nil
    }

    /// Normalise an allowlist entry to a bare lower-cased host, accepting a bare host or a
    /// scheme+host.
    private static func hostOf(_ entry: String) -> String? {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // A scheme+host entry parses with a host; a bare host does not (no scheme), so fall back
        // to the trimmed value in that case.
        if let host = URL(string: trimmed)?.host, !host.isEmpty { return host.lowercased() }
        return trimmed.lowercased()
    }
}
