import Foundation

package final class ProcessTermination: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var continuation: CheckedContinuation<Int32, Never>?

    package init() {}

    package var value: Int32? {
        self.lock.withLock { self.status }
    }

    package func resolve(_ status: Int32) {
        let continuation = self.lock.withLock {
            self.status = status
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: status)
    }

    package func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            let status = self.lock.withLock {
                self.continuation = self.status == nil ? continuation : nil
                return self.status
            }

            if let status {
                continuation.resume(returning: status)
            }
        }
    }
}
