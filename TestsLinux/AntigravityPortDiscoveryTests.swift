import Foundation
import Testing
@testable import CodexBarCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct AntigravityPortDiscoveryTests {
    @Test(arguments: [Outcome.namespaceWarning, .emptyFailure, .emptySuccess, .failure])
    func `failed or empty lsof recovers only process owned proc listeners`(outcome: Outcome) async throws {
        let fixture = try Fixture(outcome: outcome)
        defer { fixture.remove() }
        #expect(try await fixture.ports() == [8080])
    }

    @Test
    func `missing lsof executable recovers through proc`() async throws {
        let fixture = try Fixture(outcome: .missing)
        defer { fixture.remove() }
        #expect(try await fixture.ports() == [8080])
    }

    @Test
    func `CLI readiness retries namespace warnings until the proc listener appears`() async throws {
        let fixture = try Fixture(outcome: .namespaceWarning)
        defer { fixture.remove() }
        let socketLink = fixture.root.appendingPathComponent("42/fd/7")
        try FileManager.default.removeItem(at: socketLink)
        let attempts = DiscoveryAttempts()
        let snapshot = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
            pid: 42,
            deadline: Date(timeIntervalSince1970: 15),
            dependencies: AntigravityCLIHTTPSFetchStrategy.SnapshotWaitDependencies(
                pollIntervalNanoseconds: 0,
                listeningPorts: { _, timeout in
                    if attempts.next() == 2 {
                        try FileManager.default.createSymbolicLink(
                            atPath: socketLink.path, withDestinationPath: "socket:[111111]")
                    }
                    return try await fixture.ports(timeout: timeout)
                },
                drainOutput: { Data() },
                fetchSnapshot: { ports in
                    #expect(ports == [8080])
                    return AntigravityStatusSnapshot(
                        modelQuotas: [AntigravityModelQuota(
                            label: "Gemini Pro", modelId: "gemini-pro", remainingFraction: 0.5,
                            resetTime: nil, resetDescription: nil)],
                        accountEmail: "fixture@example.com", accountPlan: "Pro", source: .local)
                },
                now: { Date(timeIntervalSince1970: Double(attempts.count)) }))
        #expect(snapshot.accountEmail == "fixture@example.com")
        #expect(attempts.count == 2)
    }

    @Test
    func `successful lsof retains precedence over proc`() async throws {
        let fixture = try Fixture(outcome: .success)
        defer { fixture.remove() }
        #expect(try await fixture.ports() == [4242])
    }

    @Test
    func `failed proc fallback preserves lsof diagnostic`() async throws {
        let fixture = try Fixture(outcome: .namespaceWarning)
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("42/fd/7"))
        do {
            _ = try await fixture.ports()
            Issue.record("Expected original lsof failure when neither source has a listener")
        } catch let error as AntigravityPortDiscoveryPendingError {
            guard case let SubprocessRunnerError.nonZeroExit(code, stderr) = error.underlyingError else {
                Issue.record("Expected the original lsof diagnostic")
                return
            }
            #expect(code == 1)
            #expect(stderr == "namespace warning\n")
            #expect(error.localizedDescription == error.underlyingError.localizedDescription)
        }
    }

    @Test
    func `absent lsof and empty proc retains no ports error`() async throws {
        let fixture = try Fixture(outcome: .emptySuccess)
        defer { fixture.remove() }
        await #expect(throws: AntigravityStatusProbeError.portDetectionFailed("no listening ports found")) {
            try await AntigravityStatusProbe.linuxListeningPorts(
                pid: 999,
                timeout: 5,
                lsof: nil,
                procRoot: fixture.root.path)
        }
    }

    @Test(arguments: [Outcome.emptySuccess, .emptyFailure])
    func `ordinary empty discovery retains the existing no ports classification`(outcome: Outcome) async throws {
        let fixture = try Fixture(outcome: outcome)
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("42/fd/7"))
        await #expect(throws: AntigravityStatusProbeError.portDetectionFailed("no listening ports found")) {
            try await fixture.ports()
        }
    }

    @Test
    func `cancelled discovery cannot recover through proc`() async throws {
        let fixture = try Fixture(outcome: .emptyFailure)
        defer { fixture.remove() }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AntigravityStatusProbe.linuxListeningPorts(
                pid: 42,
                timeout: 5,
                lsof: nil,
                procRoot: fixture.root.path)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test(arguments: [Outcome.timeout, .outputLimit])
    func `lsof resource limits cannot recover through proc`(outcome: Outcome) async throws {
        let fixture = try Fixture(outcome: outcome)
        defer { fixture.remove() }
        do {
            _ = try await fixture.ports(timeout: 0.1)
            Issue.record("Expected lsof deadline to remain authoritative")
        } catch let SubprocessRunnerError.timedOut(label) {
            #expect(outcome == .timeout)
            #expect(label == "antigravity-lsof")
        } catch let SubprocessRunnerError.outputTooLarge(label) {
            #expect(outcome == .outputLimit)
            #expect(label == "antigravity-lsof")
        }
    }

    #if canImport(Glibc) || canImport(Musl)
    @Test
    func `Linux proc recovers a real listener after lsof namespace warnings`() async throws {
        let fixture = try Fixture(outcome: .namespaceWarning)
        defer { fixture.remove() }
        #if canImport(Glibc)
        let streamType = Int32(SOCK_STREAM.rawValue)
        #else
        let streamType = SOCK_STREAM
        #endif
        let descriptor = socket(AF_INET, streamType, 0)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(descriptor, 1) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard named == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let ports = try await fixture.ports(pid: Int(getpid()), procRoot: "/proc")
        #expect(ports.contains(Int(UInt16(bigEndian: address.sin_port))))
    }
    #endif

    private final class DiscoveryAttempts: @unchecked Sendable {
        private let lock = NSLock()
        private var attempts = 0

        var count: Int {
            self.lock.withLock { self.attempts }
        }

        func next() -> Int {
            self.lock.withLock {
                self.attempts += 1
                return self.attempts
            }
        }
    }

    enum Outcome: Sendable {
        case namespaceWarning, emptyFailure, emptySuccess, failure, success, missing, timeout, outputLimit
    }

    private struct Fixture: Sendable {
        let root: URL
        let outcome: Outcome

        init(outcome: Outcome) throws {
            self.outcome = outcome
            self.root = FileManager.default.temporaryDirectory
                .appendingPathComponent("codexbar-port-discovery-\(UUID().uuidString)")
            let files = FileManager.default
            try files.createDirectory(at: self.root.appendingPathComponent("42/fd"), withIntermediateDirectories: true)
            try files.createDirectory(at: self.root.appendingPathComponent("42/net"), withIntermediateDirectories: true)
            try files.createSymbolicLink(
                atPath: self.root.appendingPathComponent("42/fd/7").path,
                withDestinationPath: "socket:[111111]")
            let table = """
            sl local_address rem_address st tx_queue rx_queue tr tm->when retrnsmt uid timeout inode
            0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000 1000 0 111111
            1: 0100007F:C000 00000000:0000 0A 00000000:00000000 00:00000000 00000000 1000 0 999999
            """
            try Data(table.utf8).write(to: self.root.appendingPathComponent("42/net/tcp"))
        }

        func ports(pid: Int = 42, timeout: TimeInterval = 5, procRoot: String? = nil) async throws -> [Int] {
            try await AntigravityStatusProbe.linuxListeningPorts(
                pid: pid, timeout: timeout, lsof: "/fixture/lsof", procRoot: procRoot ?? self.root.path,
                run: { binary, arguments, budget in
                    #expect(binary == "/fixture/lsof")
                    #expect(arguments == ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", String(pid)])
                    #expect(budget == timeout)
                    // Yield work rather than consume a real subprocess deadline on a loaded runner.
                    for _ in 0..<100 {
                        await Task.yield()
                    }
                    switch self.outcome {
                    case .success: return SubprocessResult(
                            stdout: "agy 42 user TCP 127.0.0.1:4242 (LISTEN)\n",
                            stderr: "")
                    case .emptySuccess: return SubprocessResult(stdout: "", stderr: "")
                    case .emptyFailure: throw SubprocessRunnerError.nonZeroExit(code: 1, stderr: "")
                    case .namespaceWarning:
                        throw SubprocessRunnerError.nonZeroExit(code: 1, stderr: "namespace warning\n")
                    case .missing: throw SubprocessRunnerError.binaryNotFound(binary)
                    case .timeout: throw SubprocessRunnerError.timedOut("antigravity-lsof")
                    case .outputLimit: throw SubprocessRunnerError.outputTooLarge("antigravity-lsof")
                    case .failure: throw SubprocessRunnerError.nonZeroExit(code: 2, stderr: "lsof: failed\n")
                    }
                })
        }

        func remove() {
            try? FileManager.default.removeItem(at: self.root)
        }
    }
}
