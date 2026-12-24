import Foundation

/// Counts sessions that were read before their requests were loaded. That is a programming error, and tests stop at it.
/// A release build must not crash at every refresh: it discards that scan, keeps the saved history and loads all
/// requests from the next scan on.
final class CostUsageUnloadedRequests: @unchecked Sendable {
    private static let shared = CostUsageUnloadedRequests()

    static var current: CostUsageUnloadedRequests {
        #if DEBUG
        CostUsageStoreTestHooks.current.unloadedRequests ?? self.shared
        #else
        self.shared
        #endif
    }

    private let lock = NSLock()
    private var reads = 0

    var count: Int {
        self.lock.withLock { self.reads }
    }

    static func record() {
        #if DEBUG
        precondition(CostUsageStoreTestHooks.current.unloadedRequests != nil, "Load requests before reading a session")
        #endif
        let isFirst = self.current.lock.withLock {
            self.current.reads += 1
            return self.current.reads == 1
        }
        if isFirst { CostUsageStore.log.error("Read a Codex session before its requests; loading all from now on") }
    }
}
