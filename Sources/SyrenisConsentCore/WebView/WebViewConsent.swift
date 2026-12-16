import Foundation
#if canImport(WebKit)
import WebKit
import ObjectiveC
#endif

/// WKWebView consent passthrough: exposes the persisted native IAB consent signals
/// to an embedded web CMP so it can skip its own prompt.
///
/// Two channels carry the same data (TCF, GPP, and legacy US Privacy strings):
///  - **localStorage**: `IABTCF_TCString`, `IABGPP_HDR_GppString`, `IABGPP_GppSID` and
///    `IABUSPrivacy_String` are written for web CMPs that read storage keys.
///  - **Bridge object**: `window.SyrenisNativeConsent` carries the same values plus `hasConsent`,
///    mirroring the Android global. WKWebView has no synchronous native bridge, so this is a
///    point-in-time snapshot per navigation rather than a live call-time read.
///
/// **Origin trust.** Injection is gated natively, per navigation, by
/// `OriginInjectionPolicy`: only `https` pages on trusted hosts are injected into. Pass the hosts
/// you trust in `allowedOrigins` (bare host or scheme+host); pass none and the first `https` origin
/// loaded becomes the sole trusted one, so a single-origin embed works without configuration.
/// Every write also names the host the policy trusted, and the injected script checks the document
/// it runs in against that host before writing, so a navigation between the trust decision and the
/// write delivers nothing.
///
/// The trust decision is held in the app rather than in the page because first-origin trust needs
/// state that outlives a navigation to another origin, and page storage such as `sessionStorage`
/// is per-origin. See `OriginInjectionPolicy` for the detail.
///
/// **Timing.** Consent is written when a navigation finishes, matching Android. A web CMP that
/// reads `localStorage` before then will not see it on that first load. This is the cost of gating
/// natively: the app cannot know a page's origin until it is loading.
public enum WebViewConsent {

    #if canImport(WebKit)
    /// Installs the consent passthrough on `webView`. Call on the main thread before loading a
    /// page (WKWebView is not thread-safe).
    ///
    /// Sets `webView.navigationDelegate` to an SDK-owned delegate that gates each finished
    /// navigation through `OriginInjectionPolicy` and injects when the origin is trusted. The
    /// delegate's lifetime is tied to the web view via an associated object, because
    /// `navigationDelegate` is a weak reference.
    ///
    /// - Parameter allowedOrigins: Trusted hosts (bare host or scheme+host). Empty (the default)
    ///   selects first-origin-only trust.
    ///
    /// **Hosts that need their own navigation delegate:** WKWebView has exactly one, so setting
    /// yours after this call removes the passthrough. Call
    /// `injectConsent(into:trustedHost:defaults:completion:)` from your own `webView(_:didFinish:)`
    /// to keep it, with the host `OriginInjectionPolicy.trustedHost(for:)` returns. Android has the
    /// identical constraint with `WebViewClient`.
    ///
    /// The same collision runs the other way too: calling `attachConsent` AFTER the host has
    /// already set its own delegate silently replaces it, and the host's callbacks stop firing
    /// from that point on. There is no way to chain two delegates on one web view, so this
    /// ordering logs a warning rather than failing silently - call `attachConsent` before
    /// assigning your own delegate, or fold `injectConsent(into:trustedHost:defaults:completion:)`
    /// into the delegate you already own instead.
    @MainActor
    public static func attachConsent(
        to webView: WKWebView,
        defaults: UserDefaults = .standard,
        allowedOrigins: Set<String> = []
    ) {
        if webView.navigationDelegate != nil {
            let message = "SyrenisConsent.attachConsent is replacing an existing navigationDelegate; "
                + "the previous delegate will no longer receive WKNavigationDelegate callbacks."
            SdkLog.signal.warning("\(message, privacy: .public)")
            navigationDelegateReplacementWarningForTesting?(message)
            // DEBUG-only: surface the collision as a development-time failure rather than letting
            // it ride silently into a release build discovering it the hard way. Release behaviour
            // is unchanged - warn and proceed regardless.
            #if DEBUG
            if assertionsEnabledForTesting {
                assertionFailure(message)
            }
            #endif
        }
        let delegate = ConsentNavigationDelegate(
            policy: OriginInjectionPolicy(allowedOrigins: allowedOrigins),
            defaults: defaults
        )
        // navigationDelegate is weak, so retain the delegate for as long as the web view lives.
        objc_setAssociatedObject(webView, &delegateKey, delegate, .OBJC_ASSOCIATION_RETAIN)
        webView.navigationDelegate = delegate
    }

    /// Test-only seam: sees the exact message the warning above would log, since `os.Logger`
    /// output cannot be asserted from a test. nil (the default) in production.
    nonisolated(unsafe) static var navigationDelegateReplacementWarningForTesting: ((String) -> Void)?

    /// Test-only seam: false suppresses the DEBUG `assertionFailure` above, so a test that
    /// deliberately exercises the delegate-replacement path does not abort the test process (an
    /// XCTest run builds DEBUG, where `assertionFailure` traps). True (the default) is what makes
    /// the assertion meaningful in every other DEBUG context, including the sample app.
    nonisolated(unsafe) static var assertionsEnabledForTesting = true

    /// Injects the persisted consent signals into `webView`'s current page, but only if that page
    /// is `https` on `trustedHost`. Nothing persisted means nothing is written, so pre-existing
    /// page state is never overwritten with empties.
    ///
    /// Obtain `trustedHost` from `OriginInjectionPolicy.trustedHost(for:)` for the page's url; when
    /// it returns nil, do not call this. The host check runs inside the page, in the same script as
    /// the write, so if the web view has navigated elsewhere by the time the script runs, that page
    /// gets nothing. Matching ignores the port and letter case, as the policy does.
    ///
    /// - Parameters:
    ///   - trustedHost: Bare host the page must be on, for example `example.com`: no scheme, no
    ///     port. A blank value writes nothing.
    ///   - completion: Called on the main thread with true when the page wrote the values, and
    ///     false when it refused (wrong host or not `https`), `trustedHost` is blank, nothing is
    ///     persisted, or the evaluation failed.
    @MainActor
    public static func injectConsent(
        into webView: WKWebView,
        trustedHost: String,
        defaults: UserDefaults = .standard,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) {
        guard let source = consentInjectionScript(
            snapshot: IabConsentReader(defaults: defaults).snapshot(),
            trustedHost: trustedHost
        ) else {
            completion?(false)
            return
        }
        guard let completion else {
            webView.evaluateJavaScript(source, completionHandler: nil)
            return
        }
        webView.evaluateJavaScript(source) { result, _ in
            MainActor.assumeIsolated { completion((result as? Bool) == true) }
        }
    }

    /// SDK-owned navigation delegate: gates each finished navigation, then injects.
    private final class ConsentNavigationDelegate: NSObject, WKNavigationDelegate {
        private let policy: OriginInjectionPolicy
        private let defaults: UserDefaults

        init(policy: OriginInjectionPolicy, defaults: UserDefaults) {
            self.policy = policy
            self.defaults = defaults
        }

        // Explicitly @MainActor, and it must stay that way. Recent Apple SDKs annotate
        // WKNavigationDelegate itself, so this method inherits main-actor isolation and the call
        // below is same-actor. Older Apple SDKs do not, which would leave a nonisolated method
        // calling @MainActor `injectConsent`, a hard error. WebKit always calls this on the main
        // thread, so the annotation states what is already true.
        @MainActor
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let trustedHost = policy.trustedHost(for: webView.url) else { return }
            WebViewConsent.injectConsent(into: webView, trustedHost: trustedHost, defaults: defaults)
        }
    }
    #endif

    /// Builds the injection JS for a snapshot, or nil when no signals are present or `trustedHost`
    /// is blank. Pure function, so the payload and its escaping are unit-testable without WebKit.
    ///
    /// The script first checks that the document it runs in is `https` and that its hostname
    /// equals `trustedHost` (case-insensitive, port ignored). If not, it writes nothing and
    /// evaluates to `false`; otherwise it writes and evaluates to `true`. Choosing `trustedHost` is
    /// `OriginInjectionPolicy`'s job; this check only stops the write landing on a different page.
    public static func consentInjectionScript(snapshot: IabConsentSnapshot, trustedHost: String) -> String? {
        var entries: [(String, String)] = []
        if let tc = nonBlank(snapshot.tcString) { entries.append((TcfKeys.tcString, tc)) }
        if let gpp = nonBlank(snapshot.gppString) { entries.append((TcfKeys.gppString, gpp)) }
        if let sid = nonBlank(snapshot.gppSid) { entries.append((TcfKeys.gppSid, sid)) }
        if let usp = nonBlank(snapshot.usPrivacyString) { entries.append((TcfKeys.usPrivacy, usp)) }
        guard !entries.isEmpty, let guardSource = originGuard(trustedHost) else { return nil }

        var js = "(function(){"
        js += guardSource
        for (key, value) in entries {
            js += "localStorage.setItem(\(jsonQuote(key)),\(jsonQuote(value)));"
        }
        // The bridge object: same names as the Android SyrenisNativeConsent global, as value
        // properties (WKWebView has no synchronous native bridge).
        js += "window.SyrenisNativeConsent={"
        js += "\"tcString\":\(jsonQuote(snapshot.tcString ?? "")),"
        js += "\"gppString\":\(jsonQuote(snapshot.gppString ?? "")),"
        js += "\"gppSid\":\(jsonQuote(snapshot.gppSid ?? "")),"
        js += "\"usPrivacyString\":\(jsonQuote(snapshot.usPrivacyString ?? "")),"
        // A section id alone records no decision, so only a consent string makes this true; a
        // web CMP that trusts it would otherwise skip its own prompt.
        let hasConsent = nonBlank(snapshot.tcString) != nil
            || nonBlank(snapshot.gppString) != nil
            || nonBlank(snapshot.usPrivacyString) != nil
        js += "\"hasConsent\":\(hasConsent)"
        js += "};return true;})()"
        return js
    }

    /// The trust decision is made natively on a URL, but the write lands on whatever document is
    /// current when the script runs, so the script rechecks the document it is actually in.
    /// The page can replace `String`, `toLowerCase` and the like, so the guard calls nothing: it
    /// only compares `location`'s own properties, which the page cannot redefine, against literals.
    /// `location.hostname` is already lower case, carries no port (`OriginInjectionPolicy` ignores
    /// ports too) and keeps the brackets of an IPv6 literal, so an IPv6 host is matched in both forms.
    private static func originGuard(_ trustedHost: String) -> String? {
        var host = trustedHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty else { return nil }
        var hostMismatch = "h!==\(jsonQuote(host))"
        if host.contains(":") { hostMismatch += "&&h!==\(jsonQuote("[\(host)]"))" }
        return "var h=location.hostname;if(location.protocol!=='https:'||\(hostMismatch))return false;"
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return value
    }

    /// JSON string-literal quoting: full escape coverage for quotes, backslashes and control
    /// characters, plus U+2028/U+2029.
    ///
    /// The line/paragraph separators are escaped by hand because `JSONSerialization` does NOT
    /// escape them, it emits them raw. They are legal in JSON strings and, since ES2019, legal in
    /// JS string literals too, so this is belt-and-braces: it keeps the stated guarantee true
    /// regardless of the engine evaluating the script.
    private static func jsonQuote(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
              let quoted = String(data: data, encoding: .utf8) else {
            // Unreachable for any String, but never emit an unescaped value.
            return "\"\""
        }
        return quoted
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}

#if canImport(WebKit)
/// Associated-object key retaining the SDK's navigation delegate for the web view's lifetime.
private nonisolated(unsafe) var delegateKey: UInt8 = 0
#endif
