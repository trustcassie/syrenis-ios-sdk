import Foundation

/// Outcome of one `SubmissionHandler.submit` attempt.
///
/// Deliberately the same three-way shape as
/// `ReceiptSubmitOutcome`, for the same reason: "could not send now" and "will never be accepted"
/// must be distinguishable, or a permanently-rejected submission is retried forever and blocks
/// everything behind it.
public enum SubmitResult: Sendable, Equatable {
    /// Sent and accepted; any keys the handler owns have been written.
    case success
    /// Transient (no network, or a 5xx). Leave it queued.
    case retry
    /// Permanent (a 4xx, or malformed data). Discard it. `reason` is short and non-sensitive.
    case permanentFailure(reason: String)
}

/// Outcome of one `SubmissionQueue.drainOne` call.
public enum DrainResult: Sendable, Equatable {
    /// Submitted and removed.
    case success
    /// Transient failure. The submission is back in the queue, at the front.
    case retry
    /// Permanently rejected, or invalidated by a `clear()` mid-flight. Removed and not retried.
    case discarded(reason: String)
    /// Nothing to drain.
    case queueEmpty
}

/// Sends one kind of `PendingSubmission`. Implementations own the kind-specific work: a category
/// receipt POSTs to its submit URL; an encode request POSTs and then writes its keys.
public protocol SubmissionHandler: Sendable {
    /// - Parameter epoch: the clear epoch captured when this submission was removed from the queue.
    ///   A handler that enqueues a derivative submission must pass it to
    ///   `enqueueIfEpochMatches` so a `clear()` during submission discards the derivative rather
    ///   than resurrecting consent the user has withdrawn.
    func submit(_ submission: PendingSubmission, epoch: Int) async -> SubmitResult
}

/// Unified offline-retry queue for every submission kind. One queue for all kinds, so FIFO
/// ordering holds across them and one `clear()` drops every pending submission.
///
/// Implementations must provide FIFO ordering and an **atomic** peek-submit-remove, so a
/// concurrent enqueue (from the app) and drain (from a background task) cannot lose or duplicate a
/// submission.
public protocol SubmissionQueue: Sendable {

    /// Persist a submission for later retry.
    func enqueue(_ submission: PendingSubmission)

    /// Persist a submission only if the clear epoch still matches `expectedEpoch`.
    ///
    /// For handlers that produce a derivative submission (an encode that yields a receipt): if the
    /// queue was cleared after the parent was removed but before the handler finished, the
    /// derivative must be dropped, not enqueued. Returns false when the epoch has moved.
    @discardableResult
    func enqueueIfEpochMatches(_ submission: PendingSubmission, expectedEpoch: Int) -> Bool

    /// Attempt the head via `handler`.
    ///
    /// Atomic: the head is removed under the lock BEFORE `handler.submit` runs, and the outcome is
    /// committed under the lock afterwards. Removing first is not an optimisation, it is required:
    /// if a handler enqueues a derivative while the queue is at capacity, cap enforcement drops the
    /// oldest entry, which would otherwise be the very head being drained.
    ///
    /// Removing first also settles what a process kill during the `await` does: that entry is not
    /// re-sent. Removing on completion instead would re-send a receipt the server may already have
    /// accepted, recording the same decision twice.
    ///
    /// On `.retry` the submission is re-inserted at the front, unless the epoch moved (a `clear()`
    /// landed mid-flight), in which case it is discarded.
    func drainOne(handler: SubmissionHandler) async -> DrainResult

    /// The head without removing it, so a caller can pick the right handler for its kind.
    func peek() -> PendingSubmission?

    /// Everything queued, oldest first. For assertions and diagnostics.
    func snapshot() -> [PendingSubmission]

    /// Drop everything. Called when consent is withdrawn: queued submissions belong to a decision
    /// that no longer stands. Bumps the clear epoch so in-flight submissions are invalidated.
    func clear()

    /// Current clear-epoch value, captured by handlers before enqueuing a derivative.
    func currentEpoch() -> Int
}

/// Maximum queued submissions. On overflow the OLDEST is dropped, so the host cannot accumulate
/// unbounded state.
///
/// 50, matching the Kotlin `PENDING_QUEUE_CAP`. The cap is a backstop
/// rather than a safety mechanism: reaching it needs 50-plus submissions with no successful send,
/// and the failure that actually strands a queue is a permanently-rejected head, which
/// `ReceiptSubmitOutcome` and `DrainResult` handle by discarding rather than retrying.
public let submissionQueueCapacity = 50
