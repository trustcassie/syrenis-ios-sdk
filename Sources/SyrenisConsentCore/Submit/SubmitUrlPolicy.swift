import Foundation

/// Decides whether a CDN-supplied submit URL may receive a consent receipt. The config host is the
/// one the SDK already trusts, so the submit host must sit on the same domain and look like a
/// consent-script host.
enum SubmitUrlPolicy {
    static let submitPath = "/cookiesapi/submit/banner"

    private static let scriptLabelPrefix = "cscript-"
    private static let cdnLabelPrefix = "cdn-"
    private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "10.0.2.2"]

    /// Loopback submit hosts are a development convenience and must never be honored in release builds.
    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// The loopback exception exists for local development only, so it is off unless a caller asks
    /// for it, and even then never in a release build.
    static func resolveAllowLoopback(requested: Bool?, isDebugBuild: Bool) -> Bool {
        (requested ?? false) && isDebugBuild
    }

    /// Returns nil when the URL is allowed, otherwise a short reason that never includes the URL.
    static func rejectionReason(submitUrl: String, configHost: String, allowLoopback: Bool) -> String? {
        guard let components = URLComponents(string: submitUrl) else { return "not a valid URL" }
        // URLComponents decodes an escaped host, which could carry an encoded dot or label past the host checks below.
        if components.percentEncodedHost?.contains("%") == true { return "no host" }
        guard let host = normalizeHost(components.host) else { return "no host" }

        if components.percentEncodedUser != nil || components.percentEncodedPassword != nil { return "contains user info" }
        if components.percentEncodedPath != submitPath { return "unexpected path" }
        if components.percentEncodedQuery != nil { return "contains a query" }
        if components.percentEncodedFragment != nil { return "contains a fragment" }

        // Local development servers run over plain HTTP on arbitrary ports, so a loopback host
        // stands in only for the scheme, port and host checks below.
        if allowLoopback && loopbackHosts.contains(host) { return nil }

        if components.scheme?.lowercased() != "https" { return "scheme is not https" }
        if let port = components.port, port != 443 { return "unexpected port" }

        let firstLabel = host.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? host
        if !firstLabel.hasPrefix(scriptLabelPrefix) || firstLabel.count == scriptLabelPrefix.count {
            return "host is not a consent script host"
        }

        guard let submitDomain = domainOf(host) else { return "host has no domain" }
        let normalizedConfigHost = normalizeHost(configHost) ?? ""
        // The server only builds a submit URL for a cdn- host, so anything else is not a real CDN host,
        // and its remaining domain could be a bare public suffix that anyone can register under.
        let configFirstLabel = normalizedConfigHost.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if !configFirstLabel.hasPrefix(cdnLabelPrefix) { return "config host is not a CDN host" }
        guard let configDomain = domainOf(normalizedConfigHost) else { return "config host has no domain" }
        if !configDomain.contains(".") { return "config host has no domain" }
        if submitDomain != configDomain { return "host is outside the configured domain" }
        return nil
    }

    private static func normalizeHost(_ raw: String?) -> String? {
        guard var host = raw?.lowercased() else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("[") { host.removeFirst() }
        if host.hasSuffix("]") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    private static func domainOf(_ host: String) -> String? {
        guard let dot = host.firstIndex(of: ".") else { return nil }
        let rest = host[host.index(after: dot)...]
        return rest.isEmpty ? nil : String(rest)
    }
}
