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
        return (try? JSONEncoder().encode(response)).map { .completed(output: $0, codeDirectoryHash: hash) }
    }

    private func reply(output: Data) -> Subprocess.Reply {
        .completed(output: output, codeDirectoryHash: Self.parentHash)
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
            Subprocess.$operatingSystemVersion.withValue(.init(majorVersion: 15, minorVersion: 7, patchVersion: 9)) {
                Subprocess.inspect(service: "test-service", account: "test-account", requirePartition: true)
            }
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
        Subprocess.$operatingSystemVersion.withValue(.init(majorVersion: 15, minorVersion: 7, patchVersion: 9)) {
            #expect(Subprocess.inspect(service: "test-service", account: nil, requirePartition: false) == nil)
        }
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
        let code = KeychainAccessGate.withTaskOverrideForTesting(false) {
            Subprocess.run(
                environment: [Subprocess.environmentKey: "not json"],
                output: pipe.fileHandleForWriting)
            { _ in
                Issue.record("Malformed requests must not inspect Keychain metadata.")
                return .allowed
            }
        }
        try pipe.fileHandleForWriting.close()

        #expect(code == 1)
        #expect(pipe.fileHandleForReading.readDataToEndOfFile().isEmpty)
    }

    @Test
    func `run writes one decodable reply`() throws {
        let request = Subprocess.Request(service: "test-service", account: nil, requirePartition: false)
        let encoded = try #require(Subprocess.encodeRequest(request))
        let pipe = Pipe()
        let code = KeychainAccessGate.withTaskOverrideForTesting(false) {
            Subprocess.run(environment: [Subprocess.environmentKey: encoded], output: pipe.fileHandleForWriting) {
                #expect($0 == request)
                return .allowed
            }
        }
        try pipe.fileHandleForWriting.close()

        #expect(code == 0)
        let response = try JSONDecoder().decode(
            Subprocess.Response.self,
            from: pipe.fileHandleForReading.readDataToEndOfFile())
        #expect(response.inspection == .allowed)
        #expect(!response.observedLockedKeychain)
    }

    @Test
    func `run declines while Keychain access is disabled in the subprocess`() throws {
        let request = Subprocess.Request(service: "test-service", account: nil, requirePartition: false)
        let encoded = try #require(Subprocess.encodeRequest(request))
        let pipe = Pipe()
        let code = KeychainAccessGate.withTaskOverrideForTesting(true) {
            Subprocess.run(environment: [Subprocess.environmentKey: encoded], output: pipe.fileHandleForWriting) { _ in
                Issue.record("Disabled Keychain access must not inspect metadata.")
                return .allowed
            }
        }
        try pipe.fileHandleForWriting.close()

        #expect(code == 1)
        #expect(pipe.fileHandleForReading.readDataToEndOfFile().isEmpty)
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
                Subprocess.$operatingSystemVersion.withValue(.init(
                    majorVersion: 15,
                    minorVersion: 7,
                    patchVersion: 9))
                {
                    KeychainAccessPreflight.checkGenericPassword(
                        service: "test-service",
                        account: "test-account",
                        requirePartition: true)
                }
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

    @Test(arguments: [(15, 7, 9, true), (26, 3, 9, true), (26, 4, 0, false), (27, 0, 0, false)])
    func `only affected macOS versions launch children across refresh operations`(
        _ major: Int, _ minor: Int, _ patch: Int, _ affected: Bool)
    {
        let requests = Requests([])
        let localInspections = LockIsolated(0)
        let reply = self.reply(.allowed)
        let rejection = self.reply(.rejected)
        let launcher = Subprocess.Launcher(send: { request in
            requests.setValue(requests.value + [request])
            return requests.value.count < 10 ? reply : rejection
        }, codeDirectoryHash: Self.parentHash)
        let version = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
        let inspect: @Sendable (String, String?, Bool) -> KeychainAccessPreflight
            .Inspection = { service, account, partition in
                #expect(service == "test-service" && account == "test-account" && partition)
                localInspections.setValue(localInspections.value + 1)
                return localInspections.value < 10 ? .allowed : .rejected
            }
        KeychainAccessGate.withTaskOverrideForTesting(false) {
            Subprocess.$operatingSystemVersion.withValue(version) {
                Subprocess.$launcherOverrideForTesting.withValue(launcher) {
                    KeychainAccessPreflight.$inspectionOverrideForTesting.withValue(inspect) {
                        for refresh in 0..<10 {
                            let expected: KeychainAccessPreflight
                                .Outcome = refresh < 9 ? .allowed : .interactionRequired
                            KeychainAccessPreflight.withMemoizedGenericPasswordChecks {
                                for _ in 0..<12 {
                                    #expect(KeychainAccessPreflight.checkGenericPassword(
                                        service: "test-service", account: "test-account", requirePartition: true) ==
                                        expected)
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(requests.value.count == (affected ? 10 : 0))
        #expect(localInspections.value == (affected ? 0 : 10))
    }

    @Test(arguments: [false, true])
    func `failed launches fall back but inspection timeouts remain inconclusive`(_ timedOut: Bool) {
        let requests = Requests([])
        let inspections = LockIsolated(0)
        let launcher = Subprocess.Launcher(send: { request in
            requests.setValue(requests.value + [request])
            return timedOut ? .timedOut : nil
        }, codeDirectoryHash: Self.parentHash)
        let inspect: @Sendable (String, String?, Bool) -> KeychainAccessPreflight.Inspection = { _, _, _ in
            inspections.setValue(inspections.value + 1)
            return .rejected
        }
        let outcome = KeychainAccessGate.withTaskOverrideForTesting(false) {
            Subprocess.$operatingSystemVersion.withValue(.init(majorVersion: 15, minorVersion: 7, patchVersion: 9)) {
                Subprocess.$launcherOverrideForTesting.withValue(launcher) {
                    KeychainAccessPreflight.$inspectionOverrideForTesting.withValue(inspect) {
                        KeychainAccessPreflight.checkGenericPassword(service: "test-service", account: nil)
                    }
                }
            }
        }
        #expect(outcome == (timedOut ? .temporarilyUnavailable : .interactionRequired))
        #expect(requests.value.count == (timedOut ? 3 : 1))
        #expect(inspections.value == (timedOut ? 0 : 1))
    }
}
#endif
