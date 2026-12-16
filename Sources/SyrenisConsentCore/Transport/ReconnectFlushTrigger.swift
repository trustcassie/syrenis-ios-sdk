import Foundation
import Network

/// Edge-triggered flush trigger for connectivity changes: fires `onReconnect` when the path
/// transitions from unsatisfied (or unknown) to satisfied - including the first satisfied
/// report, so anything queued while the app was dead drains on startup. It does NOT fire on
/// repeated satisfied callbacks: NWPathMonitor re-delivers the current path on minor changes
/// (interface cost, constrained flags), and a level-triggered flush would hammer the queue.
///
/// This is the iOS counterpart of the Android WorkManager drain's network constraint. Pure
/// logic, seam-tested; pair it with [ConnectivityFlushMonitor] for the real NWPathMonitor feed.
public final class ReconnectFlushTrigger: @unchecked Sendable {

    private let onReconnect: @Sendable () -> Void
    private let lock = NSLock()
    private var wasSatisfied = false

    public init(onReconnect: @escaping @Sendable () -> Void) {
        self.onReconnect = onReconnect
    }

    public func pathChanged(satisfied: Bool) {
        lock.lock()
        let fire = satisfied && !wasSatisfied
        wasSatisfied = satisfied
        lock.unlock()
        if fire { onReconnect() }
    }
}

/// Thin NWPathMonitor adapter feeding a [ReconnectFlushTrigger]. Hosts start it (e.g. at app
/// launch) with a closure that drains the pending queue.
///
/// NWPathMonitor itself is single-use (it cannot be restarted after cancel), so this wrapper
/// creates a fresh monitor on every start() - stop()/start() cycles work as a host would expect.
public final class ConnectivityFlushMonitor: @unchecked Sendable {

    private let trigger: ReconnectFlushTrigger
    private let lock = NSLock()
    private var monitor: NWPathMonitor?

    public init(onReconnect: @escaping @Sendable () -> Void) {
        self.trigger = ReconnectFlushTrigger(onReconnect: onReconnect)
    }

    public func start(queue: DispatchQueue = DispatchQueue(label: "syrenis-connectivity-flush")) {
        lock.lock(); defer { lock.unlock() }
        monitor?.cancel()
        let fresh = NWPathMonitor()
        fresh.pathUpdateHandler = { [trigger] path in
            trigger.pathChanged(satisfied: path.status == .satisfied)
        }
        fresh.start(queue: queue)
        monitor = fresh
    }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        monitor?.cancel()
        monitor = nil
    }
}
