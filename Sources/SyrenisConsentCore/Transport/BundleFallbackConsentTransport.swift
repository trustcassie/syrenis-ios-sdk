import Foundation

/// A ConsentTransport decorator that falls back to an app-bundled config when the delegate's
/// fetchConfig throws URLError (no network), enabling consent surfaces to render from a shipped
/// bundle on first launch offline.
///
/// Fallback semantics:
///  - URLError: no network. If `bundled()` returns a config, return it; if nil (no bundle
///    registered), rethrow unchanged so callers can handle "truly offline, no bundle".
///  - ConsentConfigError: the server answered with a non-2xx status (unknown container, gateway
///    failure). A SERVER error, not an offline condition - it propagates unchanged; the bundle
///    must never mask a misconfigured containerId or a real API error.
///
/// submitReceipt always delegates straight through: ConsentClient already queues receipts on
/// URLError via its own catch path, and the queue drains via flushPending on reconnect.
public struct BundleFallbackConsentTransport: ConsentTransport {

    private let delegate: ConsentTransport
    private let bundled: @Sendable () -> MobileConfigResponseV1?

    /// - Parameters:
    ///   - delegate: the real transport (HttpConsentTransport) used when online.
    ///   - bundled: factory returning the bundled config, or nil when no bundle is registered.
    ///     Called at most once per offline fetch; cache the parsed config yourself if re-parse
    ///     cost matters.
    public init(delegate: ConsentTransport, bundled: @escaping @Sendable () -> MobileConfigResponseV1?) {
        self.delegate = delegate
        self.bundled = bundled
    }

    public func fetchConfig(containerId: String, region: String?) async throws -> MobileConfigResponseV1 {
        do {
            return try await delegate.fetchConfig(containerId: containerId, region: region)
        } catch let error as URLError {
            guard let bundle = bundled() else { throw error }
            return bundle
        }
        // ConsentConfigError falls outside the URLError catch and propagates unchanged.
    }

    public func submitReceipt(submitUrl: String, receiptJson: String) async throws -> Int {
        try await delegate.submitReceipt(submitUrl: submitUrl, receiptJson: receiptJson)
    }
}

/// Loads an app-bundled MobileConfigResponseV1: ship the JSON your container serves as a
/// bundle resource and parse it once at startup. The parse uses the same shared decoder as the
/// live transport, so a bundle and a live response are interchangeable.
public enum BundledConfig {

    public static func load(from data: Data) throws -> MobileConfigResponseV1 {
        try MobileContractsJson.parseConfigResponse(data)
    }

    public static func load(from url: URL) throws -> MobileConfigResponseV1 {
        try load(from: Data(contentsOf: url))
    }
}
