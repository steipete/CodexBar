import Foundation
import Testing
@testable import CodexBarCore

#if os(macOS)
import Darwin
import LocalAuthentication
import Security

struct KeychainNoUIQueryTests {
    private func resolveSecurityUIFailValue() -> String {
        let securityPath = "/System/Library/Frameworks/Security.framework/Security"
        guard let handle = dlopen(securityPath, RTLD_NOW) else {
            return "u_AuthUIF"
        }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, "kSecUseAuthenticationUIFail") else {
            return "u_AuthUIF"
        }
        let valuePointer = symbol.assumingMemoryBound(to: CFString?.self)
        return (valuePointer.pointee as String?) ?? "u_AuthUIF"
    }

    @Test
    func `apply sets non interactive context and UI fail policy`() {
        var query: [String: Any] = [:]

        KeychainNoUIQuery.apply(to: &query)

        let context = query[kSecUseAuthenticationContext as String] as? LAContext
        #expect(context != nil)
        #expect(context?.interactionNotAllowed == true)

        let uiPolicy = query[kSecUseAuthenticationUI as String] as? String
        #expect(uiPolicy == self.resolveSecurityUIFailValue())
        #expect(uiPolicy == (KeychainNoUIQuery.uiFailPolicyForTesting() as String))
        #expect(uiPolicy != "kSecUseAuthenticationUIFail")
    }

    @Test
    func `preflight query is strictly non interactive and does not request secret data`() {
        let query = KeychainAccessPreflight.makeGenericPasswordPreflightQuery(
            service: "test.service",
            account: "test.account")

        #expect(query[kSecReturnData as String] == nil)
        #expect(query[kSecReturnAttributes as String] as? Bool == true)
        #expect(query[kSecReturnRef as String] as? Bool == true)
        #expect((query[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true)
        #expect((query[kSecUseAuthenticationUI as String] as? String) == self.resolveSecurityUIFailValue())
    }

    @Test
    func `generic password preflight memo is scoped to one operation`() {
        var checkCount = 0

        KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
            checkCount += 1
            return .allowed
        } operation: {
            KeychainAccessPreflight.withMemoizedGenericPasswordChecks {
                _ = KeychainAccessPreflight.checkGenericPassword(service: "Chrome Safe Storage", account: "Chrome")
                _ = KeychainAccessPreflight.checkGenericPassword(service: "Chrome Safe Storage", account: "Chrome")
                _ = KeychainAccessPreflight.checkGenericPassword(service: "Chrome Safe Storage", account: "Canary")
            }
            _ = KeychainAccessPreflight.checkGenericPassword(service: "Chrome Safe Storage", account: "Chrome")
        }

        #expect(checkCount == 3)
    }

    @Test
    func `decrypt ACL requires successful code signature validation without a prompt selector`() {
        #expect(KeychainAccessPreflight.evaluateDecryptACL(
            trustedApplicationValidationStatuses: [errSecSuccess],
            promptSelector: []) == .allowed)
        #expect(KeychainAccessPreflight.evaluateDecryptACL(
            trustedApplicationValidationStatuses: [OSStatus(CSSMERR_CSP_VERIFY_FAILED)],
            promptSelector: []) == .rejected)
        #expect(KeychainAccessPreflight.evaluateDecryptACL(
            trustedApplicationValidationStatuses: [],
            promptSelector: []) == .rejected)
        #expect(KeychainAccessPreflight.evaluateDecryptACL(
            trustedApplicationValidationStatuses: nil,
            promptSelector: []) == .allowed)
        #expect(KeychainAccessPreflight.evaluateDecryptACL(
            trustedApplicationValidationStatuses: [errSecSuccess],
            promptSelector: .init(rawValue: 1)) == .rejected)
    }

    @Test
    func `validator errors remain indeterminate unless another trusted application matches`() {
        for status: OSStatus? in [nil, errSecInteractionNotAllowed, errSecNotAvailable, errSecParam] {
            #expect(KeychainAccessPreflight.evaluateDecryptACL(
                trustedApplicationValidationStatuses: [OSStatus(CSSMERR_CSP_VERIFY_FAILED), status],
                promptSelector: []) == .indeterminate)
            #expect(KeychainAccessPreflight.evaluateDecryptACL(
                trustedApplicationValidationStatuses: [status, errSecSuccess],
                promptSelector: []) == .allowed)
        }
    }

    @Test
    func `trusted application validation rejects a replacement binary at the same path`() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("codexbar-keychain-acl-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }

        let candidate = directory.appendingPathComponent("candidate")
        try fileManager.copyItem(atPath: CommandLine.arguments[0], toPath: candidate.path)

        let (createStatus, trustedApplication) = KeychainCacheStore.createTrustedApplication(path: candidate.path)
        #expect(createStatus == errSecSuccess)
        let application = try #require(trustedApplication)
        #expect(KeychainAccessPreflight.trustedApplication(
            application,
            validatesExecutableAt: candidate.path) == errSecSuccess)

        try fileManager.removeItem(at: candidate)
        try fileManager.copyItem(atPath: "/usr/bin/true", toPath: candidate.path)
        #expect(KeychainAccessPreflight.trustedApplication(
            application,
            validatesExecutableAt: candidate.path) == OSStatus(CSSMERR_CSP_VERIFY_FAILED))
    }

    @Test
    func `processes block every Security item operation before system access`() {
        guard ProcessInfo.processInfo.environment[KeychainTestSafety.allowAccessEnvironmentKey] != "1" else {
            return
        }

        #expect(KeychainTestSafety.shouldBlockRealKeychainAccess())

        let empty = [:] as CFDictionary
        var result: CFTypeRef?
        #expect(KeychainSecurity.copyMatching(empty, &result) == errSecInteractionNotAllowed)
        #expect(KeychainSecurity.update(empty, empty) == errSecInteractionNotAllowed)
        #expect(KeychainSecurity.add(empty, nil) == errSecInteractionNotAllowed)
        #expect(KeychainSecurity.delete(empty) == errSecInteractionNotAllowed)
    }

    @Test
    func `safety recognizes runner variants and explicit controls`() {
        #expect(KeychainTestSafety.shouldBlockRealKeychainAccess(
            processName: "swiftpm-testing-helper",
            environment: [:]))
        #expect(KeychainTestSafety.shouldBlockRealKeychainAccess(
            processName: "CodexBarPackageTests.xctest",
            environment: [:]))
        #expect(KeychainTestSafety.shouldBlockRealKeychainAccess(
            processName: "future-test-runner",
            environment: [KeychainTestSafety.suppressAccessEnvironmentKey: "1"]))
        #expect(KeychainTestSafety.shouldBlockRealKeychainAccess(
            processName: "CodexBar",
            environment: [:]) == false)
        #expect(KeychainTestSafety.shouldBlockRealKeychainAccess(
            processName: "swiftpm-testing-helper",
            environment: [KeychainTestSafety.allowAccessEnvironmentKey: "1"]) == false)

        #expect(KeychainTestSafety.shouldIsolateUserStateUnderTests(
            processName: "swiftpm-testing-helper",
            environment: [:]))
        #if DEBUG
        var isolated = ["CODEXBAR_TEST_SESSION_FILE_ISOLATION": "1"]
        #expect(KeychainTestSafety.shouldIsolateUserStateUnderTests(processName: "helper", environment: isolated))
        isolated[KeychainTestSafety.allowAccessEnvironmentKey] = "1"
        #expect(!KeychainTestSafety.resolveShouldBlockRealKeychainAccess(
            processName: "swiftpm-testing-helper",
            environment: isolated))
        #expect(KeychainTestSafety.shouldIsolateUserStateUnderTests(
            processName: "swiftpm-testing-helper",
            environment: isolated))
        #endif
        #expect(KeychainTestSafety.shouldIsolateUserStateUnderTests(
            processName: "CodexBar",
            environment: [KeychainAccessGate.disableAccessEnvironmentKey: "1"]) == false)
        #expect(KeychainTestSafety.shouldIsolateUserStateUnderTests(
            processName: "swiftpm-testing-helper",
            environment: [KeychainTestSafety.allowAccessEnvironmentKey: "1"]) == false)
    }

    @Test
    func `item operation policy distinguishes the user gate from test suppression`() {
        #expect(KeychainSecurity.itemOperationBlockReason(
            keychainAccessDisabled: true,
            testSafetyBlocked: false) == .keychainAccessDisabled)
        #expect(KeychainSecurity.itemOperationBlockReason(
            keychainAccessDisabled: false,
            testSafetyBlocked: true) == .testSafetySuppressed)
        #expect(KeychainSecurity.itemOperationBlockReason(
            keychainAccessDisabled: false,
            testSafetyBlocked: false) == nil)
    }
}
#endif
