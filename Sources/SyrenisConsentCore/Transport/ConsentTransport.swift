import Foundation

/// Errors raised while fetching or decoding the consent configuration.
public enum ConsentConfigError: Error, Sendable {
    /// The supplied containerId is empty or would alter the request path structure.
    case invalidContainerId(String)
    /// tenantId was nil or blank at fetchConfig time. The CDN has no tenantless config route;
    /// this transport was constructed for receipt submission only.
    case missingTenantId
    /// configBaseUrl was nil or blank at fetchConfig time. There is no default host; a transport
    /// that fetches config must be given one.
    case missingConfigBaseUrl
    /// The server replied with a non-2xx status (e.g. 404 unknown container, 502 store failure).
    /// Distinct from URLError (no network), matching the Kotlin ConsentConfigException.
    case httpStatus(Int)
    /// The transport returned something other than an HTTP response.
    case invalidResponse
    /// The 2xx body could not be decoded as MobileConfigResponseV1.
    case decoding(String)
}

/// Network seam for the consent client: fetch config, submit a receipt. Deliberately thin; no
/// retry/backoff here - that policy belongs to the client (and the background-drain job).
public protocol ConsentTransport: Sendable {
    /// Fetch and parse the container config. `region` is an optional geo override: in production
    /// the region resolves at the edge, and this request never carries the device's location.
    /// - Throws: URLError when the request could not be completed (no network);
    ///   ConsentConfigError.httpStatus for a non-2xx response.
    func fetchConfig(containerId: String, region: String?) async throws -> MobileConfigResponseV1

    /// Submit a receipt to the given URL.
    ///
    /// - Returns: the HTTP status code. Callers classify it via
    ///   `ReceiptSubmitOutcome.classify(status:)` - a 2xx is accepted, a 5xx is retryable, and a
    ///   4xx (or any other non-2xx) is a permanent rejection that must be DISCARDED rather than
    ///   requeued. Returning the status rather than a Bool is what makes that distinction
    ///   possible: requeuing a permanent rejection would retry it forever and hold up every
    ///   receipt behind it.
    /// - Throws: URLError when the request could not be completed, so the client can treat it as
    ///   a retryable failure and enqueue the receipt.
    func submitReceipt(submitUrl: String, receiptJson: String) async throws -> Int
}

/// Production ConsentTransport over URLSession.
public struct HttpConsentTransport: ConsentTransport, Sendable {

    /// Normalised base URL, all trailing slashes removed. Nil when this transport was
    /// constructed for receipt submission only.
    let resolvedBaseUrl: String?
    private let session: URLSession
    /// Tenant scope for config fetches, mirroring the web /banners/v2/{tenantId}/{containerId}
    /// route. Nil when this transport is constructed for receipt submission only (offline drain,
    /// IAB/GPP emitters); fetchConfig fails fast if absent.
    private let tenantId: String?

    /// `configBaseUrl` is the host for the config GET only (regional host model: the
    /// write-path endpoints are absolute URLs carried on the config response and are NOT derived
    /// from this base).
    public init(
        configBaseUrl: String? = nil,
        session: URLSession = .shared,
        tenantId: String? = nil
    ) {
        if var trimmed = configBaseUrl {
            while trimmed.hasSuffix("/") { trimmed = String(trimmed.dropLast()) }
            self.resolvedBaseUrl = trimmed
        } else {
            self.resolvedBaseUrl = nil
        }
        self.session = session
        self.tenantId = tenantId
    }

    public func fetchConfig(containerId: String, region: String?) async throws -> MobileConfigResponseV1 {
        // Fail fast on ids that are empty or would change the path structure. URLComponents
        // percent-encodes everything else, so no input can produce a malformed URL.
        guard !containerId.isEmpty, !containerId.contains("/") else {
            throw ConsentConfigError.invalidContainerId(containerId)
        }
        guard let resolvedBaseUrl, !resolvedBaseUrl.isEmpty else {
            throw ConsentConfigError.missingConfigBaseUrl
        }
        guard var components = URLComponents(string: resolvedBaseUrl) else {
            throw ConsentConfigError.invalidContainerId(containerId)
        }
        guard let tenantId, !tenantId.isEmpty else {
            throw ConsentConfigError.missingTenantId
        }
        components.path += "/mobile/v1/\(tenantId)/\(containerId)/config"
        if let region, !region.isEmpty {
            components.queryItems = [URLQueryItem(name: "region", value: region)]
        }
        guard let url = components.url else {
            throw ConsentConfigError.invalidContainerId(containerId)
        }

        // Accept-Language mirrors the web CDN contract (language resolution is server-side);
        // the production endpoint resolves text sets from it.
        var request = URLRequest(url: url)
        request.setValue(Locale.preferredLanguages.first ?? "en", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ConsentConfigError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw ConsentConfigError.httpStatus(http.statusCode)
        }
        do {
            var config = try MobileContractsJson.parseConfigResponse(data)
            config.cdnConfigHost = URLComponents(string: resolvedBaseUrl)?.host ?? ""
            return config
        } catch {
            throw ConsentConfigError.decoding(String(describing: error))
        }
    }

    public func submitReceipt(submitUrl: String, receiptJson: String) async throws -> Int {
        guard let url = URL(string: submitUrl) else { throw ConsentConfigError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(receiptJson.utf8)
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ConsentConfigError.invalidResponse
        }
        return http.statusCode
    }
}
