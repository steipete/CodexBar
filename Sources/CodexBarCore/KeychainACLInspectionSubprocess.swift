import Foundation

#if os(macOS)
import Darwin
import Security

@_silgen_name("csops")
private func codexBarCSOps(_ pid: pid_t, _ operation: UInt32, _ buffer: UnsafeMutableRawPointer?, _ size: Int) -> Int32

/// Runs the legacy Keychain ACL inspection in a short-lived copy of the running executable.
///
/// On affected macOS versions, `SecKeychainItemCopyAccess` leaves `securityd` replies mapped in its caller; a
/// child process returns that memory when it exits. Nothing is cached, and a reply is accepted only when the kernel
/// reports the parent's code-directory hash for the child.
public enum KeychainACLInspectionSubprocess {
    public static let environmentKey = "CODEXBAR_KEYCHAIN_ACL_INSPECTION"

    static let timeout: TimeInterval = 5

    struct Request: Codable, Equatable {
        let service: String
        let account: String?
        let requirePartition: Bool
    }

    struct Response: Codable, Equatable {
        let inspection: KeychainAccessPreflight.Inspection
        let observedLockedKeychain: Bool
    }

    enum Reply: Sendable {
        case completed(output: Data, codeDirectoryHash: String?)
        case timedOut
    }

    struct Launcher: Sendable {
        let send: @Sendable (_ encodedRequest: String) -> Reply?
        let codeDirectoryHash: String?
    }

    private static let log = CodexBarLog.logger(LogCategories.keychainPreflight)
    private static let stateLock = NSLock()
    private nonisolated(unsafe) static var enabledExecutableURL: URL?

    @TaskLocal static var operatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion

    #if DEBUG
    @TaskLocal static var launcherOverrideForTesting: Launcher?
    #endif

    public static func isRequested(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[self.environmentKey] != nil
    }

    public static func run(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        output: FileHandle = .standardOutput) -> Int32
    {
        self.run(environment: environment, output: output) { request in
            KeychainLegacyInteraction.disableProcessWideInteraction()
            return KeychainAccessPreflight.inspectGenericPassword(
                service: request.service,
                account: request.account,
                requirePartition: request.requirePartition)
        }
    }

    static func run(
        environment: [String: String],
        output: FileHandle,
        inspect: (Request) -> KeychainAccessPreflight.Inspection) -> Int32
    {
        // A child that resolves a stricter Keychain policy than its parent must not answer for it.
        guard !KeychainAccessGate.isDisabled,
              let request = self.decodeRequest(environment[self.environmentKey])
        else { return 1 }
        let response = self.respond(to: request, inspect: inspect)
        guard let data = try? JSONEncoder().encode(response) else { return 1 }
        output.write(data)
        return 0
    }

    static func respond(to request: Request, inspect: (Request) -> KeychainAccessPreflight.Inspection) -> Response {
        let witness = KeychainLockWitness()
        let inspection = KeychainLockWitness.$current.withValue(witness) { inspect(request) }
        return Response(inspection: inspection, observedLockedKeychain: witness.didObserveLockedKeychain)
    }

    /// Call only from an entry point that also handles `isRequested()`; any other executable would start a second
    /// full instance of itself.
    public static func enableForCurrentExecutable() {
        let url = KeychainCacheStore.runningExecutableURLForCacheAccess
        self.stateLock.withLock { self.enabledExecutableURL = url }
    }

    static func inspect(service: String, account: String?, requirePartition: Bool) -> KeychainAccessPreflight
        .Inspection?
    {
        // Security-61901.101.4 (macOS 26.4) frees the getAcl/getOwner Mach replies; newer systems need no child.
        let version = self.operatingSystemVersion
        guard version.majorVersion < 26 || (version.majorVersion == 26 && version.minorVersion < 4),
              let launcher = self.launcher() else { return nil }
        guard let parentHash = launcher.codeDirectoryHash else {
            self.logFallback("the running executable has no valid code-directory hash")
            return nil
        }
        let request = Request(service: service, account: account, requirePartition: requirePartition)
        guard let encoded = self.encodeRequest(request), let reply = launcher.send(encoded) else {
            self.logFallback("the subprocess returned no reply")
            return nil
        }
        // Do not repeat a potentially stalled Security request synchronously in the parent.
        guard case let .completed(output, codeDirectoryHash) = reply else { return .aclUninspectable }
        // An update can replace the file on disk while this process keeps running the previous image, and one
        // executable cannot authorize access on another's behalf.
        guard codeDirectoryHash == parentHash else {
            self.logFallback("the subprocess is not the running executable")
            return nil
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: output) else {
            self.logFallback("the subprocess returned no usable reply")
            return nil
        }
        if response.observedLockedKeychain {
            KeychainLockWitness.note(errSecInteractionNotAllowed)
        }
        return response.inspection
    }

    private static func launcher() -> Launcher? {
        #if DEBUG
        if let override = self.launcherOverrideForTesting { return override }
        #endif
        guard let executableURL = self.stateLock.withLock({ self.enabledExecutableURL }) else { return nil }
        return Launcher(
            send: { self.launch(executableURL: executableURL, encodedRequest: $0) },
            codeDirectoryHash: self.currentCodeDirectoryHash)
    }

    private static func logFallback(_ reason: String) {
        self.log.debug(
            "Keychain ACL inspection subprocess unavailable; inspecting in-process",
            metadata: ["reason": reason])
    }

    static func encodeRequest(_ request: Request) -> String? {
        (try? JSONEncoder().encode(request)).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    static func decodeRequest(_ encoded: String?) -> Request? {
        guard let encoded else { return nil }
        return try? JSONDecoder().decode(Request.self, from: Data(encoded.utf8))
    }

    private static func launch(executableURL: URL, encodedRequest: String) -> Reply? {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = []
        var environment = ProcessInfo.processInfo.environment
        environment[self.environmentKey] = encodedRequest
        process.environment = environment

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        // Read from the kernel while the child is alive; anything the child reports about itself could be forged.
        guard let codeDirectoryHash = self.codeDirectoryHash(pid: process.processIdentifier),
              codeDirectoryHash == self.currentCodeDirectoryHash
        else {
            _ = SubprocessRunner.terminateProcess(process, processGroup: nil)
            return nil
        }
        // The reply is far smaller than the pipe buffer, so the child never blocks waiting for a reader.
        guard exited.wait(timeout: .now() + self.timeout) == .success else {
            _ = SubprocessRunner.terminateProcess(process, processGroup: nil)
            return .timedOut
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return .completed(
            output: stdoutPipe.fileHandleForReading.readDataToEndOfFile(),
            codeDirectoryHash: codeDirectoryHash)
    }

    static let currentCodeDirectoryHash: String? = KeychainACLInspectionSubprocess.codeDirectoryHash(
        pid: ProcessInfo.processInfo.processIdentifier)

    private static let csOpsStatus: UInt32 = 0
    private static let csOpsCDHash: UInt32 = 5
    private static let csValid: UInt32 = 0x0000_0001

    static func codeDirectoryHash(pid: pid_t) -> String? {
        var flags: UInt32 = 0
        guard codexBarCSOps(pid, self.csOpsStatus, &flags, MemoryLayout<UInt32>.size) == 0,
              flags & self.csValid != 0
        else { return nil }

        var hash = [UInt8](repeating: 0, count: 20)
        guard codexBarCSOps(pid, self.csOpsCDHash, &hash, hash.count) == 0 else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}
#endif
