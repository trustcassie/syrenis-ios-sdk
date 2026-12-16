import Foundation

/// Scheme allowlist for vendor-supplied disclosure URLs (privacy policy, legitimate-interest claim,
/// device-storage disclosure) carried in the GVL.
///
/// Security:
/// these URLs originate from the IAB Global Vendor List served by the encoder, not from first-party
/// code. We only ever open ordinary web links, so the rule is one place: a disclosure URL is
/// openable only when its scheme is `https` or `http`. Anything else (a custom-scheme deep link, a
/// `file://` URL, and so on) is rendered inert - the link is dropped, not opened.
enum DisclosureUrlPolicy {

    private static let allowedSchemes: Set<String> = ["https", "http"]

    /// Returns the parsed `URL` when `raw` is a web link safe to hand to the system opener (scheme,
    /// case-insensitively, `http` or `https`); `nil` for blank, unparseable, or non-web URLs so the
    /// caller can drop the link.
    static func openableUrl(_ raw: String?) -> URL? {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              allowedSchemes.contains(scheme) else { return nil }
        return url
    }
}
