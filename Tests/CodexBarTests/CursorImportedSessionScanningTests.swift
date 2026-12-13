import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct CursorImportedSessionScanningTests {
    private final class LockedArray<Element>: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Element] = []

        func append(_ value: Element) {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.values.append(value)
        }

        func snapshot() -> [Element] {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.values
        }
    }

    @Test
    func `resolved browser scan stops on non authentication data failure`() async {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let attempts = LockedArray<String>()
        let paginationError = CostUsageError.cursorPaginationIncomplete(expected: 10, received: 5)

        let error = await #expect(throws: CostUsageError.self) {
            _ = try await probe.scanResolvedBrowsers(
                [.chrome],
                importSessions: { _ in
                    [
                        Self.makeSessionInfo(sourceLabel: "Account A"),
                        Self.makeSessionInfo(sourceLabel: "Account B"),
                    ]
                },
                attemptFetch: { session in
                    attempts.append(session.sourceLabel)
                    if session.sourceLabel == "Account A" {
                        throw paginationError
                    }
                    return .succeeded("wrong account")
                })
        }

        guard case let .cursorPaginationIncomplete(expected, received) = error else {
            Issue.record("Expected the original pagination error")
            return
        }
        #expect(expected == 10)
        #expect(received == 5)
        #expect(attempts.snapshot() == ["Account A"])
    }

    @Test
    func `browser login candidates return every valid unique session without committing cache`() async throws {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let strictPersonal = Self.makeSessionInfo(sourceLabel: "Comet Default", cookieValue: "personal")
        let strictTeam = Self.makeSessionInfo(sourceLabel: "Comet Profile 1", cookieValue: "team")
        let duplicatePersonal = Self.makeSessionInfo(
            sourceLabel: "Comet Alternate Personal Label",
            cookieValue: "personal")
        let domainValid = Self.makeSessionInfo(
            sourceLabel: "Comet Profile 2 (domain cookies)",
            cookieValue: "domain")
        var importPhases: [String] = []
        let validatedHeaders = LockedArray<String>()
        let cacheOperations = KeychainCacheStore.OperationRecorder()

        let results = try await KeychainCacheStore.withOperationRecorderForTesting(cacheOperations) {
            try await probe.fetchBrowserLoginCandidates(
                browser: .comet,
                importSessions: { browser in
                    #expect(browser == .comet)
                    importPhases.append("strict")
                    return [strictPersonal, strictTeam]
                },
                importDomainSessions: { browser in
                    #expect(browser == .comet)
                    importPhases.append("domain")
                    return [duplicatePersonal, domainValid]
                },
                fetchSnapshot: { cookieHeader in
                    validatedHeaders.append(cookieHeader)
                    switch cookieHeader {
                    case strictPersonal.cookieHeader:
                        return Self.makeBrowserLoginSnapshot(
                            accountID: "personal-id",
                            email: "personal@example.com")
                    case strictTeam.cookieHeader:
                        return Self.makeBrowserLoginSnapshot(accountID: "team-id", email: "team@example.com")
                    case domainValid.cookieHeader:
                        return Self.makeBrowserLoginSnapshot(accountID: "domain-id", email: "domain@example.com")
                    default:
                        throw CursorStatusProbeError.parseFailed("unexpected test session")
                    }
                })
        }

        #expect(importPhases == ["strict", "domain"])
        #expect(results.map(\.sourceLabel) == [
            strictPersonal.sourceLabel,
            strictTeam.sourceLabel,
            domainValid.sourceLabel,
        ])
        #expect(results.map(\.snapshot.accountID) == ["personal-id", "team-id", "domain-id"])
        #expect(validatedHeaders.snapshot() == [
            strictPersonal.cookieHeader,
            strictTeam.cookieHeader,
            domainValid.cookieHeader,
        ])
        #expect(cacheOperations.operations.isEmpty)
    }

    @Test
    func `browser login candidates keep valid results when another profile has a transient failure`() async throws {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let valid = Self.makeSessionInfo(sourceLabel: "Comet Default", cookieValue: "valid")
        let transient = Self.makeSessionInfo(sourceLabel: "Comet Profile 1", cookieValue: "transient")
        let authRejected = Self.makeSessionInfo(sourceLabel: "Comet Profile 2", cookieValue: "auth-rejected")

        let results = try await probe.fetchBrowserLoginCandidates(
            browser: .comet,
            importSessions: { _ in [valid, transient] },
            importDomainSessions: { _ in [authRejected] },
            fetchSnapshot: { cookieHeader in
                switch cookieHeader {
                case valid.cookieHeader:
                    Self.makeBrowserLoginSnapshot(accountID: "valid-id", email: "valid@example.com")
                case transient.cookieHeader:
                    throw CursorStatusProbeError.networkError("transient failure")
                case authRejected.cookieHeader:
                    throw CursorStatusProbeError.notLoggedIn
                default:
                    throw CursorStatusProbeError.parseFailed("unexpected test session")
                }
            })

        #expect(results.map(\.snapshot.accountID) == ["valid-id"])
    }

    @Test
    func `browser login candidates return earlier result when later profile reaches deadline`() async throws {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let valid = Self.makeSessionInfo(sourceLabel: "Comet Default", cookieValue: "valid")
        let slow = Self.makeSessionInfo(sourceLabel: "Comet Profile 1", cookieValue: "slow")
        let validatedHeaders = LockedArray<String>()

        let results = try await probe.fetchBrowserLoginCandidates(
            browser: .comet,
            importSessions: { _ in [valid, slow] },
            importDomainSessions: { _ in [] },
            fetchSnapshot: { cookieHeader in
                validatedHeaders.append(cookieHeader)
                if cookieHeader == slow.cookieHeader {
                    try await Task.sleep(nanoseconds: 200_000_000)
                    return Self.makeBrowserLoginSnapshot(accountID: "slow-id", email: "slow@example.com")
                }
                return Self.makeBrowserLoginSnapshot(
                    accountID: "valid-id",
                    email: "valid@example.com")
            },
            deadline: Date().addingTimeInterval(0.1))

        #expect(results.map(\.snapshot.accountID) == ["valid-id"])
        #expect(validatedHeaders.snapshot() == [valid.cookieHeader, slow.cookieHeader])
    }

    @Test
    func `browser login candidates skip identity-less success when another profile is valid`() async throws {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let incomplete = Self.makeSessionInfo(sourceLabel: "Comet Default", cookieValue: "incomplete")
        let valid = Self.makeSessionInfo(sourceLabel: "Comet Profile 1", cookieValue: "valid")

        let results = try await probe.fetchBrowserLoginCandidates(
            browser: .comet,
            importSessions: { _ in [incomplete, valid] },
            importDomainSessions: { _ in [] },
            fetchSnapshot: { cookieHeader in
                switch cookieHeader {
                case incomplete.cookieHeader:
                    Self.makeBrowserLoginSnapshot(accountID: "  ", email: "\n")
                case valid.cookieHeader:
                    Self.makeBrowserLoginSnapshot(accountID: "valid-id", email: "valid@example.com")
                default:
                    throw CursorStatusProbeError.parseFailed("unexpected test session")
                }
            })

        #expect(results.map(\.snapshot.accountID) == ["valid-id"])
    }

    @Test
    func `browser login candidate deadline fails closed before validating later profiles`() async {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let first = Self.makeSessionInfo(sourceLabel: "Comet Default", cookieValue: "first")
        let second = Self.makeSessionInfo(sourceLabel: "Comet Profile 1", cookieValue: "second")
        let validatedHeaders = LockedArray<String>()

        do {
            _ = try await probe.fetchBrowserLoginCandidates(
                browser: .comet,
                importSessions: { _ in [first, second] },
                importDomainSessions: { _ in [] },
                fetchSnapshot: { cookieHeader in
                    validatedHeaders.append(cookieHeader)
                    try await Task.sleep(nanoseconds: 20_000_000)
                    return Self.makeBrowserLoginSnapshot(
                        accountID: "first-id",
                        email: "first@example.com")
                },
                deadline: Date().addingTimeInterval(0.01))
            Issue.record("Expected browser candidate validation to time out")
        } catch let error as CursorStatusProbeError {
            guard case let .networkError(message) = error else {
                Issue.record("Expected deadline network error, got \(error)")
                return
            }
            #expect(message.contains("Timed out"))
        } catch {
            Issue.record("Expected Cursor deadline error, got \(error)")
        }

        #expect(validatedHeaders.snapshot() == [first.cookieHeader])
    }

    @Test
    func `resolved session accepts result when the same credential is cached concurrently`() async throws {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let session = Self.makeSessionInfo(sourceLabel: "Background", cookieValue: "background")
        let service = "cursor-login-same-credential-race-\(UUID().uuidString)"
        let legacyBase = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        try await KeychainCacheStore.withServiceOverrideForTesting(service) {
            try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(legacyBase) {
                KeychainCacheStore.setTestStoreForTesting(true)
                defer { KeychainCacheStore.setTestStoreForTesting(false) }

                let observation = CookieHeaderCache.observeForConditionalMutation(provider: .cursor)
                let outcome = try await probe.resolveImportedSession(
                    session,
                    perform: { cookieHeader, _ in
                        #expect(CookieHeaderCache.storeResult(
                            provider: .cursor,
                            cookieHeader: cookieHeader,
                            sourceLabel: "Interactive login"))
                        return cookieHeader
                    },
                    log: { _ in },
                    cacheObservation: observation)

                guard case let .succeeded(cookieHeader) = outcome else {
                    Issue.record("Expected the matching concurrent credential result")
                    return
                }
                #expect(cookieHeader == session.cookieHeader)
                #expect(CookieHeaderCache.load(provider: .cursor)?.cookieHeader == session.cookieHeader)
            }
        }
    }

    @Test
    func `resolved session retries a different credential cached concurrently`() async throws {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let session = Self.makeSessionInfo(sourceLabel: "Background", cookieValue: "background")
        let replacement = "fixtureSession=replacement"
        let attempts = LockedArray<String>()
        let service = "cursor-login-replacement-race-\(UUID().uuidString)"
        let legacyBase = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        try await KeychainCacheStore.withServiceOverrideForTesting(service) {
            try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(legacyBase) {
                KeychainCacheStore.setTestStoreForTesting(true)
                defer { KeychainCacheStore.setTestStoreForTesting(false) }

                let observation = CookieHeaderCache.observeForConditionalMutation(provider: .cursor)
                let outcome = try await probe.resolveImportedSession(
                    session,
                    perform: { cookieHeader, _ in
                        attempts.append(cookieHeader)
                        if cookieHeader == session.cookieHeader {
                            #expect(CookieHeaderCache.storeResult(
                                provider: .cursor,
                                cookieHeader: replacement,
                                sourceLabel: "Interactive login"))
                        }
                        return cookieHeader
                    },
                    log: { _ in },
                    cacheObservation: observation)

                guard case let .succeeded(cookieHeader) = outcome else {
                    Issue.record("Expected the replacement credential result")
                    return
                }
                #expect(cookieHeader == replacement)
                #expect(attempts.snapshot() == [session.cookieHeader, replacement])
                #expect(CookieHeaderCache.load(provider: .cursor)?.cookieHeader == replacement)
            }
        }
    }

    @Test
    func `resolved session keeps successful result while Keychain is temporarily unavailable`() async throws {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let session = Self.makeSessionInfo(sourceLabel: "Background", cookieValue: "background")
        let service = "cursor-keychain-unavailable-\(UUID().uuidString)"
        let legacyBase = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        try await KeychainCacheStore.withServiceOverrideForTesting(service) {
            try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(legacyBase) {
                KeychainCacheStore.setTestStoreForTesting(true)
                defer { KeychainCacheStore.setTestStoreForTesting(false) }

                let outcome = try await KeychainCacheStore.withLoadFailureStatusOverrideForTesting(
                    errSecInteractionNotAllowed)
                {
                    let observation = CookieHeaderCache.observeForConditionalMutation(provider: .cursor)
                    return try await probe.resolveImportedSession(
                        session,
                        perform: { cookieHeader, _ in cookieHeader },
                        log: { _ in },
                        cacheObservation: observation)
                }

                guard case let .succeeded(cookieHeader) = outcome else {
                    Issue.record("Expected the successful result to remain usable")
                    return
                }
                #expect(cookieHeader == session.cookieHeader)
            }
        }
    }

    @Test
    func `browser login preserves the first non auth failure after exhausting candidates`() async {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection(cacheTTL: 0))
        let first = Self.makeSessionInfo(sourceLabel: "First")
        let rejected = Self.makeSessionInfo(sourceLabel: "Rejected")
        let last = Self.makeSessionInfo(sourceLabel: "Last")
        let error = await #expect(throws: CursorStatusProbeError.self) {
            try await probe.fetchBrowserLoginCandidates(
                browser: .chrome,
                importSessions: { _ in [first, rejected, last] },
                importDomainSessions: { _ in [] },
                fetchSnapshot: { header in
                    switch header {
                    case first.cookieHeader: throw CursorStatusProbeError.networkError("HTTP 500")
                    case rejected.cookieHeader: throw CursorStatusProbeError.notLoggedIn
                    default: throw CursorStatusProbeError.parseFailed("bad payload")
                    }
                })
        }
        guard case let .networkError(message) = error else {
            Issue.record("Expected the first network failure")
            return
        }
        #expect(message == "HTTP 500")
    }

    private static func makeSessionInfo(
        sourceLabel: String,
        cookieValue: String? = nil) -> CursorCookieImporter.SessionInfo
    {
        let cookieProps: [HTTPCookiePropertyKey: Any] = [
            .name: "WorkosCursorSessionToken",
            .value: cookieValue ?? sourceLabel.lowercased(),
            .domain: "cursor.com",
            .path: "/",
            .secure: true,
        ]

        let cookie = HTTPCookie(properties: cookieProps)!
        return CursorCookieImporter.SessionInfo(cookies: [cookie], sourceLabel: sourceLabel)
    }

    private static func makeBrowserLoginSnapshot(
        accountID: String?,
        email: String?) -> CursorStatusSnapshot
    {
        CursorStatusSnapshot(
            planPercentUsed: 12,
            planUsedUSD: 1,
            planLimitUSD: 20,
            onDemandUsedUSD: 0,
            onDemandLimitUSD: nil,
            teamOnDemandUsedUSD: nil,
            teamOnDemandLimitUSD: nil,
            billingCycleEnd: nil,
            membershipType: "pro",
            accountEmail: email,
            accountID: accountID,
            accountName: nil,
            rawJSON: nil)
    }
}
