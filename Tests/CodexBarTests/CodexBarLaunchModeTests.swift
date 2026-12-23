import Foundation
import Testing
@testable import CodexBar

@MainActor
struct CodexBarLaunchModeTests {
    @Test @MainActor
    func `app allocator policy does not remain in the inherited environment`() {
        let key = "MallocSpaceEfficient"
        let original = getenv(key).map { String(cString: $0) }
        defer {
            if let original {
                setenv(key, original, 1)
            } else {
                unsetenv(key)
            }
        }
        setenv(key, "1", 1)
        // Materialize Foundation's view too, as subprocess launchers use it.
        let before = ProcessInfo.processInfo.environment[key]
        #expect(before == "1")

        CodexBarEntryPoint.removeAllocatorEnvironmentOverride()

        let inherited = ProcessInfo.processInfo.environment[key]
        #expect(inherited == nil)
        #expect(getenv(key) == nil)
    }

    @Test
    func `normal launch starts the application`() {
        #expect(CodexBarLaunchMode.resolve(arguments: ["/Applications/CodexBar"]) == .application)
    }

    @Test
    func `hook event launch skips application initialization`() {
        #expect(CodexBarLaunchMode.resolve(
            arguments: ["/Applications/CodexBar", "--hook-event"]) == .hookEvent)
    }

    @Test
    func `hook event is recognized among other arguments`() {
        #expect(CodexBarLaunchMode.resolve(
            arguments: ["/Applications/CodexBar", "--verbose", "--hook-event"]) == .hookEvent)
    }

    @Test
    func `similar argument still starts the application`() {
        #expect(CodexBarLaunchMode.resolve(
            arguments: ["/Applications/CodexBar", "--hook-events"]) == .application)
    }

    @Test
    func `the first launch holds the single instance lock`() throws {
        let directory = try Self.makeLockDirectory()
        defer { Self.cleanup(directory) }
        #expect(CodexBarSingleInstance.shouldContinueLaunch(
            arguments: ["/Applications/CodexBar"],
            lockDirectory: directory) == true)
    }

    @Test
    func `a second launch yields to the running instance`() throws {
        let directory = try Self.makeLockDirectory()
        defer { Self.cleanup(directory) }
        #expect(CodexBarSingleInstance.shouldContinueLaunch(
            arguments: ["/Applications/CodexBar"],
            lockDirectory: directory) == true)
        #expect(CodexBarSingleInstance.shouldContinueLaunch(
            arguments: ["/tmp/CodexBar"],
            lockDirectory: directory) == false)
    }

    @Test
    func `allow multiple instances bypasses the lock`() throws {
        let directory = try Self.makeLockDirectory()
        defer { Self.cleanup(directory) }
        #expect(CodexBarSingleInstance.shouldContinueLaunch(
            arguments: ["/tmp/CodexBar", "--allow-multiple-instances"],
            lockDirectory: directory) == true)
    }

    @Test
    func `release and debug bundles hold independent locks`() throws {
        let directory = try Self.makeLockDirectory()
        defer { Self.cleanup(directory) }
        let release = "com.steipete.codexbar"
        let debug = "com.steipete.codexbar.debug"
        #expect(CodexBarSingleInstance.shouldContinueLaunch(
            arguments: ["/Applications/CodexBar"],
            bundleIdentifier: release,
            lockDirectory: directory) == true)
        #expect(CodexBarSingleInstance.shouldContinueLaunch(
            arguments: ["/tmp/CodexBar"],
            bundleIdentifier: debug,
            lockDirectory: directory) == true)
        #expect(CodexBarSingleInstance.shouldContinueLaunch(
            arguments: ["/tmp/CodexBar"],
            bundleIdentifier: debug,
            lockDirectory: directory) == false)
    }

    @Test
    func `an in-place update waits for the older process to exit`() {
        let installed = URL(fileURLWithPath: "/Applications/CodexBar.app")
        var running: [CodexBarSingleInstance.RunningInstance] = [(Int32(42), installed)]
        let permitted = CodexBarSingleInstance.permitsExistingInstances(
            bundleURL: installed,
            runningInstances: { running },
            waitForExit: { pid in
                #expect(pid == 42)
                running.removeAll()
                return true
            })
        #expect(permitted)
    }

    @Test
    func `a different installed path yields without waiting`() {
        let installed = URL(fileURLWithPath: "/Applications/CodexBar.app")
        let duplicate = URL(fileURLWithPath: "/tmp/CodexBar.app")
        let permitted = CodexBarSingleInstance.permitsExistingInstances(
            bundleURL: duplicate,
            runningInstances: { [(Int32(42), installed)] },
            waitForExit: { _ in
                Issue.record("A separate copy must not wait for the installed app.")
                return true
            })
        #expect(!permitted)
    }

    @Test
    func `an old process that stays up still blocks the in-place launch`() {
        let installed = URL(fileURLWithPath: "/Applications/CodexBar.app")
        let permitted = CodexBarSingleInstance.permitsExistingInstances(
            bundleURL: installed,
            runningInstances: { [(Int32(42), installed)] },
            waitForExit: { _ in false })
        #expect(!permitted)
    }

    private static func makeLockDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-single-instance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func cleanup(_ directory: URL) {
        CodexBarSingleInstance.releaseLocksForTesting()
        try? FileManager.default.removeItem(at: directory)
    }
}
