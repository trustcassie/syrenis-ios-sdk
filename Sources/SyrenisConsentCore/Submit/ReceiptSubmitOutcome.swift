import Foundation

/// The outcome of one receipt submission attempt.
///
/// Three outcomes (accepted / retryable / rejected), the same shape the Android SDK uses against
/// the same endpoint. The three cases exist because the two failure modes must be treated
/// differently:
///
///  - [retry]: the attempt could not be completed or the server may succeed later (no network, or
///    a 5xx). The receipt stays queued.
///  - [rejected]: the server will never accept this receipt (a 4xx, or any other non-2xx). The
///    receipt is DISCARDED rather than retried, because re-sending it forever both never succeeds
///    and blocks every receipt behind it in a FIFO queue.
///
/// Every discard is logged via `SdkLog.submission`, matching Android.
public enum ReceiptSubmitOutcome: Sendable, Equatable {

    /// The server accepted the receipt (HTTP 2xx).
    case accepted

    /// Transient: leave the receipt queued and try again later. Carries the HTTP status when there
    /// was one (a 5xx), or nil when the request could not be completed at all (a `URLError`).
    case retry(status: Int?)

    /// Permanent: discard the receipt. `reason` is a short, non-sensitive description for the log
    /// line - never a receipt body.
    case rejected(reason: String)

    /// Classify an HTTP status into an outcome:
    ///   - 200-299 -> [accepted]
    ///   - 500-599 -> [retry]
    ///   - 400-499 -> [rejected] ("client error, won't succeed on retry")
    ///   - anything else (1xx, 3xx, or a nonsense status) -> [rejected]
    ///
    /// The final arm is deliberate rather than defensive: Kotlin's `else` branch treats an
    /// unexpected status as permanent for the same reason a 4xx is permanent - an unrecognised
    /// response is not evidence that retrying will help, and leaving it queued blocks the drain.
    public static func classify(status: Int) -> ReceiptSubmitOutcome {
        switch status {
        case 200...299:
            return .accepted
        case 500...599:
            return .retry(status: status)
        case 400...499:
            return .rejected(reason: "server rejected the receipt (HTTP \(status))")
        default:
            return .rejected(reason: "unexpected HTTP status \(status)")
        }
    }

    /// True when the receipt should be removed from the queue, whether it succeeded or was
    /// permanently rejected. Mirrors Android, where `DrainResult.Success` and
    /// `DrainResult.Discarded` both advance the drain counter.
    public var leavesQueue: Bool {
        switch self {
        case .accepted, .rejected:
            return true
        case .retry:
            return false
        }
    }
}
