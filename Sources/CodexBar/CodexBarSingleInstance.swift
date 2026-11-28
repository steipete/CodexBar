import AppKit
import Foundation

/// Stops a second CodexBar menu-bar process from starting.
///
/// `LSUIElement` apps are not covered by `LSMultipleInstancesProhibited`, and two copies
/// with the same bundle id (an installed app plus a local proof build) both stay running.
/// The lock is an inherited file descriptor, so it releases when the owning process exits,
/// including a crash. A different user, or a launch that passes `--allow-multiple-instances`,
/// is left alone.
@MainActor
enum CodexBarSingleInstance {
    private static let lockName = "com.steipete.codexbar.instance.lock"
    private static var retainedLockFD: Int32 = -1

    static func shouldContinueLaunch(
        arguments: [String],
        userID: uid_t = getuid(),
        lockDirectory: URL? = nil) -> Bool
    {
        if arguments.dropFirst().contains("--allow-multiple-instances") {
            return true
        }
        // The installed app does not take this lock, so a local build must also see it by bundle id.
        if lockDirectory == nil, self.anotherInstanceIsRunning() {
            return false
        }
        let directory = lockDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-\(userID)", isDirectory: true)
        let fd = self.acquireLock(in: directory)
        if fd < 0 {
            return false
        }
        // Tests pass their own directory and close the descriptor themselves.
        if lockDirectory == nil {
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

    private static func acquireLock(in directory: URL) -> Int32 {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            // Fail open: a missing temp directory should not stop the menu bar from launching.
            return Int32.max
        }
        let path = directory.appendingPathComponent(self.lockName).path
        // O_CLOEXEC keeps a spawned CodexBarCLI helper from holding the lock after this process exits.
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return Int32.max }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    private static func anotherInstanceIsRunning() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.steipete.codexbar"
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != getpid() }
    }
}
