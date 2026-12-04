import Foundation
import Testing
@testable import CodexBarCore

#if os(macOS)
import Security

struct KeychainACLInspectionSubprocessTests {
    private typealias Subprocess = KeychainACLInspectionSubprocess

    private static let parentHash = String(repeating: "ab", count: 20)
    private static let otherHash = String(repeating: "cd", count: 20)

    private typealias Requests = LockIsolated<[String]>

    private static func decoded(_ requests: Requests) -> [Subprocess.Request] {
        requests.value.compactMap(Subprocess.decodeRequest)
    }

    private func reply(
        _ inspection: KeychainAccessPreflight.Inspection,
        hash: String? = KeychainACLInspectionSubprocessTests.parentHash,
        observedLockedKeychain: Bool = false) -> Subprocess.Reply?
    {
        let response = Subprocess.Response(inspection: inspection, observedLockedKeychain: observedLockedKeychain)
        return (try? JSONEncoder().encode(response)).map { Subprocess.Reply(output: $0, codeDirectoryHash: hash) }
    }

    private func reply(output: Data) -> Subprocess.Reply {
        Subprocess.Reply(output: output, codeDirectoryHash: Self.parentHash)
    }

    private func inspect(
        parentHash: String? = KeychainACLInspectionSubprocessTests.parentHash,
        requests: Requests = Requests([]),
        reply: Subprocess.Reply?) -> KeychainAccessPreflight.Inspection?
    {
        let override = Subprocess.Launcher(
            send: { request in
                requests.setValue(requests.value + [request])
                return reply
            },
            codeDirectoryHash: parentHash)
        return Subprocess.$launcherOverrideForTesting.withValue(override) {
            Subprocess.inspect(service: "test-service", account: "test-account", requirePartition: true)
        }
    }

    @Test
    func `request survives the environment encoding`() {
        let request = Subprocess.Request(service: "Chrome Safe Storage", account: "Chrome", requirePartition: true)
        #expect(Subprocess.decodeRequest(Subprocess.encodeRequest(request)) == request)
        #expect(Subprocess.decodeRequest("not json") == nil)
        #expect(Subprocess.decodeRequest("{}") == nil)
        #expect(Subprocess.decodeRequest(nil) == nil)
    }

    @Test(arguments: [
        KeychainAccessPreflight.Inspection.allowed,
        .rejected,
        .aclUninspectable,
        .notFound,
        .interactionNotAllowed,
        .failure(-25293),
    ])
    func `reply from the same executable is used and carries the request`(
        _ inspection: KeychainAccessPreflight.Inspection)
    {
        let requests = Requests([])
        let result = self.inspect(requests: requests, reply: self.reply(inspection))

        #expect(result == inspection)
        #expect(Self.decoded(requests) == [
            Subprocess.Request(service: "test-service", account: "test-account", requirePartition: true),
        ])
    }

    @Test
    func `reply from a different executable is discarded`() {
        #expect(self.inspect(reply: self.reply(.allowed, hash: Self.otherHash)) == nil)
        #expect(self.inspect(reply: self.reply(.allowed, hash: nil)) == nil)
    }

    @Test
    func `subprocess is not started when the running executable has no valid code identity`() {
        let requests = Requests([])
        let result = self.inspect(parentHash: nil, requests: requests, reply: self.reply(.allowed, hash: nil))

        #expect(result == nil)
        #expect(requests.value.isEmpty)
    }

    @Test
    func `missing or malformed reply falls back`() {
        #expect(self.inspect(reply: nil) == nil)
        #expect(self.inspect(reply: self.reply(output: Data())) == nil)
        #expect(self.inspect(reply: self.reply(output: Data("allowed".utf8))) == nil)
    }

    @Test
    func `executable that did not opt in inspects in process`() {
        #expect(Subprocess.inspect(service: "test-service", account: nil, requirePartition: false) == nil)
    }

    @Test
    func `locked keychain seen by the subprocess reaches the caller's witness`() {
        let witness = KeychainLockWitness()
        let result = KeychainLockWitness.$current.withValue(witness) {
            self.inspect(reply: self.reply(.interactionNotAllowed, observedLockedKeychain: true))
        }

        #expect(result == .interactionNotAllowed)
        #expect(witness.didObserveLockedKeychain)

        let untouched = KeychainLockWitness()
        _ = KeychainLockWitness.$current.withValue(untouched) {
            self.inspect(reply: self.reply(.allowed))
        }
        #expect(!untouched.didObserveLockedKeychain)
    }

    @Test
    func `response records the inspection and the lock observation`() {
        let request = Subprocess.Request(service: "test-service", account: nil, requirePartition: false)
        let locked = Subprocess.respond(to: request) { received in
            #expect(received == request)
            KeychainLockWitness.note(errSecInteractionNotAllowed)
            return .interactionNotAllowed
        }
        #expect(locked == Subprocess.Response(inspection: .interactionNotAllowed, observedLockedKeychain: true))

        let allowed = Subprocess.respond(to: request) { _ in .allowed }
        #expect(allowed == Subprocess.Response(inspection: .allowed, observedLockedKeychain: false))
    }

    @Test
    func `run rejects a malformed request without writing a reply`() throws {
        let pipe = Pipe()
        let code = Subprocess.run(
            environment: [Subprocess.environmentKey: "not json"],
            output: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()

        #expect(code == 1)
        #expect(pipe.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }

    @Test
    func `run writes one decodable reply`() throws {
        // Test processes never reach the real Keychain: the shared Security entry point fails closed.
        let request = Subprocess.Request(service: "test-service", account: nil, requirePartition: false)
        let encoded = try #require(Subprocess.encodeRequest(request))
        let pipe = Pipe()
        let code = KeychainAccessGate.withTaskOverrideForTesting(false) {
            Subprocess.run(environment: [Subprocess.environmentKey: encoded], output: pipe.fileHandleForWriting)
        }
        try pipe.fileHandleForWriting.close()

        #expect(code == 0)
        let response = try JSONDecoder().decode(
            Subprocess.Response.self,
            from: pipe.fileHandleForReading.readDataToEndOfFile())
        #expect(response.inspection == .interactionNotAllowed)
        // A blocked operation is not evidence of a locked keychain.
        #expect(!response.observedLockedKeychain)
    }

    @Test
    func `run declines while Keychain access is disabled in the subprocess`() throws {
        let request = Subprocess.Request(service: "test-service", account: nil, requirePartition: false)
        let encoded = try #require(Subprocess.encodeRequest(request))
        let pipe = Pipe()
        let code = KeychainAccessGate.withTaskOverrideForTesting(true) {
            Subprocess.run(environment: [Subprocess.environmentKey: encoded], output: pipe.fileHandleForWriting)
        }
        try pipe.fileHandleForWriting.close()

        #expect(code == 1)
        #expect(pipe.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }

    @Test
    func `code identity is a stable code directory hash when the process has one`() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let hash = Subprocess.codeDirectoryHash(pid: pid)

        #expect(hash == Subprocess.codeDirectoryHash(pid: pid))
        if let hash {
            #expect(hash.count == 40)
            let isHex = hash.allSatisfy(\.isHexDigit)
            #expect(isHex)
        }
    }

    @Test(arguments: [
        (KeychainAccessPreflight.Inspection.allowed, KeychainAccessPreflight.Outcome.allowed),
        (.rejected, .interactionRequired),
        (.notFound, .notFound),
        (.failure(-25293), .failure(-25293)),
    ])
    func `preflight uses the subprocess inspection`(
        _ inspection: KeychainAccessPreflight.Inspection,
        _ expected: KeychainAccessPreflight.Outcome)
    {
        let requests = Requests([])
        let reply = self.reply(inspection)
        let override = Subprocess.Launcher(
            send: { request in
                requests.setValue(requests.value + [request])
                return reply
            },
            codeDirectoryHash: Self.parentHash)
        let outcome = KeychainAccessGate.withTaskOverrideForTesting(false) {
            Subprocess.$launcherOverrideForTesting.withValue(override) {
                KeychainAccessPreflight.checkGenericPassword(
                    service: "test-service",
                    account: "test-account",
                    requirePartition: true)
            }
        }

        #expect(outcome == expected)
        #expect(Self.decoded(requests) == [
            Subprocess.Request(service: "test-service", account: "test-account", requirePartition: true),
        ])
    }

    @Test
    func `preflight does not start the subprocess while Keychain access is disabled`() {
        let requests = Requests([])
        let reply = self.reply(.allowed)
        let override = Subprocess.Launcher(
            send: { request in
                requests.setValue(requests.value + [request])
                return reply
            },
            codeDirectoryHash: Self.parentHash)
        let outcome = KeychainAccessGate.withTaskOverrideForTesting(true) {
            Subprocess.$launcherOverrideForTesting.withValue(override) {
                KeychainAccessPreflight.checkGenericPassword(service: "test-service", account: nil)
            }
        }

        #expect(outcome == .notFound)
        #expect(requests.value.isEmpty)
    }
}
#endif
