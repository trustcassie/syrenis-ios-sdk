import Foundation

/// SDK identity constants surfaced on audit receipts.
///
/// `sdkVersion`: the version of THIS build, reported on every consent receipt. It comes from
/// `Version.generated.swift`, which is written when the package is published, so every receipt
/// names the exact release that produced it.
///
/// A build from source rather than a published release reports `0.0.0-local`, which is deliberately not
/// release-shaped: a receipt makes it obvious the SDK was not a published artifact.
///
/// Do not write a version literal here or anywhere else.
///
/// `resolveAppVersion()`: reads the host app version from Bundle.main
/// (CFBundleShortVersionString). Falls back to "unknown" when the bundle does not carry the
/// key (CLI / test hosts). Capped at 64 chars: defensive against oddly long version strings
/// from misconfigured apps. Used by ConsentClient.
public enum SdkInfo {
    public static let sdkVersion = GeneratedVersion.value

    /// Reads the host app version from Bundle.main (CFBundleShortVersionString).
    /// Falls back to "unknown" when the bundle does not carry the key (CLI / test hosts).
    /// Capped at 64 chars: defensive against oddly long version strings from misconfigured apps.
    public static func resolveAppVersion() -> String {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        return String(raw.prefix(64))
    }
}
