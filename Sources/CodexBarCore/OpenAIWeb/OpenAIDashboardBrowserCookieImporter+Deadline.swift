#if os(macOS)
import Foundation

extension OpenAIDashboardBrowserCookieImporter {
    private struct PendingCookieStoreMutation {
        let token: UUID
        let task: Task<Void, Never>
    }

    @MainActor private static var pendingCookieStoreMutations: [ObjectIdentifier: PendingCookieStoreMutation] = [:]
    private nonisolated static let cookieCacheQueue = DispatchQueue(
        label: "com.steipete.codexbar.openai-cookie-cache")
    private nonisolated static let deadlineQueue = DispatchQueue(
        label: "com.steipete.codexbar.openai-cookie-deadline",
        qos: .userInitiated)

    private final class CookieLoadCompletion: @unchecked Sendable {
        private let lock = NSLock()
        private var didFinish = false

        func finish(_ action: () -> Void) {
            let shouldFinish = self.lock.withLock {
                guard !self.didFinish else { return false }
                self.didFinish = true
                return true
            }
            if shouldFinish { action() }
        }
    }

    nonisolated static func remainingTimeout(
        until deadline: Date?,
        cappedAt localLimit: TimeInterval? = nil,
        now: Date = Date()) throws -> TimeInterval
    {
        guard let deadline else {
            return localLimit.map(OpenAIDashboardFetcher.sanitizedTimeout) ?? .greatestFiniteMagnitude
        }
        let remaining = deadline.timeIntervalSince(now)
        guard remaining > 0 else { throw URLError(.timedOut) }
        guard let localLimit else { return remaining }
        return min(OpenAIDashboardFetcher.sanitizedTimeout(localLimit), remaining)
    }

    nonisolated static func runBoundedCookieLoad<T: Sendable>(
        deadline: Date?,
        timeoutObserver: (@Sendable () -> Void)? = nil,
        operation: @escaping @Sendable () throws -> T) async throws -> T
    {
        // The GCD loader does not inherit TaskLocal prompt policy or retry selection.
        let contextualOperation = BrowserCookieAccessGate.operationPreservingAccessContext(operation)
        return try await self.runBounded(deadline: deadline, timeoutObserver: timeoutObserver) { finish in
            DispatchQueue.global(qos: .userInitiated).async { finish(Result(catching: contextualOperation)) }
        }
    }

    nonisolated static func runBoundedCookieCacheOperation<T: Sendable>(
        deadline: Date?,
        operation: @escaping @Sendable () throws -> T) async throws -> T
    {
        try await self.runBounded(deadline: deadline) { finish in
            self.cookieCacheQueue.async { finish(Result(catching: operation)) }
        }
    }

    static func runBoundedValueCallback<T: Sendable>(
        deadline: Date?,
        timeoutObserver: (@Sendable () -> Void)? = nil,
        start: (@escaping @Sendable (T) -> Void) -> Void) async throws -> T
    {
        try await self.runBounded(deadline: deadline, timeoutObserver: timeoutObserver) { finish in
            start { finish(.success($0)) }
        }
    }

    /// Resumes once, with whichever comes first: the started work or the deadline.
    private nonisolated(nonsending) static func runBounded<T: Sendable>(
        deadline: Date?,
        timeoutObserver: (@Sendable () -> Void)? = nil,
        start: (@escaping @Sendable (Result<T, any Error>) -> Void) -> Void) async throws -> T
    {
        let timeout = try deadline.map { try self.remainingTimeout(until: $0) }
        let completion = CookieLoadCompletion()
        return try await withCheckedThrowingContinuation { continuation in
            start { result in
                completion.finish { continuation.resume(with: result) }
            }
            guard let timeout else { return }
            self.deadlineQueue.asyncAfter(deadline: .now() + timeout) {
                completion.finish {
                    timeoutObserver?()
                    continuation.resume(throwing: URLError(.timedOut))
                }
            }
        }
    }

    static func runSerializedCallback(
        key: ObjectIdentifier,
        deadline: Date?,
        start: @escaping (@escaping @Sendable () -> Void) -> Void) async throws
    {
        while let pending = self.pendingCookieStoreMutations[key] {
            try await self.waitForMutation(pending.task, deadline: deadline)
            if self.pendingCookieStoreMutations[key]?.token == pending.token {
                self.pendingCookieStoreMutations[key] = nil
            }
        }

        let token = UUID()
        let task = Task { @MainActor in
            await withCheckedContinuation { continuation in
                start { continuation.resume() }
            }
        }
        self.pendingCookieStoreMutations[key] = PendingCookieStoreMutation(token: token, task: task)
        Task { @MainActor in
            await task.value
            if self.pendingCookieStoreMutations[key]?.token == token {
                self.pendingCookieStoreMutations[key] = nil
            }
        }
        try await self.waitForMutation(task, deadline: deadline)
    }

    private static func waitForMutation(_ task: Task<Void, Never>, deadline: Date?) async throws {
        let grace = try deadline.map { _ in try Duration.seconds(self.remainingTimeout(until: deadline)) }
        let waiter = Task<Void, Error> { await task.value }
        switch await BoundedTaskJoin(sourceTask: waiter).value(joinGrace: grace) {
        case .value: return
        case let .failure(error): throw error
        case .timedOut: throw URLError(.timedOut)
        }
    }

    @MainActor private static var persistentCookieTransactions: [String: PendingCookieStoreMutation] = [:]

    /// Hold the account jar through validation and rollback, not just individual WebKit writes.
    static func withPersistentCookieTransaction<T: Sendable>(
        key: String,
        deadline: Date?,
        operation: @escaping @MainActor () async throws -> T) async throws -> T
    {
        while let pending = self.persistentCookieTransactions[key] {
            try Task.checkCancellation()
            try await self.waitForMutation(pending.task, deadline: deadline)
            if self.persistentCookieTransactions[key]?.token == pending.token {
                self.persistentCookieTransactions[key] = nil
            }
        }
        let token = UUID()
        let task = Task {
            try Task.checkCancellation()
            _ = try Self.remainingTimeout(until: deadline)
            return try await operation()
        }
        let completion = Task { _ = await task.result }
        self.persistentCookieTransactions[key] = PendingCookieStoreMutation(token: token, task: completion)
        defer {
            if self.persistentCookieTransactions[key]?.token == token {
                self.persistentCookieTransactions[key] = nil
            }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
#endif
