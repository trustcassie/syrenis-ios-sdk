import Foundation

/// Handlers for the three `PendingSubmission` kinds.
///
/// The encode handlers are the emitters themselves rather than separate types. Both emitters own
/// the response parsing AND the key allowlist, and a handler that re-implemented either would be
/// free to drift from it. Conforming the emitter is cheaper than exposing that logic just to wrap
/// it.
///
/// Every handler classifies the same way, matching the Kotlin handlers and
/// `ReceiptSubmitOutcome`: 2xx success, 5xx retry, 4xx or anything else permanent.

/// Posts a built `BannerSubmission` to its submit URL.
public struct CategoryReceiptHandler: SubmissionHandler {

    private let transport: ConsentTransport

    public init(transport: ConsentTransport) {
        self.transport = transport
    }

    public func submit(_ submission: PendingSubmission, epoch: Int) async -> SubmitResult {
        guard case .categoryReceipt(let submitUrl, let receiptJson) = submission else {
            return .permanentFailure(reason: "CategoryReceiptHandler got \(submission.kindLabel)")
        }
        guard !submitUrl.isEmpty else { return .permanentFailure(reason: "submitUrl is blank") }
        guard !receiptJson.isEmpty else { return .permanentFailure(reason: "receiptJson is blank") }

        do {
            let status = try await transport.submitReceipt(submitUrl: submitUrl, receiptJson: receiptJson)
            switch ReceiptSubmitOutcome.classify(status: status) {
            case .accepted: return .success
            case .retry: return .retry
            case .rejected(let reason): return .permanentFailure(reason: reason)
            }
        } catch is URLError {
            return .retry
        } catch {
            // Not evidence a retry would help, and it must not stall the queue.
            return .permanentFailure(reason: "transport error that is not a URLError")
        }
    }
}

/// Picks the handler for whatever the queue actually hands over, rather than for whatever was at
/// the head a moment earlier.
///
/// Choosing a handler from `peek()` and then calling `drainOne(handler:)` is not safe:
/// `drainOne` re-acquires the lock and takes whatever the head is *now*. Two things can change it
/// in that window:
///
///  - A concurrent drain. `BackgroundDrain.handle` builds its own `ConsentClient` over the same
///    `UserDefaultsSubmissionQueue`, and actor isolation does not serialise two different actor
///    instances, so a background drain and a foreground flush can interleave here.
///  - A concurrent `enqueue` at `submissionQueueCapacity`, because `enqueueLocked` evicts the
///    OLDEST entry to make room - which is exactly the head that was just peeked.
///
/// On a mismatch the wrongly-chosen handler would return `.permanentFailure`, which `commit` turns
/// into `.discarded`, so a valid consent receipt would be discarded rather than retried. Routing
/// inside `submit`, which the queue calls with the entry it actually removed under the lock,
/// closes that window.
///
/// Create one per drain: `handledCarriedReceipt` describes the last (and intended only) call.
final class RoutingSubmissionHandler: SubmissionHandler, @unchecked Sendable {

    private let categoryReceipt: SubmissionHandler
    private let iabEncode: SubmissionHandler
    private let gppEncode: SubmissionHandler
    private let hybrid: SubmissionHandler

    private let lock = NSLock()
    private var _handledCarriedReceipt = false

    /// Whether the entry this router actually handled was one that submits a receipt, and may
    /// therefore move `lastSubmitOutcome`. Read after `drainOne` returns. False when nothing was
    /// handled, so an empty queue cannot move the outcome either.
    var handledCarriedReceipt: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _handledCarriedReceipt
    }

    init(
        categoryReceipt: SubmissionHandler,
        iabEncode: SubmissionHandler,
        gppEncode: SubmissionHandler,
        hybrid: SubmissionHandler
    ) {
        self.categoryReceipt = categoryReceipt
        self.iabEncode = iabEncode
        self.gppEncode = gppEncode
        self.hybrid = hybrid
    }

    func submit(_ submission: PendingSubmission, epoch: Int) async -> SubmitResult {
        let handler: SubmissionHandler
        let carriesReceipt: Bool
        switch submission {
        case .categoryReceipt:
            handler = categoryReceipt
            carriesReceipt = true
        case .iabEncode:
            handler = iabEncode
            carriesReceipt = false
        case .gppEncode:
            handler = gppEncode
            carriesReceipt = false
        case .hybridIabThenReceipt:
            // Deliberately not receipt-carrying: HybridSubmissionHandler enqueues its receipt and
            // returns the ENCODE's outcome from every arm. The derived .categoryReceipt sets the
            // outcome when it drains, which is the honest moment.
            handler = hybrid
            carriesReceipt = false
        }
        lock.lock()
        _handledCarriedReceipt = carriesReceipt
        lock.unlock()
        return await handler.submit(submission, epoch: epoch)
    }
}

extension IabEmitter: SubmissionHandler {

    /// Drains one queued IAB encode: POST, classify, and write the `IABTCF_*` keys on success.
    public func submit(_ submission: PendingSubmission, epoch: Int) async -> SubmitResult {
        guard case .iabEncode(let encodeUrl, let requestJson) = submission else {
            return .permanentFailure(reason: "IabEmitter got \(submission.kindLabel)")
        }
        return await performQueuedEncode(url: encodeUrl, requestJson: requestJson)
    }
}

extension GppEmitter: SubmissionHandler {

    /// Drains one queued GPP encode: POST, classify, and write the `IABGPP_*` /
    /// `IABUSPrivacy_*` keys on success.
    public func submit(_ submission: PendingSubmission, epoch: Int) async -> SubmitResult {
        guard case .gppEncode(let encodeUrl, let requestJson) = submission else {
            return .permanentFailure(reason: "GppEmitter got \(submission.kindLabel)")
        }
        return await performQueuedEncode(url: encodeUrl, requestJson: requestJson)
    }
}

/// Drains a hybrid IAB-plus-category submission.
///
/// One queue entry, two steps, in this order because the second depends on the first:
///  1. POST the IAB encode and persist the `IABTCF_*` keys.
///  2. Build the category receipt WITH the returned TC string and enqueue it.
///
/// Step 2's receipt is a DERIVATIVE submission, so it goes in through `enqueueIfEpochMatches`. If
/// the user withdrew consent while step 1 was in flight, the epoch has moved and the receipt is
/// dropped rather than enqueued - otherwise a withdrawal could be followed by a receipt describing
/// the consent they just withdrew.
///
/// **A permanently-rejected encode still submits the receipt, without a TC string.** The category
/// decision was real and the user made it; discarding its audit record because the IAB half failed
/// would lose the more important of the two. A retryable failure leaves the whole entry queued, so
/// the encode is reattempted and no receipt is sent yet - the alternative would submit one receipt
/// per attempt.
public struct HybridSubmissionHandler: SubmissionHandler {

    private let emitter: IabEmitter
    private let queue: SubmissionQueue
    private let encoder: JSONEncoder

    public init(emitter: IabEmitter, queue: SubmissionQueue) {
        self.emitter = emitter
        self.queue = queue
        self.encoder = JSONEncoder()
    }

    public func submit(_ submission: PendingSubmission, epoch: Int) async -> SubmitResult {
        guard case .hybridIabThenReceipt(let encodeUrl, let requestJson, let receipt) = submission else {
            return .permanentFailure(reason: "HybridSubmissionHandler got \(submission.kindLabel)")
        }

        let (result, tcString) = await emitter.performQueuedEncodeReturningTcString(
            url: encodeUrl, requestJson: requestJson
        )

        switch result {
        case .retry:
            // Leave the whole entry queued; nothing is submitted yet.
            return .retry
        case .success:
            enqueueReceipt(receipt, iabTcString: tcString, epoch: epoch)
            return .success
        case .permanentFailure(let reason):
            SdkLog.submission.warning(
                "Hybrid IAB encode permanently failed (\(reason, privacy: .public)); submitting the category receipt without a TC string"
            )
            enqueueReceipt(receipt, iabTcString: nil, epoch: epoch)
            // The entry leaves the queue: the encode will never succeed, and the receipt it owed is
            // now queued in its own right.
            return .permanentFailure(reason: reason)
        }
    }

    private func enqueueReceipt(_ receipt: HybridReceiptMetadata, iabTcString: String?, epoch: Int) {
        let submission = BannerSubmissionBuilder.build(metadata: receipt, iabTcString: iabTcString)
        guard let data = try? encoder.encode(submission),
              let json = String(data: data, encoding: .utf8) else {
            SdkLog.submission.warning("Hybrid category receipt could not be encoded; dropping it")
            return
        }
        let accepted = queue.enqueueIfEpochMatches(
            .categoryReceipt(submitUrl: receipt.submitUrl, receiptJson: json),
            expectedEpoch: epoch
        )
        if !accepted {
            SdkLog.submission.warning(
                "Consent was cleared mid-flight; discarding the derived hybrid category receipt"
            )
        }
    }
}
