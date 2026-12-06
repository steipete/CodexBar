import AppKit
import Foundation

/// Stops a second CodexBar menu-bar process from starting.
///
/// The lock is scoped to the user and bundle identifier and releases when the process
/// exits, including on a crash. Launches with `--allow-multiple-instances` skip the check.
@MainActor
enum CodexBarSingleInstance {
    typealias RunningInstance = (pid: pid_t, bundleURL: URL?)

    private static var retainedLockFD: Int32 = -1

    static func shouldContinueLaunch(
        arguments: [String],
        userID: uid_t = getuid(),
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.steipete.codexbar",
        lockDirectory: URL? = nil) -> Bool
    {
        if arguments.dropFirst().contains("--allow-multiple-instances") {
            return true
        }
        let directory = lockDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-\(userID)", isDirectory: true)
        let fd = self.acquireLock(in: directory, bundleIdentifier: bundleIdentifier)
        if fd < 0 {
            return false
        }
        // Tests pass their own directory and close the descriptor themselves.
        if lockDirectory == nil {
            // Older versions do not take this lock. They may open the replacement
            // at the same installed path while their AppKit shutdown is still in progress.
            guard self.permitsExistingInstances(
                bundleURL: Bundle.main.bundleURL,
                runningInstances: { self.runningInstances(bundleIdentifier: bundleIdentifier) },
                waitForExit: self.waitForPredecessorExit)
            else {
                if fd != Int32.max { close(fd) }
                return false
            }
            self.retainedLockFD = fd
        } else {
            #if DEBUG
            Self.testLockFDs.append(fd)
            #else
            close(fd)
            #endif
        }
        return true
    }

    #if DEBUG
    static func releaseLocksForTesting() {
        for fd in self.testLockFDs where fd >= 0 {
            close(fd)
        }
        self.testLockFDs.removeAll()
    }

    private static var testLockFDs: [Int32] = []
    #endif

    private static func acquireLock(in directory: URL, bundleIdentifier: String) -> Int32 {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            // Fail open: a missing temp directory should not stop the menu bar from launching.
            return Int32.max
        }
        let path = directory.appendingPathComponent("\(bundleIdentifier).instance.lock").path
        // O_CLOEXEC keeps a spawned CodexBarCLI helper from holding the lock after this process exits.
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return Int32.max }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    static func permitsExistingInstances(
        bundleURL: URL,
        runningInstances: () -> [RunningInstance],
        waitForExit: (pid_t) -> Bool) -> Bool
    {
        let instances = runningInstances()
        guard let predecessor = instances.first else { return true }
        guard instances.count == 1,
              predecessor.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path ==
              bundleURL.resolvingSymlinksInPath().standardizedFileURL.path,
              waitForExit(predecessor.pid)
        else { return false }
        return runningInstances().isEmpty
    }

    private static func runningInstances(bundleIdentifier: String) -> [RunningInstance] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .compactMap { app in
                let pid = app.processIdentifier
                guard pid > 0, pid != getpid(), self.isRunning(pid) else { return nil }
                return (pid, app.bundleURL)
            }
    }

    private static func waitForPredecessorExit(_ pid: pid_t) -> Bool {
        // v0.85.0 can spend up to five seconds draining its HTTP helper during shutdown.
        let deadline = ContinuousClock.now + .seconds(8)
        while self.isRunning(pid) {
            guard ContinuousClock.now < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return true
    }

    private static func isRunning(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno != ESRCH
    }
}
