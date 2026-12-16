import Foundation
#if canImport(BackgroundTasks) && os(iOS)
import BackgroundTasks
#endif

/// SDK-owned background drain for the submission queue.
///
/// The iOS analog of Android's `FlushPendingWorker`.
///
/// **The host must declare the task identifier.** `BGTaskScheduler` requires the identifier to
/// appear in the app's `Info.plist` under `BGTaskSchedulerPermittedIdentifiers`, and only the host
/// can edit that, so the identifier is passed in rather than fixed by the SDK.
///
/// ```swift
/// // In the app's init, BEFORE launch finishes:
/// BackgroundDrain.register(taskIdentifier: "com.example.app.consent-flush")
/// ```
///
/// `BGAppRefreshTask` firing is opportunistic: iOS decides when, and it cannot be triggered
/// programmatically outside an Xcode debugger session (`_simulateLaunchForTaskWithIdentifier`).
/// Once woken, the handler drains through `ConsentClient.flushPending`.
public enum BackgroundDrain {


    /// The identifier registered by the host, captured so `schedule()` can re-arm without the
    /// caller passing it again. Nil until `register` is called; scheduling is then a no-op, which
    /// is the correct behaviour for a host that has not opted in.
    nonisolated(unsafe) private static var registeredIdentifier: String?
    /// The defaults suite captured alongside `registeredIdentifier`, so the drain built in
    /// `handle` reads and writes the SAME suite the host's queue and stores use.
    nonisolated(unsafe) private static var registeredDefaults: UserDefaults = .standard
    private static let identifierLock = NSLock()

    private static var identifier: String? {
        identifierLock.lock(); defer { identifierLock.unlock() }
        return registeredIdentifier
    }

    private static var defaults: UserDefaults {
        identifierLock.lock(); defer { identifierLock.unlock() }
        return registeredDefaults
    }

    /// Test-only seam: what the most recent `register` call captured. `BGTaskScheduler` itself is
    /// iOS-only and cannot be driven off-device, but the capture above can be read on any platform.
    static var registeredIdentifierForTesting: String? { identifier }
    static var registeredDefaultsForTesting: UserDefaults { defaults }

    #if canImport(BackgroundTasks) && os(iOS)

    /// Register the drain task. Must be called before the app finishes launching, and the
    /// identifier must be in `BGTaskSchedulerPermittedIdentifiers`.
    ///
    /// - Parameter defaults: the suite the drain's queue (and the store it hands to
    ///   `ConsentClient`) should use. Defaults to `.standard`; a host on an App Group suite must
    ///   pass it here so a background drain sees the same submissions the foreground app queued.
    ///   Whichever suite is passed becomes the exposure boundary for the queued submissions the
    ///   drain reads and writes: an App Group suite shared with extensions or a companion app
    ///   makes that state readable by those processes too.
    public static func register(taskIdentifier: String, defaults: UserDefaults = .standard) {
        identifierLock.lock()
        registeredIdentifier = taskIdentifier
        registeredDefaults = defaults
        identifierLock.unlock()

        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refresh)
        }
    }

    /// Ask iOS for a future drain slot. Safe to call repeatedly, and a no-op when the host never
    /// registered. Errors (simulator restrictions, throttling) are deliberately swallowed: failing
    /// to get a speculative slot must never surface as a consent error.
    public static func schedule() {
        guard let taskIdentifier = identifier else { return }
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        let defaults = Self.defaults
        let queue = UserDefaultsSubmissionQueue(defaults: defaults)

        guard queue.peek() != nil else {
            // Nothing queued: complete WITHOUT re-arming. Repeated no-op wakes invite App Refresh
            // throttling, and the app re-arms whenever it is next used.
            task.setTaskCompleted(success: true)
            return
        }
        schedule() // more may arrive; keep the chain alive

        // No config fetch, and no persisted container id or base URL. Every PendingSubmission
        // carries its own ABSOLUTE destination URL, so draining needs nothing but a transport.
        let client = ConsentClient(
            transport: HttpConsentTransport(),
            store: UserDefaultsConsentStore(defaults: defaults),
            queue: queue
        )

        // Apple-required ordering: install the expiration handler BEFORE starting work, so an
        // early expiry can always cancel.
        var work: Task<Void, Never>?
        task.expirationHandler = { work?.cancel() }
        work = Task {
            do {
                let drained = try await client.flushPending()
                SdkLog.submission.info("Background drain dealt with \(drained, privacy: .public) submission(s)")
                task.setTaskCompleted(success: true)
            } catch {
                task.setTaskCompleted(success: false)
            }
        }
    }

    #else

    /// No-op on platforms without BackgroundTasks (the package also builds for macOS). Present so
    /// call sites need no availability dance. Still captures the identifier and defaults - there is
    /// nothing to wire up to `BGTaskScheduler` on this platform, but the capture stays readable
    /// through `registeredDefaultsForTesting`.
    public static func register(taskIdentifier: String, defaults: UserDefaults = .standard) {
        identifierLock.lock()
        registeredIdentifier = taskIdentifier
        registeredDefaults = defaults
        identifierLock.unlock()
    }

    /// No-op on platforms without BackgroundTasks.
    public static func schedule() {}

    #endif
}
