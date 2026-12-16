import Foundation
import os

/// The SDK's logging seam.
///
/// Deliberately minimal: one subsystem, one category per concern, and no host-facing
/// configuration. `os.Logger` is the platform analog of the Kotlin SDK's `android.util.Log`, and
/// is used here for the same reason - a permanently-rejected consent receipt is discarded rather
/// than retried, and a discard that left no trace anywhere would be an audit record vanishing
/// silently. `os_log` output is visible in Console.app and captured in a sysdiagnose, which a
/// bare `print` is not in a release build.
///
/// Privacy: never log receipt bodies, device ids, licence keys or decision maps. Status codes,
/// URLs already present in config, and counts only. `os.Logger` string interpolation defaults to
/// redacting non-static values in release builds, but do not rely on that - keep the payload out.
///
/// `package`, not `public`: the only cross-module consumer is SyrenisConsentUI, which lives in
/// this same package. `package` grants exactly that without letting a host app import the SDK
/// and forge entries in its log channel under `SdkLog`'s name.
package enum SdkLog {

    private static let subsystem = "com.syrenis.consent"

    /// Consent-receipt and audit-receipt submission outcomes, including permanent rejections.
    package static let submission = Logger(subsystem: subsystem, category: "submission")

    /// Signal fan-out: a sink that threw, and the reason a sink declined to emit. A sink failure is
    /// swallowed by design, so without this the failure would be entirely invisible.
    ///
    /// Also used by SyrenisConsentUI, which has no logging seam of its own: the config errors and web-view warnings raised there are signal-adjacent
    /// in the same sense - something the SDK swallows by design that must still leave a trace.
    package static let signal = Logger(subsystem: subsystem, category: "signal")
}
