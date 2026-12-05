import Foundation
import Testing
import WidgetKit
@testable import CodexBar
@testable import CodexBarCore
@testable import CodexBarWidget
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct AntigravityAccountIdentityTests {
    private static func makeIDToken(payload: [String: Any]) throws -> String {
        let headerData = try JSONSerialization.data(withJSONObject: ["alg": "none", "typ": "JWT"])
        let payloadData = try JSONSerialization.data(withJSONObject: payload)
        func base64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return "\(base64URL(headerData)).\(base64URL(payloadData)).sig"
    }

    @Test
    func `oauth credentials extract subject claim and derive deterministic verified owner ID`() throws {
        let token = try Self.makeIDToken(payload: [
            "sub": "109876543210987654321",
            "email": "User@Example.COM",
        ])
        let creds = AntigravityOAuthCredentials(
            accessToken: "access",
            refreshToken: "refresh",
            expiryDate: Date().addingTimeInterval(3600),
            idToken: token,
            email: "fallback@example.com")

        #expect(creds.resolvedAccountSubject == "109876543210987654321")
        #expect(creds.resolvedAccountEmail == "User@Example.COM")

        let ownerFromSubAndEmail = AntigravityVerifiedAccountOwner.ownerID(
            subject: creds.resolvedAccountSubject,
            email: creds.resolvedAccountEmail)
        let ownerFromEmail = AntigravityVerifiedAccountOwner.ownerID(
            subject: nil,
            email: "user@example.com")
        let ownerFromSubOnly = AntigravityVerifiedAccountOwner.ownerID(
            subject: creds.resolvedAccountSubject,
            email: nil)
        #expect(ownerFromSubAndEmail != nil)
        #expect(ownerFromSubAndEmail?.hasPrefix("antigravity-owner-v1:") == true)
        #expect(ownerFromEmail != nil)
        #expect(ownerFromSubAndEmail == ownerFromEmail)
        #expect(ownerFromSubOnly != nil)
        #expect(ownerFromSubOnly != ownerFromEmail)
        #expect(AntigravityVerifiedAccountOwner.ownerID(subject: nil, email: nil) == nil)
    }

    @MainActor
    @Test
    func `verified snapshot populates widgetTokenAccountID while offline snapshot remains nil`() throws {
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Work",
            token: "{}",
            addedAt: 0,
            lastUsed: nil)

        let verified = AntigravityStatusSnapshot(
            modelQuotas: [
                AntigravityModelQuota(
                    label: "Gemini 2.5 Pro",
                    modelId: "gemini-2.5-pro",
                    remainingFraction: 0.75,
                    resetTime: nil,
                    resetDescription: nil),
            ],
            accountEmail: "dev@example.com",
            accountPlan: "Pro",
            accountID: AntigravityVerifiedAccountOwner.ownerID(subject: "sub-123", email: "dev@example.com"),
            source: .remote)
        let usage = try verified.toUsageSnapshot()
        let identity = try #require(usage.identity(for: .antigravity))
        #expect(identity.accountID == nil)
        #expect(identity.widgetAccountOwnerID == verified.accountID)

        let widgetID = UsageStore.widgetTokenAccountID(
            provider: .antigravity,
            account: account,
            snapshot: usage)
        #expect(widgetID?.hasPrefix("antigravity/token:") == true)

        // Unverified / offline snapshot must stay nil so Account Widgets never trust label-only data.
        let offline = UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "offline"))
        #expect(offline.identity(for: .antigravity)?.accountID == nil)
        #expect(offline.identity(for: .antigravity)?.widgetAccountOwnerID == nil)
        #expect(UsageStore.widgetTokenAccountID(provider: .antigravity, account: account, snapshot: offline) == nil)
    }

    @Test
    func `provider CLI config wires binary locator and version detector`() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-cli-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeBinary = tempDir.appendingPathComponent("agy")
        try "#!/bin/sh\necho 'agy 1.9.0'\n".write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        let cliConfig = AntigravityProviderDescriptor.descriptor.cli
        #expect(cliConfig.binaryLocator != nil)
        #expect(cliConfig.versionDetector != nil)
        #expect(cliConfig.prefersBinaryLocatorForWhich == true)

        let customPath = ["PATH": tempDir.path]
        let located = cliConfig.binaryLocator?(customPath)
        #expect(located == fakeBinary.path)
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: customPath) == "agy 1.9.0")
    }

    @Test
    func `unverified id token email claim is rejected while verified and omitted claims are accepted`() async throws {
        let unverifiedToken = try Self.makeIDToken(payload: [
            "sub": "sub-unverified",
            "email": "spoofed@example.com",
            "email_verified": false,
        ])
        let stringFalseToken = try Self.makeIDToken(payload: [
            "sub": "sub-string-false",
            "email": "spoofed-string@example.com",
            "email_verified": "false",
        ])
        let upperFalseToken = try Self.makeIDToken(payload: [
            "sub": "sub-upper-false",
            "email": "spoofed-upper@example.com",
            "email_verified": " FALSE ",
        ])
        let verifiedToken = try Self.makeIDToken(payload: [
            "sub": "sub-verified",
            "email": "verified@example.com",
            "email_verified": true,
        ])
        let omittedToken = try Self.makeIDToken(payload: [
            "sub": "sub-omitted",
            "email": "omitted@example.com",
        ])

        #expect(AntigravityOAuthCredentials.email(fromIDToken: unverifiedToken) == nil)
        #expect(AntigravityOAuthCredentials.email(fromIDToken: stringFalseToken) == nil)
        #expect(AntigravityOAuthCredentials.email(fromIDToken: upperFalseToken) == nil)
        #expect(AntigravityOAuthCredentials(
            accessToken: "access",
            refreshToken: nil,
            expiryDate: nil,
            idToken: stringFalseToken,
            email: "stored@example.com").resolvedAccountEmail == nil)
        #expect(AntigravityOAuthCredentials.email(fromIDToken: verifiedToken) == "verified@example.com")
        #expect(AntigravityOAuthCredentials.email(fromIDToken: omittedToken) == "omitted@example.com")

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            let url = try #require(request.url)
            let body: [String: Any]
            switch url.path {
            case "/oauth2/v2/userinfo":
                let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
                switch auth {
                case "Bearer token-unverified":
                    body = ["sub": "sub-unverified", "email": "spoofed@example.com", "verified_email": false]
                case "Bearer token-string-false":
                    body = ["sub": "sub-string-false", "email": "spoofed-string@example.com", "verified_email": "false"]
                case "Bearer token-verified":
                    body = ["sub": "sub-verified", "email": "verified@example.com", "verified_email": true]
                case "Bearer token-omitted":
                    body = ["sub": "sub-omitted", "email": "omitted@example.com"]
                default:
                    throw URLError(.userAuthenticationRequired)
                }
            case "/v1internal:loadCodeAssist":
                body = ["currentTier": ["id": "free-tier", "name": "Free"]]
            case "/v1internal:retrieveUserQuotaSummary":
                body = ["groups": [[
                    "displayName": "Gemini Models",
                    "buckets": [["bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.5]],
                ]]]
            default:
                throw URLError(.unsupportedURL)
            }
            return GeminiAPITestHelpers.response(
                url: url.absoluteString,
                status: 200,
                body: GeminiAPITestHelpers.jsonData(body))
        }

        let unverifiedEnv = try GeminiTestEnvironment()
        defer { unverifiedEnv.cleanup() }
        try unverifiedEnv.writeAntigravityCredentials(
            accessToken: "token-unverified",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: unverifiedToken,
            email: "stored@example.com",
            projectID: "test-project")
        let unverifiedSnapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: unverifiedEnv.homeURL.path,
            dataLoader: dataLoader).fetch()
        #expect(unverifiedSnapshot.accountEmail == nil)
        #expect(unverifiedSnapshot.accountID == nil)
        #expect(try unverifiedSnapshot.toUsageSnapshot().identity(for: .antigravity)?.widgetAccountOwnerID == nil)

        let stringFalseEnv = try GeminiTestEnvironment()
        defer { stringFalseEnv.cleanup() }
        try stringFalseEnv.writeAntigravityCredentials(
            accessToken: "token-string-false",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: stringFalseToken,
            email: "stored@example.com",
            projectID: "test-project")
        let stringFalseSnapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: stringFalseEnv.homeURL.path,
            dataLoader: dataLoader).fetch()
        #expect(stringFalseSnapshot.accountEmail == nil)
        #expect(stringFalseSnapshot.accountID == nil)
        #expect(try stringFalseSnapshot.toUsageSnapshot().identity(for: .antigravity)?.widgetAccountOwnerID == nil)

        let verifiedEnv = try GeminiTestEnvironment()
        defer { verifiedEnv.cleanup() }
        try verifiedEnv.writeAntigravityCredentials(
            accessToken: "token-verified",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: verifiedToken,
            email: nil,
            projectID: "test-project")
        let verifiedSnapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: verifiedEnv.homeURL.path,
            dataLoader: dataLoader).fetch()
        #expect(verifiedSnapshot.accountEmail == "verified@example.com")
        #expect(verifiedSnapshot.accountID == AntigravityVerifiedAccountOwner.ownerID(
            subject: "sub-verified",
            email: "verified@example.com"))

        let omittedEnv = try GeminiTestEnvironment()
        defer { omittedEnv.cleanup() }
        try omittedEnv.writeAntigravityCredentials(
            accessToken: "token-omitted",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: omittedToken,
            email: nil,
            projectID: "test-project")
        let omittedSnapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: omittedEnv.homeURL.path,
            dataLoader: dataLoader).fetch()
        #expect(omittedSnapshot.accountEmail == "omitted@example.com")
        #expect(omittedSnapshot.accountID == AntigravityVerifiedAccountOwner.ownerID(
            subject: "sub-omitted",
            email: "omitted@example.com"))
    }

    #if os(macOS)
    @Test
    func `scoped print fetch keeps accountID nil and emits verified widgetAccountOwnerID for subject`() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-scoped-id-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let report: [String: Any] = [
            "status": "SUCCESS",
            "response": "Synthetic quota report",
            "command": [
                "name": "usage",
                "data": [
                    "groups": [[
                        "name": "Gemini Models",
                        "buckets": [[
                            "id": "gemini-5h",
                            "name": "Five Hour Limit Remaining",
                            "window": "5h",
                            "remaining_fraction": 0.7,
                        ]],
                    ]],
                ],
            ],
        ]
        let reportJSON = try #require(try String(
            bytes: JSONSerialization.data(withJSONObject: report),
            encoding: .utf8))
        let fakeBinary = tempDir.appendingPathComponent("agy")
        let script = """
        #!/bin/sh
        set -eu
        if [ "${1:-}" = --version ]; then echo "1.5.25"; exit 0; fi
        /bin/cat <<'REPORT'
        \(reportJSON)
        REPORT
        """
        try script.write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeBinary.path)

        let idToken = try Self.makeIDToken(payload: [
            "sub": "sub-shared-123",
            "email": "scoped@example.com",
            "email_verified": true,
        ])
        let credentials = AntigravityOAuthCredentials(
            accessToken: "scoped-access-token",
            refreshToken: "refresh",
            expiryDate: Date().addingTimeInterval(3600),
            idToken: idToken,
            email: "scoped@example.com")
        let tokenValue = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: credentials)
        let environment = [
            "PATH": "/usr/bin:/bin",
            AntigravityOAuthCredentialsStore.environmentCredentialsKey: tokenValue,
        ]
        let userinfoLoader: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
            let url = try #require(request.url)
            let body = try JSONSerialization.data(withJSONObject: ["email": "scoped@example.com"])
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (body, response)
        }

        let result = try await AntigravityCLIHTTPSFetchStrategy().fetchScopedPrintUsage(
            binary: fakeBinary.path,
            environment: environment,
            dataLoader: userinfoLoader)
        let expectedOwner = AntigravityVerifiedAccountOwner.ownerID(
            subject: "sub-shared-123",
            email: "scoped@example.com")
        let identity = try #require(result.usage.identity(for: .antigravity))
        #expect(identity.accountID == nil)
        #expect(identity.widgetAccountOwnerID == expectedOwner)
    }
    #endif

    @Test
    func `version detector strips injected oauth credentials and disables auto update`() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-env-sanitize-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeBinary = tempDir.appendingPathComponent("agy")
        let script = """
        #!/bin/sh
        if [ -n "${ANTIGRAVITY_OAUTH_CREDENTIALS_JSON:-}" ]; then
          echo "leaked-creds"
          exit 2
        fi
        if [ "${AGY_CLI_DISABLE_AUTO_UPDATE:-}" != "true" ]; then
          echo "auto-update-not-disabled"
          exit 3
        fi
        echo "agy 1.9.1"
        """
        try script.write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        let env = [
            "ANTIGRAVITY_CLI_PATH": fakeBinary.path,
            "PATH": tempDir.path,
            AntigravityOAuthCredentialsStore.environmentCredentialsKey: "{\"access_token\":\"secret\"}",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "false",
        ]
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: env) == "agy 1.9.1")
    }

    @MainActor
    @Test
    func `verified antigravity token account participates in widgets without leaking raw identity`() throws {
        let now = Date(timeIntervalSince1970: 1_782_000_000)
        let settings = testSettingsStore(
            suiteName: "AntigravityAccountIdentityTests",
            userDefaults: InMemoryUserDefaults())
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        enableTestProviders([.antigravity], settings: settings)
        settings.accountWidgetsEnabled = true
        settings.addTokenAccount(
            provider: .antigravity,
            label: "Work Google",
            token: "{\"access_token\":\"fixture-access\"}")
        let account = settings.tokenAccounts(for: .antigravity)[0]

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:],
            widgetTimelineReloader: {})

        let ownerID = AntigravityVerifiedAccountOwner.ownerID(
            subject: "sub-secret-999",
            email: "private-user@example.com")
        let verified = AntigravityStatusSnapshot(
            modelQuotas: [
                AntigravityModelQuota(
                    label: "Gemini 2.5 Pro",
                    modelId: "gemini-2.5-pro",
                    remainingFraction: 0.75,
                    resetTime: nil,
                    resetDescription: nil),
            ],
            accountEmail: "private-user@example.com",
            accountPlan: "Pro",
            accountID: ownerID,
            source: .remote)
        let verifiedUsage = try verified.toUsageSnapshot()
        store.cacheTokenAccountSnapshot(
            provider: .antigravity,
            account: account,
            snapshot: verifiedUsage,
            sourceLabel: "oauth")

        let entries = store.makeWidgetAccountEntries(now: now)
        #expect(entries.count == 1)
        let accountEntry = try #require(entries.first)
        #expect(accountEntry.id.hasPrefix("antigravity/token:"))
        #expect(accountEntry.provider == .antigravity)

        let widgetSnapshot = WidgetSnapshot(
            entries: [],
            accounts: entries,
            enabledProviders: [.antigravity],
            generatedAt: now)
        let timelineEntry = CodexBarAccountTimelineProvider.makeEntry(
            snapshot: widgetSnapshot,
            provider: .antigravity,
            accountID: accountEntry.id,
            now: now)
        #expect(timelineEntry.accountLabel == "Work Google")
        #expect(timelineEntry.usageEntry.snapshot.entries.first?.primary?.usedPercent == 25)

        let overview = WidgetAccountsOverview.make(
            entry: CodexBarWidgetEntry(date: now, provider: .antigravity, snapshot: widgetSnapshot),
            family: .systemMedium)
        #expect(overview.rows.count == 1)
        #expect(overview.rows.first?.id == accountEntry.id)

        let encoded = try #require(String(data: JSONEncoder().encode(widgetSnapshot), encoding: .utf8))
        #expect(!encoded.contains("private-user@example.com"))
        #expect(!encoded.contains("sub-secret-999"))

        // Offline / unverified snapshot must stay excluded from widget account entries.
        let offlineStore = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:],
            widgetTimelineReloader: {})
        let offlineUsage = UsageSnapshot(
            primary: RateWindow(usedPercent: 10, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "offline"))
        #expect(UsageStore.widgetTokenAccountID(
            provider: .antigravity,
            account: account,
            snapshot: offlineUsage) == nil)
        offlineStore.cacheTokenAccountSnapshot(
            provider: .antigravity,
            account: account,
            snapshot: offlineUsage,
            sourceLabel: "offline")
        #expect(offlineStore.makeWidgetAccountEntries(now: now).isEmpty)
    }

    @Test
    func `tty command runner which routes antigravity through binary locator`() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-which-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let overrideDir = tempDir.appendingPathComponent("override", isDirectory: true)
        let pathDir = tempDir.appendingPathComponent("path", isDirectory: true)
        try FileManager.default.createDirectory(at: overrideDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)

        let overrideBinary = overrideDir.appendingPathComponent("custom-agy")
        let pathBinary = pathDir.appendingPathComponent("agy")
        try "#!/bin/sh\necho '1.5.25'\n".write(to: overrideBinary, atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho '1.5.25'\n".write(to: pathBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: overrideBinary.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pathBinary.path)

        let resolvedOverride = TTYCommandRunner.which(
            "antigravity",
            environment: [
                "ANTIGRAVITY_CLI_PATH": overrideBinary.path,
                "PATH": pathDir.path,
            ])
        #expect(resolvedOverride == overrideBinary.standardizedFileURL.path)

        let rejected = TTYCommandRunner.which(
            "antigravity",
            environment: [
                "ANTIGRAVITY_CLI_PATH": tempDir.appendingPathComponent("missing-agy").path,
                "PATH": pathDir.path,
            ])
        #expect(rejected == nil)
    }

    @Test
    func `verified owner ID normalizes whitespace and email case with subject domain separation`() {
        let trimmedEmailOwner = AntigravityVerifiedAccountOwner.ownerID(
            subject: "  \n\t ",
            email: "USER@Example.com ")
        let canonicalEmailOwner = AntigravityVerifiedAccountOwner.ownerID(
            subject: nil,
            email: "user@example.com")
        #expect(trimmedEmailOwner != nil)
        #expect(trimmedEmailOwner == canonicalEmailOwner)

        // Domain separation: an identical string in "sub" vs "email" must never collide.
        let subjectSameAsEmail = AntigravityVerifiedAccountOwner.ownerID(
            subject: "user@example.com",
            email: nil)
        #expect(subjectSameAsEmail != nil)
        #expect(subjectSameAsEmail != canonicalEmailOwner)

        // Verified email takes precedence over subject so token-only and ID-token credentials share one owner;
        // subject-only (nil email) remains supported and case-sensitive.
        let emailAndSubA = AntigravityVerifiedAccountOwner.ownerID(subject: "sub-1", email: "a@example.com")
        let emailAndSubB = AntigravityVerifiedAccountOwner.ownerID(subject: "sub-2", email: "A@Example.com ")
        let emailOnly = AntigravityVerifiedAccountOwner.ownerID(subject: nil, email: "a@example.com")
        #expect(emailAndSubA == emailOnly)
        #expect(emailAndSubB == emailOnly)

        let subLower = AntigravityVerifiedAccountOwner.ownerID(subject: "sub-1", email: nil)
        let subUpper = AntigravityVerifiedAccountOwner.ownerID(subject: "Sub-1", email: nil)
        #expect(subLower != nil)
        #expect(subLower != subUpper)

        #expect(AntigravityVerifiedAccountOwner.ownerID(subject: "   ", email: "  \n ") == nil)
    }

    @Test
    func `id token claim parser handles base64url padding mod 2 and 3 and rejects malformed jwts`() {
        func base64URLSegment(_ json: String) -> String {
            Data(json.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }

        let header = base64URLSegment(#"{"alg":"none"}"#)

        // Craft valid JSON payloads with base64url lengths mod 4 == 2 and mod 4 == 3, including '-' and '_'.
        let jsonMod2 = #"{"sub":"s?>>","email":"a@b.co"}"#
        let segMod2 = base64URLSegment(jsonMod2)
        #expect(segMod2.count % 4 == 2)
        #expect(segMod2.contains("-") || segMod2.contains("_"))
        let tokenMod2 = "\(header).\(segMod2).sig"
        #expect(AntigravityOAuthCredentials.subject(fromIDToken: tokenMod2) == "s?>>")
        #expect(AntigravityOAuthCredentials.email(fromIDToken: tokenMod2) == "a@b.co")

        let jsonMod3 = #"{"sub":"s?>>1","email":"a@b.co"}"#
        let segMod3 = base64URLSegment(jsonMod3)
        #expect(segMod3.count % 4 == 3)
        let tokenMod3 = "\(header).\(segMod3).sig"
        #expect(AntigravityOAuthCredentials.subject(fromIDToken: tokenMod3) == "s?>>1")
        #expect(AntigravityOAuthCredentials.email(fromIDToken: tokenMod3) == "a@b.co")

        // Malformed JWTs must fail soft to nil.
        let malformedTokens = [
            "",
            "single-segment",
            "\(header).a.sig", // mod 4 == 1
            "\(header).\(base64URLSegment("not-json")).sig", // valid base64url, non-JSON
            "\(header).\(base64URLSegment("[]")).sig", // JSON array instead of object
            "\(header).%%%.sig",
        ]
        for token in malformedTokens {
            #expect(AntigravityOAuthCredentials.claims(fromIDToken: token) == nil)
            #expect(AntigravityOAuthCredentials.subject(fromIDToken: token) == nil)
            #expect(AntigravityOAuthCredentials.email(fromIDToken: token) == nil)
        }
    }

    @Test
    func `detectCLIVersion fails soft to nil for missing non executable and failing overrides`() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-cli-failsoft-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pathDir = tempDir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
        let fallbackBinary = pathDir.appendingPathComponent("agy")
        try "#!/bin/sh\necho 'agy 9.9.9'\n".write(to: fallbackBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fallbackBinary.path)

        // 1. Missing override path must not fall back to PATH.
        let missingPath = tempDir.appendingPathComponent("missing-agy").path
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: [
            "ANTIGRAVITY_CLI_PATH": missingPath,
            "PATH": pathDir.path,
        ]) == nil)

        // 2. Non-executable override file must fail soft to nil.
        let nonExecutable = tempDir.appendingPathComponent("non-exec-agy")
        try "#!/bin/sh\necho 'agy 1.0.0'\n".write(to: nonExecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExecutable.path)
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: [
            "ANTIGRAVITY_CLI_PATH": nonExecutable.path,
            "PATH": pathDir.path,
        ]) == nil)

        // 3. Directory override path must fail soft to nil.
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: [
            "ANTIGRAVITY_CLI_PATH": pathDir.path,
            "PATH": pathDir.path,
        ]) == nil)

        // 4. Failing executable (non-zero exit) must fail soft to nil.
        let failingExec = tempDir.appendingPathComponent("failing-agy")
        try "#!/bin/sh\nexit 1\n".write(to: failingExec, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failingExec.path)
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: [
            "ANTIGRAVITY_CLI_PATH": failingExec.path,
            "PATH": pathDir.path,
        ]) == nil)
    }

    @MainActor
    @Test
    func `local app fetch strategy stabilizes widget ownership with matching saved OAuth subject`() async throws {
        let envFixture = try GeminiTestEnvironment()
        defer { envFixture.cleanup() }

        let idToken = try Self.makeIDToken(payload: [
            "sub": "sub-stable-456",
            "email": "Shared@Example.com",
            "email_verified": true,
        ])
        let credentials = AntigravityOAuthCredentials(
            accessToken: "access-token",
            refreshToken: "refresh-token",
            expiryDate: Date().addingTimeInterval(3600),
            idToken: idToken,
            email: "Shared@Example.com")
        let tokenValue = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: credentials)
        try envFixture.writeAntigravityCredentials(
            accessToken: "access-token",
            refreshToken: "refresh-token",
            expiry: Date().addingTimeInterval(3600),
            idToken: idToken,
            email: "Shared@Example.com",
            projectID: "test-project")

        let expectedOwner = try #require(AntigravityVerifiedAccountOwner.ownerID(
            subject: "sub-stable-456",
            email: "shared@example.com"))
        let localSnapshot = AntigravityStatusSnapshot(
            modelQuotas: [
                AntigravityModelQuota(
                    label: "Gemini 2.5 Pro",
                    modelId: "gemini-2.5-pro",
                    remainingFraction: 0.6,
                    resetTime: nil,
                    resetDescription: nil),
            ],
            accountEmail: "shared@example.com",
            accountPlan: "Pro",
            source: .local)
        let strategy = AntigravityStatusFetchStrategy(source: .app, fetchSnapshot: { _ in localSnapshot })

        // 1. Selected token account via environment credentials matches subject-based owner.
        let selectedEnv = [
            "HOME": envFixture.homeURL.path,
            AntigravityOAuthCredentialsStore.environmentCredentialsKey: tokenValue,
        ]
        let selectedContext = ProviderFetchContext(
            runtime: .app,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: selectedEnv,
            settings: nil,
            fetcher: UsageFetcher(environment: selectedEnv),
            claudeFetcher: StubClaudeFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            selectedTokenAccountID: UUID(),
            persistsCLISessions: false)
        let selectedResult = try await strategy.fetch(selectedContext)
        let selectedIdentity = try #require(selectedResult.usage.identity(for: .antigravity))
        #expect(selectedIdentity.accountID == nil)
        #expect(selectedIdentity.widgetAccountOwnerID == expectedOwner)

        let tokenAccount = ProviderTokenAccount(
            id: UUID(),
            label: "Shared",
            token: tokenValue,
            addedAt: 0,
            lastUsed: nil)
        let localWidgetID = UsageStore.widgetTokenAccountID(
            provider: .antigravity,
            account: tokenAccount,
            snapshot: selectedResult.usage)
        let oauthUsage = try AntigravityStatusSnapshot(
            modelQuotas: localSnapshot.modelQuotas,
            accountEmail: "Shared@Example.com",
            accountPlan: "Pro",
            accountID: expectedOwner,
            source: .remote).toUsageSnapshot()
        let oauthWidgetID = UsageStore.widgetTokenAccountID(
            provider: .antigravity,
            account: tokenAccount,
            snapshot: oauthUsage)
        #expect(localWidgetID != nil)
        #expect(localWidgetID == oauthWidgetID)

        // 2. Unselected auto mode reads shared oauth_creds.json under HOME without touching Keychain.
        let sharedEnv = ["HOME": envFixture.homeURL.path]
        let sharedContext = ProviderFetchContext(
            runtime: .app,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: sharedEnv,
            settings: nil,
            fetcher: UsageFetcher(environment: sharedEnv),
            claudeFetcher: StubClaudeFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            selectedTokenAccountID: nil,
            persistsCLISessions: false)
        let sharedResult = try await strategy.fetch(sharedContext)
        let sharedIdentity = try #require(sharedResult.usage.identity(for: .antigravity))
        #expect(sharedIdentity.accountID == nil)
        #expect(sharedIdentity.widgetAccountOwnerID == expectedOwner)

        // 3. Different email falls back to email-based owner instead of reusing another account's subject.
        let otherSnapshot = AntigravityStatusSnapshot(
            modelQuotas: localSnapshot.modelQuotas,
            accountEmail: "other@example.com",
            accountPlan: "Pro",
            source: .local)
        let otherResult = try await AntigravityStatusFetchStrategy(
            source: .ide,
            fetchSnapshot: { _ in otherSnapshot }).fetch(sharedContext)
        let otherIdentity = try #require(otherResult.usage.identity(for: .antigravity))
        #expect(otherIdentity.accountID == nil)
        #expect(otherIdentity.widgetAccountOwnerID == AntigravityVerifiedAccountOwner.ownerID(
            subject: nil,
            email: "other@example.com"))
    }
}

extension AntigravityAccountIdentityTests {
    @MainActor
    @Test
    func `widget ownership preserves v0_85_0 cloud sync record names and hook discriminators`() throws {
        let settings = testSettingsStore(
            suiteName: "AntigravityCloudSyncCompatTests",
            userDefaults: InMemoryUserDefaults())
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        settings.iCloudSyncDeviceID = "device-a"
        enableTestProviders([.antigravity], settings: settings)
        settings.addTokenAccount(
            provider: .antigravity,
            label: "Primary",
            token: "{\"access_token\":\"fixture-access\"}")
        let account = settings.tokenAccounts(for: .antigravity)[0]

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:],
            widgetTimelineReloader: {})

        let verifiedOwner = try #require(AntigravityVerifiedAccountOwner.ownerID(
            subject: "sub-upgrade-1",
            email: "dev@example.com"))
        let emailOnlyOwner = try #require(AntigravityVerifiedAccountOwner.ownerID(
            subject: nil,
            email: "dev@example.com"))
        let subjectOnlyOwner = try #require(AntigravityVerifiedAccountOwner.ownerID(
            subject: "sub-upgrade-1",
            email: nil))
        #expect(verifiedOwner == emailOnlyOwner)
        #expect(verifiedOwner != subjectOnlyOwner)

        let v085Baseline = UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 1_782_000_000),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: "dev@example.com",
                accountOrganization: nil,
                loginMethod: "Pro"))
        let modelQuotaUsage = try AntigravityStatusSnapshot(
            modelQuotas: [
                AntigravityModelQuota(
                    label: "Gemini 2.5 Pro",
                    modelId: "gemini-2.5-pro",
                    remainingFraction: 0.75,
                    resetTime: nil,
                    resetDescription: nil),
            ],
            accountEmail: "dev@example.com",
            accountPlan: "Pro",
            accountID: verifiedOwner,
            source: .remote).toUsageSnapshot()
        let quotaSummaryUsage = try AntigravityStatusSnapshot(
            quotaSummary: AntigravityQuotaSummary(
                description: nil,
                groups: [
                    AntigravityQuotaSummaryGroup(
                        displayName: "Gemini",
                        description: nil,
                        buckets: [
                            AntigravityQuotaSummaryBucket(
                                bucketId: "gemini-5h",
                                displayName: "Five Hour",
                                remainingFraction: 0.75,
                                resetTime: nil,
                                resetDescription: nil,
                                disabled: false,
                                window: "5h"),
                        ]),
                ]),
            accountEmail: "dev@example.com",
            accountPlan: "Pro",
            accountID: verifiedOwner,
            source: .remote).toUsageSnapshot()
        let emptyOAuthUsage = try AntigravityOAuthFetchStrategy.usageSnapshot(
            from: AntigravityStatusSnapshot(
                modelQuotas: [],
                accountEmail: "dev@example.com",
                accountPlan: "Pro",
                accountID: verifiedOwner,
                source: .remote),
            updatedAt: Date(timeIntervalSince1970: 1_782_000_000))

        let expectedEmailKey = AccountSnapshotSyncPayload.accountKey(for: "dev@example.com")
        let expectedRecordName = "snap-antigravity-\(expectedEmailKey)-device-a"

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let baselineIdentityJSON = try encoder.encode(v085Baseline.identity)

        for candidate in [modelQuotaUsage, quotaSummaryUsage, emptyOAuthUsage] {
            let identity = try #require(candidate.identity(for: .antigravity))
            #expect(identity.accountID == nil)
            #expect(identity.widgetAccountOwnerID == verifiedOwner)
            #expect(try encoder.encode(candidate.identity) == baselineIdentityJSON)
            #expect(UsageStore.hookAccountDiscriminator(provider: .antigravity, snapshot: candidate) ==
                "email:dev@example.com")

            store.cacheTokenAccountSnapshot(
                provider: .antigravity,
                account: account,
                snapshot: candidate,
                sourceLabel: "oauth")
            let payloads = store.cloudSyncAccountSnapshots().filter { $0.provider == .antigravity }
            #expect(payloads.map(\.accountKey) == [expectedEmailKey])
            #expect(payloads.map(\.recordName) == [expectedRecordName])

            let widgetID = UsageStore.widgetTokenAccountID(
                provider: .antigravity,
                account: account,
                snapshot: candidate)
            let baselineWidgetID = UsageStore.widgetTokenAccountID(
                provider: .antigravity,
                account: account,
                snapshot: v085Baseline)
            #expect(widgetID != nil)
            #expect(baselineWidgetID == nil)
        }
    }

    @Test
    func `synced enablement preserves desktop launcher fallback when standalone agy CLI is absent`() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-sync-enable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let emptyDir = tempDir.appendingPathComponent("empty", isDirectory: true)
        let desktopDir = tempDir.appendingPathComponent("desktop", isDirectory: true)
        let agyDir = tempDir.appendingPathComponent("agy", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agyDir, withIntermediateDirectories: true)

        let desktopLauncher = desktopDir.appendingPathComponent("antigravity")
        try "#!/bin/sh\nexit 0\n".write(to: desktopLauncher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: desktopLauncher.path)

        let agyBinary = agyDir.appendingPathComponent("agy")
        try "#!/bin/sh\necho '1.5.25'\n".write(to: agyBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agyBinary.path)

        let cliConfig = ProviderConfig(id: .antigravity, source: .cli)
        let autoConfig = ProviderConfig(id: .antigravity, source: .auto)

        // Desktop-only `antigravity` launcher on PATH satisfies synced `.cli` enablement when `agy` is absent.
        #expect(SettingsStore.canEnableProviderFromSync(
            .antigravity,
            localConfig: cliConfig,
            environment: ["PATH": desktopDir.path, "HOME": emptyDir.path],
            loginPATH: []))

        // Standalone `agy` binary satisfies synced `.cli` enablement when `antigravity` launcher is absent.
        #expect(SettingsStore.canEnableProviderFromSync(
            .antigravity,
            localConfig: cliConfig,
            environment: ["ANTIGRAVITY_CLI_PATH": agyBinary.path, "PATH": emptyDir.path, "HOME": emptyDir.path],
            loginPATH: []))

        // Explicit missing override disables `binaryLocator`, and without desktop launcher `.cli` cannot enable.
        #expect(!SettingsStore.canEnableProviderFromSync(
            .antigravity,
            localConfig: cliConfig,
            environment: [
                "ANTIGRAVITY_CLI_PATH": emptyDir.appendingPathComponent("missing-agy").path,
                "PATH": emptyDir.path,
                "HOME": emptyDir.path,
            ],
            loginPATH: []))

        // `.auto` remains enabled because OAuth / local probe modes are available without CLI.
        #expect(SettingsStore.canEnableProviderFromSync(
            .antigravity,
            localConfig: autoConfig,
            environment: [
                "ANTIGRAVITY_CLI_PATH": emptyDir.appendingPathComponent("missing-agy").path,
                "PATH": emptyDir.path,
                "HOME": emptyDir.path,
            ],
            loginPATH: []))

        // Other providers with `binaryLocator` (such as Codex) must keep locator rejections terminal
        // even when an executable launcher sits on PATH.
        let codexDir = tempDir.appendingPathComponent("codex-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let rejectedCodexLauncher = codexDir.appendingPathComponent("codex")
        try "#!/bin/sh\nexit 1\n".write(to: rejectedCodexLauncher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rejectedCodexLauncher.path)
        let codexConfig = ProviderConfig(id: .codex, source: .cli)
        let nilCodexResolver: @Sendable ([String: String]) -> String? = { _ in nil }
        let codexCanEnable = BinaryLocator.$codexBinaryResolverOverrideForTesting.withValue(nilCodexResolver) {
            SettingsStore.canEnableProviderFromSync(
                .codex,
                localConfig: codexConfig,
                environment: ["PATH": codexDir.path, "HOME": emptyDir.path],
                loginPATH: [])
        }
        #expect(!codexCanEnable)
    }

    @Test
    func `detectCLIVersion reuses fingerprinted AgyVersionCache across calls and invalidates on change`() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-version-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let countFile = tempDir.appendingPathComponent("calls")
        let versionFile = tempDir.appendingPathComponent("version")
        try "1.5.25".write(to: versionFile, atomically: true, encoding: .utf8)

        let fakeBinary = tempDir.appendingPathComponent("agy")
        let script = """
        #!/bin/sh
        printf x >> "\(countFile.path)"
        /bin/cat "\(versionFile.path)"
        echo ""
        """
        try script.write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000), .posixPermissions: 0o755],
            ofItemAtPath: fakeBinary.path)

        let env = [
            "ANTIGRAVITY_CLI_PATH": fakeBinary.path,
            "PATH": tempDir.path,
        ]

        // 1. Calling detectCLIVersion twice against an unchanged binary spawns only one subprocess.
        let directCache = AntigravityCLIHTTPSFetchStrategy.AgyVersionCache()
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: env, versionCache: directCache) == "1.5.25")
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: env, versionCache: directCache) == "1.5.25")
        let directCalls = try String(contentsOf: countFile, encoding: .utf8).count
        #expect(directCalls == 1)

        // 2. Populating via agyVersion allows subsequent detectCLIVersion calls to reuse the cached version.
        try "".write(to: countFile, atomically: true, encoding: .utf8)
        let sharedCache = AntigravityCLIHTTPSFetchStrategy.AgyVersionCache()
        let parsed = try await AntigravityCLIHTTPSFetchStrategy.agyVersion(
            binary: fakeBinary.path,
            environment: env,
            versionCache: sharedCache)
        #expect(parsed?.0 == 1 && parsed?.1 == 5 && parsed?.2 == 25)
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: env, versionCache: sharedCache) == "1.5.25")
        let sharedCalls = try String(contentsOf: countFile, encoding: .utf8).count
        #expect(sharedCalls == 1)

        // 3. Replacing / updating the executable invalidates the fingerprint and detects the new version.
        try "1.5.26".write(to: versionFile, atomically: true, encoding: .utf8)
        let binaryData = try Data(contentsOf: fakeBinary)
        try binaryData.write(to: fakeBinary, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_100), .posixPermissions: 0o755],
            ofItemAtPath: fakeBinary.path)
        #expect(AntigravityProviderDescriptor.detectCLIVersion(environment: env, versionCache: sharedCache) == "1.5.26")
        let invalidatedCalls = try String(contentsOf: countFile, encoding: .utf8).count
        #expect(invalidatedCalls == 2)
    }

    @Test
    func `remote fetch verifies quota bearer and fails closed on mismatch or failed userinfo`() async throws {
        enum Scenario: CaseIterable {
            case mismatchedEmail
            case unverifiedUserInfo
            case unauthorizedUserInfo
            case transportError
        }

        for scenario in Scenario.allCases {
            let env = try GeminiTestEnvironment()
            defer { env.cleanup() }
            try env.writeAntigravityCredentials(
                accessToken: "bearer-token",
                refreshToken: nil,
                expiry: Date().addingTimeInterval(3600),
                idToken: Self.makeIDToken(payload: [
                    "sub": "sub-account-a",
                    "email": "account-a@example.com",
                    "email_verified": true,
                ]),
                email: "account-a@example.com",
                projectID: "test-project")

            let dataLoader = GeminiAPITestHelpers.dataLoader { request in
                let url = try #require(request.url)
                switch url.path {
                case "/oauth2/v2/userinfo":
                    switch scenario {
                    case .mismatchedEmail:
                        return GeminiAPITestHelpers.response(
                            url: url.absoluteString,
                            status: 200,
                            body: GeminiAPITestHelpers.jsonData([
                                "sub": "sub-account-b",
                                "email": "account-b@example.com",
                                "verified_email": true,
                            ]))
                    case .unverifiedUserInfo:
                        return GeminiAPITestHelpers.response(
                            url: url.absoluteString,
                            status: 200,
                            body: GeminiAPITestHelpers.jsonData([
                                "sub": "sub-account-a",
                                "email": "account-a@example.com",
                                "verified_email": false,
                            ]))
                    case .unauthorizedUserInfo:
                        return GeminiAPITestHelpers.response(
                            url: url.absoluteString,
                            status: 401,
                            body: Data())
                    case .transportError:
                        throw URLError(.timedOut)
                    }
                case "/v1internal:loadCodeAssist":
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData(["currentTier": ["id": "free-tier", "name": "Free"]]))
                case "/v1internal:retrieveUserQuotaSummary":
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData(["groups": [[
                            "displayName": "Gemini Models",
                            "buckets": [["bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.5]],
                        ]]]))
                default:
                    throw URLError(.unsupportedURL)
                }
            }

            let snapshot = try await AntigravityRemoteUsageFetcher(
                timeout: 1,
                homeDirectory: env.homeURL.path,
                dataLoader: dataLoader).fetch()
            let usage = try snapshot.toUsageSnapshot()
            #expect(snapshot.accountID == nil)
            #expect(usage.identity(for: .antigravity)?.widgetAccountOwnerID == nil)
            switch scenario {
            case .mismatchedEmail, .unverifiedUserInfo, .unauthorizedUserInfo:
                #expect(snapshot.accountEmail == nil)
            case .transportError:
                #expect(snapshot.accountEmail == "account-a@example.com")
            }
        }
    }

    #if os(macOS)
    @MainActor
    @Test
    func `pinned widget keeps owner when token gains sub via scoped refresh`() async throws {
        let now = Date(timeIntervalSince1970: 1_782_000_000)
        let settings = testSettingsStore(
            suiteName: "AntigravityPinnedWidgetContinuityTests",
            userDefaults: InMemoryUserDefaults())
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        enableTestProviders([.antigravity], settings: settings)
        settings.accountWidgetsEnabled = true

        let initialCredentials = AntigravityOAuthCredentials(
            accessToken: "initial-access",
            refreshToken: "initial-refresh",
            expiryDate: Date().addingTimeInterval(3600),
            idToken: nil,
            email: "dev@example.com")
        let initialToken = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: initialCredentials)
        settings.addTokenAccount(provider: .antigravity, label: "Primary", token: initialToken)
        let account = settings.tokenAccounts(for: .antigravity)[0]
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:],
            widgetTimelineReloader: {})

        let tokenOnlyOwner = try #require(AntigravityVerifiedAccountOwner.ownerID(
            subject: nil,
            email: "dev@example.com"))
        let tokenOnlyUsage = try AntigravityStatusSnapshot(
            modelQuotas: [
                AntigravityModelQuota(
                    label: "Gemini 2.5 Pro",
                    modelId: "gemini-2.5-pro",
                    remainingFraction: 0.8,
                    resetTime: nil,
                    resetDescription: nil),
            ],
            accountEmail: "dev@example.com",
            accountPlan: "Pro",
            accountID: tokenOnlyOwner,
            source: .remote).toUsageSnapshot()
        store.cacheTokenAccountSnapshot(
            provider: .antigravity,
            account: account,
            snapshot: tokenOnlyUsage,
            sourceLabel: "oauth")
        let pinnedAccountID = try #require(store.makeWidgetAccountEntries(now: now).first?.id)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-pinned-continuity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let refreshedIDToken = try Self.makeIDToken(payload: [
            "sub": "sub-new-999",
            "email": "dev@example.com",
            "email_verified": true,
        ])
        let fakeBinary = try Self.writeScopedRefreshFakeAgy(
            in: tempDir,
            refreshedIDToken: refreshedIDToken,
            remainingFraction: 0.65)
        let scopedResult = try await AntigravityCLIHTTPSFetchStrategy().fetchScopedPrintUsage(
            binary: fakeBinary.path,
            environment: [
                "PATH": "/usr/bin:/bin",
                AntigravityOAuthCredentialsStore.environmentCredentialsKey: initialToken,
            ],
            dataLoader: { request in
                let url = try #require(request.url)
                let body = try JSONSerialization.data(withJSONObject: ["email": "dev@example.com"])
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (body, response)
            })
        store.cacheTokenAccountSnapshot(
            provider: .antigravity,
            account: account,
            snapshot: scopedResult.usage,
            sourceLabel: "cli")
        #expect(store.makeWidgetAccountEntries(now: now).map(\.id) == [pinnedAccountID])

        let oauthToken = try AntigravityOAuthCredentialsStore.tokenAccountValue(
            for: AntigravityOAuthCredentials(
                accessToken: "refreshed-access",
                refreshToken: "refreshed-refresh",
                expiryDate: Date().addingTimeInterval(3600),
                idToken: refreshedIDToken,
                email: "dev@example.com",
                projectID: "test-project"))
        let oauthRemote = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: tempDir.path,
            environment: [AntigravityOAuthCredentialsStore.environmentCredentialsKey: oauthToken],
            dataLoader: Self.makeContinuityOAuthLoader(subject: "sub-new-999", email: "dev@example.com")).fetch()
        try store.cacheTokenAccountSnapshot(
            provider: .antigravity,
            account: account,
            snapshot: oauthRemote.toUsageSnapshot(),
            sourceLabel: "oauth")
        let oauthEntries = store.makeWidgetAccountEntries(now: now)
        #expect(oauthEntries.map(\.id) == [pinnedAccountID])

        let widgetSnapshot = WidgetSnapshot(
            entries: [],
            accounts: oauthEntries,
            enabledProviders: [.antigravity],
            generatedAt: now)
        let timelineEntry = CodexBarAccountTimelineProvider.makeEntry(
            snapshot: widgetSnapshot,
            provider: .antigravity,
            accountID: pinnedAccountID,
            now: now)
        #expect(timelineEntry.accountLabel == "Primary")
        #expect(timelineEntry.usageEntry.snapshot.entries.first?.primary?.usedPercent == 55)
    }

    private static func writeScopedRefreshFakeAgy(
        in directory: URL,
        refreshedIDToken: String,
        remainingFraction: Double) throws -> URL
    {
        let report: [String: Any] = [
            "status": "SUCCESS",
            "response": "Synthetic quota report",
            "command": [
                "name": "usage",
                "data": [
                    "groups": [[
                        "name": "Gemini Models",
                        "buckets": [[
                            "id": "gemini-5h",
                            "name": "Five Hour Limit Remaining",
                            "window": "5h",
                            "remaining_fraction": remainingFraction,
                        ]],
                    ]],
                ],
            ],
        ]
        let reportJSON = try #require(try String(
            bytes: JSONSerialization.data(withJSONObject: report),
            encoding: .utf8))
        let refreshedPayload = AntigravityAgyFileTokenPayload(
            token: .init(
                accessToken: "refreshed-access",
                tokenType: "Bearer",
                refreshToken: "refreshed-refresh",
                expiry: Date().addingTimeInterval(3600).ISO8601Format()),
            authMethod: "consumer",
            idToken: refreshedIDToken)
        let refreshedPayloadJSON = try #require(try String(
            bytes: JSONEncoder().encode(refreshedPayload),
            encoding: .utf8))
        let fakeBinary = directory.appendingPathComponent("agy")
        let script = """
        #!/bin/sh
        set -eu
        if [ "${1:-}" = --version ]; then echo "1.5.25"; exit 0; fi
        /bin/cat <<'TOKEN' > "$HOME/\(AntigravityScopedAgyStaging.tokenRelativePath)"
        \(refreshedPayloadJSON)
        TOKEN
        /bin/cat <<'REPORT'
        \(reportJSON)
        REPORT
        """
        try script.write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeBinary.path)
        return fakeBinary
    }
    #endif

    private static func makeContinuityOAuthLoader(
        subject: String,
        email: String) -> (@Sendable (URLRequest) async throws -> (Data, URLResponse))
    {
        GeminiAPITestHelpers.dataLoader { request in
            let url = try #require(request.url)
            let body: [String: Any] = switch url.path {
            case "/oauth2/v2/userinfo":
                ["sub": subject, "email": email, "verified_email": true]
            case "/v1internal:loadCodeAssist":
                ["currentTier": ["id": "free-tier", "name": "Free"]]
            case "/v1internal:retrieveUserQuotaSummary":
                ["groups": [[
                    "displayName": "Gemini Models",
                    "buckets": [["bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.45]],
                ]]]
            default:
                throw URLError(.unsupportedURL)
            }
            return GeminiAPITestHelpers.response(
                url: url.absoluteString,
                status: 200,
                body: GeminiAPITestHelpers.jsonData(body))
        }
    }

    @Test
    func `detectCLIVersion captures pre probe identity before executable replacement`() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-preprobe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let startedFile = tempDir.appendingPathComponent("started")
        let fakeBinary = tempDir.appendingPathComponent("agy")
        let slowOldScript = """
        #!/bin/sh
        printf started > "\(startedFile.path)"
        /bin/sleep 0.35
        echo "1.1.10"
        """
        try slowOldScript.write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000), .posixPermissions: 0o755],
            ofItemAtPath: fakeBinary.path)

        let env = [
            "ANTIGRAVITY_CLI_PATH": fakeBinary.path,
            "PATH": tempDir.path,
        ]
        let versionCache = AntigravityCLIHTTPSFetchStrategy.AgyVersionCache()
        let firstTask = Task.detached {
            AntigravityProviderDescriptor.detectCLIVersion(
                environment: env,
                timeout: 2.0,
                versionCache: versionCache)
        }

        let deadline = Date().addingTimeInterval(2.0)
        while !FileManager.default.fileExists(atPath: startedFile.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(FileManager.default.fileExists(atPath: startedFile.path))

        let newScript = """
        #!/bin/sh
        echo "1.5.25"
        """
        let replacementURL = tempDir.appendingPathComponent("agy.new")
        try newScript.write(to: replacementURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_200), .posixPermissions: 0o755],
            ofItemAtPath: replacementURL.path)
        _ = try FileManager.default.replaceItemAt(fakeBinary, withItemAt: replacementURL)

        let firstResult = await firstTask.value
        #expect(firstResult == "1.1.10")
        let secondResult = AntigravityProviderDescriptor.detectCLIVersion(
            environment: env,
            timeout: 2.0,
            versionCache: versionCache)
        #expect(secondResult == "1.5.25")
    }

    @Test
    func `detectCLIVersion terminates descendant child processes on timeout`() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-timeout-reap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let childPIDFile = tempDir.appendingPathComponent("child.pid")
        let fakeBinary = tempDir.appendingPathComponent("agy")
        let script = """
        #!/bin/sh
        /bin/sleep 30 &
        child=$!
        printf '%s' "$child" > "\(childPIDFile.path)"
        /bin/sleep 30
        """
        try script.write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        var recordedChildPID: pid_t?
        defer {
            if let pid = recordedChildPID {
                _ = kill(pid, SIGKILL)
            }
        }

        let env = [
            "ANTIGRAVITY_CLI_PATH": fakeBinary.path,
            "PATH": tempDir.path,
        ]
        let detected = AntigravityProviderDescriptor.detectCLIVersion(
            environment: env,
            timeout: 0.25,
            versionCache: AntigravityCLIHTTPSFetchStrategy.AgyVersionCache())
        #expect(detected == nil)

        let text = try String(contentsOf: childPIDFile, encoding: .utf8)
        let childPID = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        recordedChildPID = childPID
        let reapDeadline = Date().addingTimeInterval(1.0)
        while kill(childPID, 0) == 0, Date() < reapDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(kill(childPID, 0) != 0)
    }

    #if os(macOS)
    @Test
    func `scoped print rejects unverified userinfo email before persisting or emitting widget owner`() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-scoped-unverified-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tokenOnlyCredentials = AntigravityOAuthCredentials(
            accessToken: "initial-access",
            refreshToken: "initial-refresh",
            expiryDate: Date().addingTimeInterval(3600),
            idToken: nil,
            email: "dev@example.com")
        let tokenValue = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: tokenOnlyCredentials)
        let refreshedIDToken = try Self.makeIDToken(payload: [
            "sub": "sub-scoped-1",
            "email": "dev@example.com",
            "email_verified": true,
        ])
        let fakeBinary = try Self.writeScopedRefreshFakeAgy(
            in: tempDir,
            refreshedIDToken: refreshedIDToken,
            remainingFraction: 0.7)
        let environment = [
            "PATH": "/usr/bin:/bin",
            AntigravityOAuthCredentialsStore.environmentCredentialsKey: tokenValue,
        ]

        let rejectedPayloads: [[String: Any]] = [
            ["email": "dev@example.com", "verified_email": false],
            ["email": "dev@example.com", "email_verified": "false"],
        ]
        for payload in rejectedPayloads {
            let bodyData = try JSONSerialization.data(withJSONObject: payload)
            actor PersistTracker {
                var called = false
                func markCalled() {
                    self.called = true
                }
            }
            let tracker = PersistTracker()
            await #expect(throws: AntigravityScopedStagingError.identityUnverifiable) {
                _ = try await AntigravityCLIHTTPSFetchStrategy().fetchScopedPrintUsage(
                    binary: fakeBinary.path,
                    environment: environment,
                    dataLoader: { request in
                        let url = try #require(request.url)
                        let response = HTTPURLResponse(
                            url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                        return (bodyData, response)
                    },
                    credentialsUpdateHandler: { _ in
                        await tracker.markCalled()
                    })
            }
            #expect(await !tracker.called)
        }

        let acceptedPayloads: [[String: Any]] = [
            ["email": "dev@example.com", "verified_email": true],
            ["email": "dev@example.com"],
        ]
        let expectedOwner = AntigravityVerifiedAccountOwner.ownerID(subject: nil, email: "dev@example.com")
        for payload in acceptedPayloads {
            let bodyData = try JSONSerialization.data(withJSONObject: payload)
            let result = try await AntigravityCLIHTTPSFetchStrategy().fetchScopedPrintUsage(
                binary: fakeBinary.path,
                environment: environment,
                dataLoader: { request in
                    let url = try #require(request.url)
                    let response = HTTPURLResponse(
                        url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (bodyData, response)
                })
            let identity = try #require(result.usage.identity(for: .antigravity))
            #expect(identity.accountID == nil)
            #expect(identity.widgetAccountOwnerID == expectedOwner)
        }
    }
    #endif

    @MainActor
    @Test
    func `remote fetch preserves missing general email for v0_85_0 label fallback while emitting bearer widget owner`()
        async throws
    {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        let savedCredentials = AntigravityOAuthCredentials(
            accessToken: "token-missing-email",
            refreshToken: nil,
            expiryDate: Date().addingTimeInterval(3600),
            idToken: nil,
            email: nil,
            projectID: "test-project")
        let tokenValue = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: savedCredentials)

        let snapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            environment: [AntigravityOAuthCredentialsStore.environmentCredentialsKey: tokenValue],
            dataLoader: Self.makeContinuityOAuthLoader(subject: "sub-missing-1", email: "dev@example.com")).fetch()
        #expect(snapshot.accountEmail == nil)
        let expectedWidgetOwner = try #require(AntigravityVerifiedAccountOwner.ownerID(
            subject: nil,
            email: "dev@example.com"))
        #expect(snapshot.accountID == expectedWidgetOwner)

        let labeledUsage = try snapshot.toUsageSnapshot().withAccountLabel("Google Account 1", for: .antigravity)
        let identity = try #require(labeledUsage.identity(for: .antigravity))
        #expect(identity.accountEmail == "Google Account 1")
        #expect(identity.accountID == nil)
        #expect(identity.widgetAccountOwnerID == expectedWidgetOwner)

        let settings = testSettingsStore(
            suiteName: "AntigravityMissingEmailUpgradeCompatTests",
            userDefaults: InMemoryUserDefaults())
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        settings.iCloudSyncDeviceID = "device-a"
        enableTestProviders([.antigravity], settings: settings)
        settings.addTokenAccount(provider: .antigravity, label: "Google Account 1", token: tokenValue)
        let account = settings.tokenAccounts(for: .antigravity)[0]

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:],
            widgetTimelineReloader: {})
        store.cacheTokenAccountSnapshot(
            provider: .antigravity,
            account: account,
            snapshot: labeledUsage,
            sourceLabel: "oauth")

        let expectedEmailKey = AccountSnapshotSyncPayload.accountKey(for: "Google Account 1")
        let expectedRecordName = "snap-antigravity-\(expectedEmailKey)-device-a"
        let payloads = store.cloudSyncAccountSnapshots().filter { $0.provider == .antigravity }
        #expect(payloads.map(\.accountKey) == [expectedEmailKey])
        #expect(payloads.map(\.recordName) == [expectedRecordName])
        #expect(UsageStore.hookAccountDiscriminator(provider: .antigravity, snapshot: labeledUsage) ==
            "email:google account 1")
        #expect(UsageStore.widgetTokenAccountID(
            provider: .antigravity,
            account: account,
            snapshot: labeledUsage) != nil)
    }

    private struct StubClaudeFetcher: ClaudeUsageFetching {
        func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
            throw ClaudeUsageError.parseFailed("stub")
        }

        func debugRawProbe(model _: String) async -> String {
            "stub"
        }

        func detectVersion() -> String? {
            nil
        }
    }
}
