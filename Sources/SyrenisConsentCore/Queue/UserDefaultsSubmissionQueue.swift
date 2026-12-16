import Foundation

/// `UserDefaults`-backed `SubmissionQueue`. Port of the Kotlin
/// `SharedPreferencesSubmissionQueue`.
///
/// The queue persists as a single JSON array under one key, so a write is one atomic `UserDefaults`
/// set rather than a read-modify-write across several keys.
///
/// **Thread safety.** All compound operations take a lock that is shared per storage key, NOT
/// per instance. Two `UserDefaultsSubmissionQueue` values pointing at the same defaults (one held
/// by the client, one created inside a background task) must serialise against each other, and an
/// instance-level lock would let them interleave a read-modify-write and lose a submission. The
/// clear epoch is shared the same way, so a `clear()` from any instance invalidates in-flight
/// submissions held by every other.
public final class UserDefaultsSubmissionQueue: SubmissionQueue, @unchecked Sendable {

    private let defaults: UserDefaults
    private let storageKey: String

    /// - Parameters:
    ///   - defaults: where the queue lives. Injectable so tests get an isolated suite.
    ///   - storageKey: the defaults key. Also identifies the shared lock and epoch, so two
    ///     instances agree exactly when they target the same key.
    public init(defaults: UserDefaults = .standard, storageKey: String = "syrenis_submission_queue") {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    // MARK: - shared lock and epoch, keyed by storage key

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var locks: [String: NSLock] = [:]
    nonisolated(unsafe) private static var epochs: [String: Int] = [:]

    /// The shared lock for this storage key. Capture it once per call: it is computed, and
    /// re-resolving it inside a `defer` would take the registry lock again.
    private var lock: NSLock {
        Self.registryLock.lock(); defer { Self.registryLock.unlock() }
        if let existing = Self.locks[storageKey] { return existing }
        let fresh = NSLock()
        Self.locks[storageKey] = fresh
        return fresh
    }

    private func readEpoch() -> Int {
        Self.registryLock.lock(); defer { Self.registryLock.unlock() }
        return Self.epochs[storageKey] ?? 0
    }

    private func bumpEpoch() {
        Self.registryLock.lock(); defer { Self.registryLock.unlock() }
        Self.epochs[storageKey] = (Self.epochs[storageKey] ?? 0) + 1
    }

    public func currentEpoch() -> Int { readEpoch() }

    // MARK: - enqueue

    public func enqueue(_ submission: PendingSubmission) {
        let l = lock; l.lock(); defer { l.unlock() }
        enqueueLocked(submission)
    }

    @discardableResult
    public func enqueueIfEpochMatches(_ submission: PendingSubmission, expectedEpoch: Int) -> Bool {
        let l = lock; l.lock(); defer { l.unlock() }
        guard readEpoch() == expectedEpoch else {
            // Consent was withdrawn while the parent submission was in flight, so its derivative
            // must not be persisted.
            SdkLog.submission.warning(
                "Discarding derivative \(submission.kindLabel, privacy: .public): queue cleared during submission"
            )
            return false
        }
        enqueueLocked(submission)
        return true
    }

    /// Caller must hold the lock.
    private func enqueueLocked(_ submission: PendingSubmission) {
        var queue = readQueueLocked()
        if queue.count >= submissionQueueCapacity {
            let dropped = queue.removeFirst()
            SdkLog.submission.warning(
                """
                Submission queue at capacity (\(submissionQueueCapacity, privacy: .public)); \
                dropped the oldest \(dropped.kindLabel, privacy: .public)
                """
            )
        }
        queue.append(submission)
        writeQueueLocked(queue)
    }

    // MARK: - drain

    public func drainOne(handler: SubmissionHandler) async -> DrainResult {
        // Split into two SYNCHRONOUS locked steps with the await between them. NSLock must not be
        // taken from an async context (an error under the Swift 6 language mode), and this shape
        // also makes "never hold the lock across an await" structural rather than a comment.
        guard let (head, epochAtRemoval) = takeHead() else { return .queueEmpty }
        let result = await handler.submit(head, epoch: epochAtRemoval)
        return commit(result, head: head, epochAtRemoval: epochAtRemoval)
    }

    /// Remove the head and capture the epoch, atomically.
    ///
    /// Removing BEFORE submitting is required, not an optimisation: if a handler enqueues a
    /// derivative while the queue is at capacity, cap enforcement drops the oldest entry, which
    /// would be this very head if it were still present.
    private func takeHead() -> (PendingSubmission, Int)? {
        let l = lock; l.lock(); defer { l.unlock() }
        var queue = readQueueLocked()
        guard !queue.isEmpty else { return nil }
        let head = queue.removeFirst()
        let epoch = readEpoch()
        writeQueueLocked(queue)
        return (head, epoch)
    }

    /// Commit the handler's outcome, atomically.
    private func commit(
        _ result: SubmitResult,
        head: PendingSubmission,
        epochAtRemoval: Int
    ) -> DrainResult {
        let l = lock; l.lock(); defer { l.unlock() }
        switch result {
        case .success:
            return .success

        case .permanentFailure(let reason):
            // Already removed by takeHead. Logged so that every discarded entry is traceable.
            SdkLog.submission.warning(
                "Discarded \(head.kindLabel, privacy: .public): \(reason, privacy: .public)"
            )
            return .discarded(reason: reason)

        case .retry:
            guard readEpoch() == epochAtRemoval else {
                // A clear() landed while this was in flight. Re-inserting would resurrect a
                // decision the user has withdrawn.
                SdkLog.submission.warning(
                    "Discarded \(head.kindLabel, privacy: .public): queue cleared during submission"
                )
                return .discarded(reason: "queue cleared during submission")
            }
            writeQueueLocked([head] + readQueueLocked())
            return .retry
        }
    }

    // MARK: - inspection and clear

    public func peek() -> PendingSubmission? {
        let l = lock; l.lock(); defer { l.unlock() }
        return readQueueLocked().first
    }

    public func snapshot() -> [PendingSubmission] {
        let l = lock; l.lock(); defer { l.unlock() }
        return readQueueLocked()
    }

    public func clear() {
        // Wipe and bump under ONE hold of the storage lock. bumpEpoch() takes the registry lock,
        // not this one, so if the bump happened after unlocking, a commit() acquiring the storage
        // lock in the gap would read the OLD epoch against a wiped queue, match, and re-insert the
        // head: a submission derived from consent the user has just withdrawn.
        //
        // Nesting is safe in this direction only: nothing takes the storage lock while holding the
        // registry lock, so storage -> registry cannot deadlock.
        let l = lock; l.lock(); defer { l.unlock() }
        defaults.removeObject(forKey: storageKey)
        afterWipeBeforeBumpForTesting?()
        bumpEpoch()
    }

    /// Test seam, nil in production: fires between the wipe and the epoch bump, while the storage
    /// lock is still held.
    ///
    /// It lets a test hold the midpoint open and assert that no other thread can observe it, which
    /// is the actual invariant. A test that merely races a background `clear()` against `commit()`
    /// cannot check that: dispatch latency dwarfs the gap.
    /// Unsynchronised on purpose, and marked to say so: it is written once by a test before the
    /// concurrency it observes begins, and never touched again. Anything that set it while a drain
    /// or clear was already in flight would be racing it. `nonisolated(unsafe)` for consistency with
    /// the statics above, which make the same "guarded by convention, not by the compiler" claim.
    nonisolated(unsafe) var afterWipeBeforeBumpForTesting: (@Sendable () -> Void)?

    // MARK: - persistence

    /// One queue entry, decoded so that an entry this build cannot understand yields nil instead of
    /// throwing.
    ///
    /// Without this, one unrecognised `kind` would fail the element decode, which would fail the
    /// ARRAY decode, which `readQueueLocked` self-heals to empty, so a single unknown entry would
    /// discard every other queued submission. Reachable on a downgrade, or the moment a fifth kind
    /// ships and an older build reads a queue written by a newer one.
    private struct LenientEntry: Decodable {
        let submission: PendingSubmission?

        init(from decoder: Decoder) throws {
            submission = try? PendingSubmission(from: decoder)
        }
    }

    /// Caller must hold the lock.
    ///
    /// Two different failures, handled differently. A blob that is not decodable JSON at all
    /// self-heals to empty and is wiped: it is already lost, and leaving it would break every
    /// subsequent enqueue. Individual entries this build cannot understand are skipped, and the
    /// rest are kept.
    ///
    /// A skipped entry is NOT wiped here, so a build that does understand it can still submit it.
    /// It does disappear on the next mutation, because every write re-encodes from what was
    /// decoded; preserving it across a downgrade-then-upgrade would mean round-tripping unknown
    /// entries as raw JSON, which is not worth the machinery for a case only a downgrade produces.
    private func readQueueLocked() -> [PendingSubmission] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        do {
            let entries = try JSONDecoder().decode([LenientEntry].self, from: data)
            let usable = entries.compactMap(\.submission)
            if usable.count != entries.count {
                // Logged so that every skipped entry is traceable.
                let skipped = entries.count - usable.count
                // The ternary needs an explicit privacy specifier: os.Logger defaults String
                // interpolations to .private, so without one it renders as <private> in release.
                SdkLog.submission.warning(
                    "Skipped \(skipped, privacy: .public) unreadable submission queue \(skipped == 1 ? "entry" : "entries", privacy: .public); kept \(usable.count, privacy: .public)"
                )
            }
            return usable
        } catch {
            SdkLog.submission.warning("Submission queue unreadable; resetting it")
            defaults.removeObject(forKey: storageKey)
            return []
        }
    }

    /// Caller must hold the lock.
    private func writeQueueLocked(_ queue: [PendingSubmission]) {
        guard let data = try? JSONEncoder().encode(queue) else {
            // Unreachable for these value types, but never leave a stale queue behind silently.
            SdkLog.submission.warning("Submission queue could not be encoded; leaving it unchanged")
            return
        }
        defaults.set(data, forKey: storageKey)
    }
}
