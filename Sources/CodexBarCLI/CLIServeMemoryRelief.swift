import CodexBarCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc

/// Swift's Glibc module does not import <malloc.h>.
@_silgen_name("malloc_trim")
private func glibcMallocTrim(_ pad: Int) -> Int32
#endif

/// `serve` can run for weeks between requests. Give its memory back once a burst of work is over, and never wake up
/// while nobody asks for anything.
final class CLIServeMemoryRelief: @unchecked Sendable {
    private let quietDelay: Duration
    private let release: @Sendable () async -> Void
    private let lock = NSLock()
    private var pending: Task<Void, Never>?

    init(
        quietDelay: Duration,
        release: @escaping @Sendable () async -> Void = {
            await CostUsageStoreAccess.releaseIdleScans()
            #if canImport(Glibc)
            // Refresh allocations can leave free pages inside arena heaps that glibc retains indefinitely.
            _ = glibcMallocTrim(0)
            #endif
        })
    {
        self.quietDelay = quietDelay
        self.release = release
    }

    /// A dashboard that polls every minute should find the last scan still warm. With longer intervals, reloading it
    /// costs less than keeping it.
    static func quietDelay(refreshInterval: TimeInterval) -> Duration {
        .seconds(30 + min(max(refreshInterval, 0), 120))
    }

    @Sendable
    func workFinished() {
        self.lock.withLock {
            self.pending?.cancel()
            self.pending = Task.detached(priority: .utility) { [quietDelay, release] in
                try? await Task.sleep(for: quietDelay, tolerance: quietDelay / 6)
                guard !Task.isCancelled else { return }
                await release()
            }
        }
    }

    #if canImport(Darwin)
    /// malloc reads its policy before `main`, and macOS 27 no longer returns free pages on request. Restart in place,
    /// keeping the process ID, with the policy the app launches with.
    static func restartWithAppAllocatorPolicy() {
        let policy = "MallocSpaceEfficient"
        if getenv(policy) == nil, let path = CodexBarCLI.processExecutablePath() {
            setenv(policy, "1", 1)
            execv(path, CommandLine.unsafeArgv)
        }
        // Provider CLIs keep the default policy.
        unsetenv(policy)
    }
    #endif
}
