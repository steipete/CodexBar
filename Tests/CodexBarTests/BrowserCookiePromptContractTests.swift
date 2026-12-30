import CommonCrypto
import CryptoKit
import Foundation
import Security
import SQLite3
import Testing
@testable import CodexBar
@testable import CodexBarCore
@testable import SweetCookieKit

enum ChromiumCookieFixture {
    static let schema = """
    CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
    INSERT INTO meta VALUES ('version', '24');
    CREATE TABLE cookies (
        host_key TEXT, name TEXT, path TEXT, expires_utc INTEGER, is_secure INTEGER, is_httponly INTEGER,
        value TEXT, encrypted_value BLOB,
        top_frame_site_key TEXT NOT NULL DEFAULT '', has_cross_site_ancestor INTEGER NOT NULL DEFAULT 0,
        samesite INTEGER NOT NULL DEFAULT -1
    );
    """

    static let insert = """
    INSERT INTO cookies (host_key, name, path, expires_utc, is_secure, is_httponly, value, encrypted_value) VALUES
    """
}

@Suite(.serialized, CodexCredentialFixtures(), BrowserCookiePromptFixtures())
struct BrowserCookiePromptContractTests {
    private final class FakeKeychain: @unchecked Sendable {
        private let lock = NSLock()
        private var interactive = 0
        private var silent = 0
        private let promptFreeServices: Set<String>
        private let interactiveFailure: OSStatus?
        private let silentFailure: OSStatus

        init(
            promptFreeBrowser: Browser? = nil,
            interactiveFailure: OSStatus? = nil,
            silentFailure: OSStatus = errSecInteractionNotAllowed)
        {
            self.silentFailure = silentFailure
            self.interactiveFailure = interactiveFailure
            self.promptFreeServices = Set(promptFreeBrowser?.safeStorageLabels.map(\.service) ?? [])
        }

        var silentQueries: Int {
            self.lock.withLock { self.silent }
        }

        var interactiveQueries: Int {
            self.lock.withLock { self.interactive }
        }

        func lookup(_ service: String, _ account: String, _ allowInteraction: Bool) -> (OSStatus, String?) {
            self.lock.withLock {
                if self.promptFreeServices.contains(service) {
                    return (errSecSuccess, "synthetic-safe-storage-password")
                }
                guard allowInteraction else {
                    self.silent += 1
                    return (self.silentFailure, nil)
                }
                self.interactive += 1
                if let interactiveFailure = self.interactiveFailure { return (interactiveFailure, nil) }
                return (errSecSuccess, "synthetic-safe-storage-password")
            }
        }
    }

    private func auditProvider(
        interaction: ProviderInteraction,
        preflight: KeychainAccessPreflight.Outcome) throws -> Int
    {
        let browsers: [Browser] = [.chrome, .chromeDev, .edge, .brave, .braveOrigin]
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        for browser in browsers {
            let relative = try #require(browser.chromiumProfileRelativePath)
            let directory = home.appendingPathComponent("Library/Application Support/\(relative)/Default/Network")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var db: OpaquePointer?
            #expect(sqlite3_open(directory.appendingPathComponent("Cookies").path, &db) == SQLITE_OK)
            #expect(sqlite3_exec(
                db,
                "CREATE TABLE cookies (host_key TEXT); INSERT INTO cookies VALUES ('.mimo.mi.com')",
                nil,
                nil,
                nil) == SQLITE_OK)
            sqlite3_close(db)
        }
        let detection = BrowserDetection(
            homeDirectory: home.path,
            cacheTTL: 0,
            now: Date.init,
            fileExists: { path in
                browsers.contains { path == "/Applications/\($0.appBundleName).app" }
                    || FileManager.default.fileExists(atPath: path)
            },
            directoryContents: { try? FileManager.default.contentsOfDirectory(atPath: $0) },
            applicationURLs: { [] },
            profileAccessIssue: { _ in nil })
        let keychain = FakeKeychain()
        try self.withFakeKeychain {
            try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in preflight } operation: {
                try BrowserCookieAccessGate.withExplicitRetry {
                    try ProviderInteractionContext.$current.withValue(interaction) {
                        _ = try Array(MiMoCookieImporter.importSessions(
                            browserDetection: detection,
                            loadRecords: { browser, _, _ in
                                guard browser.usesKeychainForCookieDecryption,
                                      BrowserCookieAccessGate.shouldAttempt(browser)
                                else { return [] }
                                // Replace the credential read, retaining the production gate and SweetCookieKit's
                                // actual label selection and interactive escalation. No real Keychain call occurs.
                                do {
                                    _ = try Self.readKey(for: browser, keychain: keychain)
                                    BrowserCookieAccessGate.recordAllowed(for: browser)
                                    let store = BrowserCookieStore(
                                        browser: browser,
                                        profile: .init(id: browser.rawValue, name: "Synthetic"),
                                        kind: .network,
                                        label: browser.displayName,
                                        databaseURL: nil)
                                    let records = ["mimo-mi-st_serviceToken", "userId"].map { name in
                                        BrowserCookieRecord(
                                            domain: name == "userId" ? ".mi.com" : "mimo.mi.com",
                                            name: name,
                                            path: "/",
                                            value: "synthetic-session",
                                            expires: nil,
                                            isSecure: true,
                                            isHTTPOnly: true)
                                    }
                                    return [BrowserCookieStoreRecords(store: store, records: records)]
                                } catch {
                                    BrowserCookieAccessGate.recordIfNeeded(error)
                                }
                                return []
                            },
                            loadStores: { _ in [] }))
                    }
                }
            }
        }
        return keychain.interactiveQueries
    }

    private func withFakeKeychain<T>(_ operation: () throws -> T) rethrows -> T {
        BrowserCookieAccessGate.resetForTesting()
        ChromeCookieImporter.resetSafeStorageKeyCacheForTesting()
        let wasDisabled = BrowserCookieKeychainAccessGate.isDisabled
        let promptHandler = BrowserCookieKeychainPromptHandler.handler
        BrowserCookieKeychainAccessGate.isDisabled = false
        BrowserCookieKeychainPromptHandler.handler = nil
        defer {
            BrowserCookieKeychainAccessGate.isDisabled = wasDisabled
            BrowserCookieKeychainPromptHandler.handler = promptHandler
            BrowserCookieAccessGate.resetForTesting()
            ChromeCookieImporter.resetSafeStorageKeyCacheForTesting()
        }
        return try KeychainAccessGate.withTaskOverrideForTesting(false, operation: operation)
    }

    private static func readKey(for browser: Browser, keychain: FakeKeychain) throws -> Data {
        try BrowserCookieAccessGate.withRecordReadInteractionPolicy {
            do {
                return try ChromeCookieImporter.chromeSafeStorageKey(for: browser, passwordLookup: keychain.lookup)
            } catch let error as ChromeCookieImporter.ImportError {
                throw BrowserCookieError.mapChromeError(error, browser: browser)
            }
        }
    }

    @Test(arguments: [Browser.brave, .braveOrigin, .claudeDesktop, .chromeDev])
    func `unrelated and partitioned rows never request a Safe Storage key`(browser: Browser) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let database = home.appendingPathComponent("Cookies")
        var db: OpaquePointer?
        #expect(sqlite3_open(database.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        #expect(sqlite3_exec(
            db,
            ChromiumCookieFixture.schema +
                "INSERT INTO cookies VALUES ('aliyun.com', 'session', '/', 0, 1, 1, '', X'763130', " +
                "'https://other.example', 1, 0); " +
                ChromiumCookieFixture.insert +
                " ('unrelated.example', 'session', '/', 0, 1, 1, '', X'763130'), " +
                "('platform.minimax.cn.evil.example', 'session', '/', 0, 1, 1, '', X'763130'), " +
                "('kimi.com', 'session', '/', 0, 1, 1, '', X'763130'), " +
                "('store.mi.com', 'session', '/', 0, 1, 1, '', X'763130'), " +
                "('platform.xiaomimimo.com', 'session', '/', 0, 1, 1, '', X'763130'), " +
                "('evilaliyun.com', 'session', '/', 0, 1, 1, '', X'763130'), " +
                "('notalibabacloud.com', 'session', '/', 0, 1, 1, '', X'763130'), " +
                "('notminimax.cn', 'session', '/', 0, 1, 1, '', X'763130'), " +
                "('cloud.siliconflow.cn.evil.example', 'session', '/', 0, 1, 1, '', X'763130'), " +
                "('notsiliconflow.cn', 'session', '/', 0, 1, 1, '', X'763130')",
            nil,
            nil,
            nil) == SQLITE_OK)
        let store = BrowserCookieStore(
            browser: browser,
            profile: .init(id: home.path, name: "Synthetic"),
            kind: .network,
            label: "Synthetic Brave",
            databaseURL: database)
        let client = BrowserCookieClient(configuration: .init(homeDirectories: [home]))
        try self.withFakeKeychain {
            // If host filtering ever reaches Safe Storage, fail before any real credential read.
            BrowserCookieKeychainAccessGate.isDisabled = true
            try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                try ProviderInteractionContext.$current.withValue(.background) {
                    for query in [
                        AliyunOneConsoleCookieImporter.cookieQuery(domains: ["aliyun.com", "alibabacloud.com"]),
                        MiMoCookieImporter.cookieQuery,
                        MiniMaxCookieImporter.cookieQuery,
                        BrowserCookieQuery(domains: ["cloud.siliconflow.cn", "siliconflow.cn"], domainMatch: .exact),
                    ] {
                        let records = try client.codexBarRecords(matching: query, in: store)
                        #expect(records.isEmpty)
                    }
                }
            }
        }
    }

    @Test
    func `MiniMax cookies include current and legacy hosts without admitting lookalikes`() {
        let query = MiniMaxCookieImporter.cookieQuery
        for domain in [
            ".minimax.cn", "platform.minimax.cn", "www.minimax.cn", "account.minimax.cn",
            ".minimaxi.com", "platform.minimax.io", "account.minimax.io",
        ] {
            #expect(BrowserCookieDomainMatcher.matches(
                domain: domain,
                patterns: query.domains,
                match: query.domainMatch))
        }
        for domain in ["notminimax.cn", "minimax.cn.example.com", "platform.minimax.io.evil.example"] {
            #expect(!BrowserCookieDomainMatcher.matches(
                domain: domain,
                patterns: query.domains,
                match: query.domainMatch))
        }
    }

    @Test
    func `every provider browser order keeps background key reads noninteractive`() {
        let keychain = FakeKeychain()
        self.withFakeKeychain {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                ProviderInteractionContext.$current.withValue(.background) {
                    BrowserCookieAccessGate.withExplicitRetry {
                        for descriptor in ProviderDescriptorRegistry.all {
                            for browser in descriptor.metadata.browserCookieOrder ?? []
                                where browser.usesKeychainForCookieDecryption
                            {
                                #expect(BrowserCookieAccessGate.shouldAttempt(browser))
                                #expect(throws: BrowserCookieError.self) {
                                    try Self.readKey(for: browser, keychain: keychain)
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(keychain.interactiveQueries == 0)
    }

    private final class NativeBrowserFixture: @unchecked Sendable {
        let home: URL
        let detection: BrowserDetection
        let keychain = FakeKeychain(promptFreeBrowser: .chrome)
        let reads = LockIsolated<[Browser]>([])
        let validated = LockIsolated<[String]>([])
        let events = LockIsolated<[String]>([])

        init() throws {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            self.home = home
            let key = try ChromeCookieImporter.chromeSafeStorageKey(
                for: .chrome, passwordLookup: FakeKeychain(promptFreeBrowser: .chrome).lookup)
            ChromeCookieImporter.resetSafeStorageKeyCacheForTesting()
            for browser in [Browser.chrome, .brave] {
                let relative = try #require(browser.chromiumProfileRelativePath)
                let directory = home.appendingPathComponent("Library/Application Support/\(relative)/Default/Network")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var db: OpaquePointer?
                #expect(sqlite3_open(directory.appendingPathComponent("Cookies").path, &db) == SQLITE_OK)
                defer { sqlite3_close(db) }
                #expect(try sqlite3_exec(
                    db,
                    ChromiumCookieFixture.schema +
                        [
                            ("venice.ai", "__session"),
                            ("grok.com", "sso"),
                            ("replicate.com", "sessionid"),
                            ("github.com", "user_session"),
                            ("admin.mistral.ai", "ory_session_fixture"),
                            ("minimax.io", "HERTZ-SESSION"),
                        ].map { domain, name in
                            let encrypted = try Self.encrypt(browser.rawValue, domain: domain, key: key)
                            return "\(ChromiumCookieFixture.insert) ('\(domain)', '\(name)', '/', 0, 1, 1, " +
                                "'', X'\(encrypted)');"
                        }.joined(),
                    nil,
                    nil,
                    nil) == SQLITE_OK)
            }
            self.detection = BrowserDetection(
                homeDirectory: home.path,
                cacheTTL: 0,
                now: Date.init,
                fileExists: { path in
                    [Browser.chrome, .brave].contains { path == "/Applications/\($0.appBundleName).app" }
                        || (path.hasPrefix(home.path) && FileManager.default.fileExists(atPath: path))
                },
                directoryContents: { try? FileManager.default.contentsOfDirectory(atPath: $0) },
                applicationURLs: { [] },
                profileAccessIssue: { _ in nil })
        }

        deinit { try? FileManager.default.removeItem(at: self.home) }

        func records(_ browser: Browser, _ query: BrowserCookieQuery, _ logger: ((String) -> Void)?) throws
            -> [BrowserCookieStoreRecords]
        {
            let client = BrowserCookieClient(configuration: .init(homeDirectories: [self.home]))
            // Safari advertises a placeholder store even when this synthetic home has no Safari database.
            let stores = try client.codexBarStores(for: browser).filter { $0.databaseURL != nil }
            guard !stores.isEmpty else { return [] }
            self.reads.setValue(self.reads.value + [browser])
            self.events.setValue(self.events.value + ["read:\(browser.rawValue)"])
            return try stores.map { store in
                let records = try ChromeCookieImporter.loadCookies(
                    from: store,
                    matchingDomains: query.domains,
                    domainMatch: query.domainMatch,
                    safeStorageKey: { try BrowserCookiePromptContractTests.readKey(for: $0, keychain: self.keychain) })
                return BrowserCookieStoreRecords(
                    store: store, records: records.map(BrowserCookieClient.makeBrowserCookieRecord))
            }
        }

        private static func encrypt(_ value: String, domain: String, key: Data) throws -> String {
            let plaintext = Data(SHA256.hash(data: Data(domain.utf8))) + Data(value.utf8)
            let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
            var output = Data(count: plaintext.count + kCCBlockSizeAES128)
            let capacity = output.count
            var written = 0
            let result = output.withUnsafeMutableBytes { out in
                plaintext.withUnsafeBytes { input in
                    key.withUnsafeBytes { key in
                        iv.withUnsafeBytes { iv in
                            CCCrypt(
                                CCOperation(kCCEncrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                key.baseAddress,
                                kCCKeySizeAES128,
                                iv.baseAddress,
                                input.baseAddress,
                                plaintext.count,
                                out.baseAddress,
                                capacity,
                                &written)
                        }
                    }
                }
            }
            try #require(result == kCCSuccess)
            return (Data("v10".utf8) + output.prefix(written)).map { String(format: "%02x", $0) }.joined()
        }

        func accepts(_ header: String, rejectingChrome: Bool) -> Bool {
            self.validated.setValue(self.validated.value + [header])
            self.events.setValue(self.events.value + ["validate:\(header)"])
            return !rejectingChrome || header.contains("brave")
        }
    }

    @Test(arguments: [UsageProvider.venice, .grok, .replicate, .copilot, .mistral])
    func `native loaders leave Brave cold after a valid Chrome session`(provider: UsageProvider) async throws {
        try await self.auditNativeLoader(provider, rejectingChrome: false)
    }

    @Test(arguments: [KeychainAccessPreflight.Outcome.allowed, .interactionRequired])
    func `MiniMax automatic reimport stays prompt free and stops at the validated session`(
        preflight: KeychainAccessPreflight.Outcome) throws
    {
        try self.withFakeKeychain {
            let fixture = try NativeBrowserFixture()
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in preflight } operation: {
                ProviderInteractionContext.$current.withValue(.background) {
                    let header = try? MiniMaxCookieImporter.sessionCandidates(
                        browserDetection: fixture.detection,
                        loadRecords: { browser, query, logger in
                            guard BrowserCookieAccessGate.shouldAttempt(browser) else { return [] }
                            return try fixture.records(browser, query, logger)
                        }).first(where: { fixture.accepts($0.cookieHeader, rejectingChrome: false) })?.cookieHeader
                    #expect(header == (preflight == .allowed ? "HERTZ-SESSION=chrome" : nil))
                }
            }
            #expect(fixture.reads.value == (preflight == .allowed ? [.chrome] : []))
            #expect(fixture.keychain.interactiveQueries == 0)
        }
    }

    @Test(arguments: [UsageProvider.venice, .grok, .replicate, .copilot, .mistral])
    func `native loaders reach Brave only after rejecting Chrome`(provider: UsageProvider) async throws {
        try await self.auditNativeLoader(provider, rejectingChrome: true)
    }

    private func auditNativeLoader(_ provider: UsageProvider, rejectingChrome: Bool) async throws {
        BrowserCookieAccessGate.resetForTesting()
        ChromeCookieImporter.resetSafeStorageKeyCacheForTesting()
        let wasDisabled = BrowserCookieKeychainAccessGate.isDisabled
        let promptHandler = BrowserCookieKeychainPromptHandler.handler
        BrowserCookieKeychainAccessGate.isDisabled = false
        BrowserCookieKeychainPromptHandler.handler = nil
        defer {
            BrowserCookieKeychainAccessGate.isDisabled = wasDisabled
            BrowserCookieKeychainPromptHandler.handler = promptHandler
            BrowserCookieAccessGate.resetForTesting()
            ChromeCookieImporter.resetSafeStorageKeyCacheForTesting()
        }
        let fixture = try NativeBrowserFixture()
        try await KeychainCacheStore.withServiceOverrideForTesting("native-cookie-fixture-\(UUID().uuidString)") {
            try await KeychainCacheStore.withImplicitTestStoreForTesting {
                try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(fixture.home) {
                    try await KeychainAccessGate.withTaskOverrideForTesting(false) {
                        try await KeychainAccessPreflight
                            .withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                                try await ProviderInteractionContext.$current.withValue(.userInitiated) {
                                    try await BrowserCookieAccessGate.withExplicitRetry {
                                        try await Self.fetchNative(
                                            provider,
                                            fixture: fixture,
                                            rejectingChrome: rejectingChrome)
                                    }
                                }
                            }
                    }
                }
            }
        }
        #expect(fixture.reads.value == (rejectingChrome ? [.chrome, .brave] : [.chrome]))
        #expect(fixture.keychain.interactiveQueries == (rejectingChrome ? 1 : 0))
        #expect(fixture.validated.value.last?.contains(rejectingChrome ? "brave" : "chrome") == true)
        if rejectingChrome {
            let validation = try #require(fixture.events.value.firstIndex { $0.hasPrefix("validate:") })
            let braveRead = try #require(fixture.events.value.firstIndex(of: "read:brave"))
            #expect(validation < braveRead)
        }
    }

    private static func fetchNative(
        _ provider: UsageProvider,
        fixture: NativeBrowserFixture,
        rejectingChrome: Bool) async throws
    {
        let usage = UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date())
        let context = ProviderFetchContext(
            runtime: .app,
            sourceMode: .web,
            includeCredits: false,
            webTimeout: 10,
            webDebugDumpHTML: false,
            verbose: false,
            env: [:],
            settings: nil,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: fixture.detection),
            browserDetection: fixture.detection)
        switch provider {
        case .venice:
            _ = try await VeniceWebFetchStrategy(
                usageLoader: { header in
                    guard fixture.accepts(header, rejectingChrome: rejectingChrome) else {
                        throw VeniceUsageError.invalidCredentials
                    }
                    return usage
                },
                sessionLoader: { try VeniceCookieImporter.sessionCandidates(
                    browserDetection: $0, loadRecords: fixture.records) }).fetch(context)
        case .grok:
            let candidates = try GrokCookieImporter.sessionCandidates(
                browserDetection: fixture.detection, loadRecords: fixture.records)
            _ = try await GrokWebFetchStrategy.fetchFirstValidCookieSession(candidates) { header in
                guard fixture.accepts(header, rejectingChrome: rejectingChrome) else {
                    throw GrokWebBillingError.requestFailed(401, "synthetic expired session")
                }
                return GrokWebBillingSnapshot(usedPercent: 10, resetsAt: nil)
            }
        case .replicate:
            _ = try await ReplicateWebFetchStrategy(
                usageLoader: { header in
                    guard fixture.accepts(header, rejectingChrome: rejectingChrome) else {
                        throw ProviderFetchClassifiedError(kind: .authenticationExpired, message: "synthetic")
                    }
                    return usage
                },
                sessionLoader: { detection in
                    try AnySequence(ReplicateCookieImporter.sessionCandidates(
                        browserDetection: detection, loadRecords: fixture.records).lazy.map {
                        ReplicateResolvedSession(cookieHeader: $0.cookieHeader, sourceLabel: $0.sourceLabel)
                    })
                },
                cacheLoader: { .authoritative(nil) },
                cacheWriter: { _, _ in }).fetch(context)
        case .copilot, .mistral:
            let transport = ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                let isUsage = provider == .copilot ? url.query != nil : url.path == "/api/billing/v2/usage"
                let accepted = !isUsage || fixture.accepts(
                    request.value(forHTTPHeaderField: "Cookie") ?? "", rejectingChrome: rejectingChrome)
                let code = isUsage ? (accepted ? 200 : 401) : 404
                let body = provider == .copilot ? #"{"budgets":[],"has_next_page":false}"# : """
                {"completion":{"models":{}},"ocr":{"models":{}},"connectors":{"models":{}},
                 "libraries_api":{"pages":{"models":{}},"tokens":{"models":{}}},
                 "fine_tuning":{"training":{},"storage":{}},"audio":{"models":{}},"vibe_usage":0,
                 "date":"2026-02-01T00:00:00Z","previous_month":"2026-01","next_month":"2026-03",
                 "start_date":"2026-02-01T00:00:00Z","end_date":"2026-02-28T23:59:59.999Z",
                 "currency":"USD","currency_symbol":"$","prices":[]}
                """
                return try (Data(body.utf8), #require(HTTPURLResponse(
                    url: url, statusCode: code, httpVersion: nil, headerFields: nil)))
            }
            if provider == .copilot {
                CookieHeaderCache.clear(provider: .copilot)
                var fetcher = CopilotBudgetWebFetcher(browserDetection: fixture.detection, transport: transport)
                fetcher.sessionLoader = { try CopilotGitHubCookieImporter.sessionCandidates(
                    browserDetection: $0, loadRecords: fixture.records) }
                _ = try await fetcher.fetchBudgetWindows()
            } else {
                let candidates = try MistralCookieImporter.sessionCandidates(
                    browserDetection: fixture.detection, loadRecords: fixture.records)
                _ = try await MistralWebFetchStrategy.fetchUsageFromSessions(
                    candidates, timeout: 10, transport: transport)
            }
        default:
            Issue.record("Unexpected native provider")
        }
    }

    @Test(arguments: [Browser.brave, .braveOrigin, .claudeDesktop])
    func `prompt free reads preserve the allowance and nested imports share it`(browser: Browser) throws {
        let keychain = FakeKeychain(promptFreeBrowser: .chrome)
        try self.withFakeKeychain {
            try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                try ProviderInteractionContext.$current.withValue(.userInitiated) {
                    try BrowserCookieAccessGate.withExplicitRetry {
                        _ = try Self.readKey(for: .chrome, keychain: keychain)
                        #expect(keychain.interactiveQueries == 0)
                        try BrowserCookieAccessGate.withExplicitRetry {
                            _ = try Self.readKey(for: browser, keychain: keychain)
                        }
                        #expect(keychain.interactiveQueries == 1)
                        #expect(throws: BrowserCookieError.self) { try Self.readKey(for: .arc, keychain: keychain) }
                        #expect(throws: BrowserCookieError.self) { try Self.readKey(for: .edge, keychain: keychain) }
                    }
                }
            }
        }
        #expect(keychain.interactiveQueries == 1)
    }

    @Test
    func `a Muse denial cannot prolong an expired browser cooldown`() {
        BrowserCookieAccessGate.withIsolatedStateForTesting {
            self.withFakeKeychain {
                let now = Date(timeIntervalSince1970: 1_700_000_000)
                BrowserCookieAccessGate.recordCredentialDenial(service: MuseCredentials.keychainService, now: now)
                BrowserCookieAccessGate.recordDenied(for: .chrome, now: now.addingTimeInterval(-7 * 60 * 60))
                #expect(!BrowserCookieAccessGate.hasActiveDenial(for: .chrome, now: now))
                ProviderInteractionContext.$current.withValue(.userInitiated) {
                    BrowserCookieAccessGate.withExplicitRetry {
                        #expect(BrowserCookieAccessGate.shouldAttempt(.chrome, now: now))
                        #expect(!BrowserCookieAccessGate.claimCredentialRead(
                            service: MuseCredentials.keychainService, now: now))
                    }
                }
            }
        }
    }

    @Test(arguments: [false, true])
    func `Muse and browser reads share the manual action allowance`(museFirst: Bool) throws {
        let keychain = FakeKeychain()
        let museReads = LockIsolated(0)
        let read: @Sendable ([String: Any]) -> (OSStatus, Data?) = { query in
            #expect(query[kSecUseAuthenticationUI as String] == nil)
            museReads.setValue(museReads.value + 1)
            return (errSecSuccess, Data(#"{"access_token":"dca:fixture-shared"}"#.utf8))
        }
        try BrowserCookieAccessGate.withIsolatedStateForTesting {
            try self.withFakeKeychain {
                try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { service, _ in
                    service == MuseCredentials.keychainService ? .interactionRequired : .allowed
                } operation: {
                    try KeychainPromptHandler.withHandlerForTesting { context in
                        #expect(context.service == MuseCredentials.keychainService)
                    } operation: {
                        try MuseCredentials.$keychainReadOverrideForTesting.withValue(read) {
                            try ProviderInteractionContext.$current.withValue(.userInitiated) {
                                try BrowserCookieAccessGate.withExplicitRetry {
                                    let muse = {
                                        try MuseCredentials.accessToken(
                                            environment: [:],
                                            homeDirectory: URL(fileURLWithPath: "/synthetic/muse-budget"))
                                    }
                                    if museFirst {
                                        #expect(try muse() == "dca:fixture-shared")
                                        #expect(throws: BrowserCookieError.self) {
                                            try Self.readKey(for: .chrome, keychain: keychain)
                                        }
                                    } else {
                                        _ = try Self.readKey(for: .chrome, keychain: keychain)
                                        #expect(throws: MuseUsageError.keychainAccessNotGranted) { try muse() }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(museReads.value == (museFirst ? 1 : 0))
        #expect(keychain.interactiveQueries == (museFirst ? 0 : 1))
    }

    @Test
    func `a failed background read does not impose a denial cooldown`() throws {
        let keychain = FakeKeychain()
        try self.withFakeKeychain {
            try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                ProviderInteractionContext.$current.withValue(.background) {
                    do {
                        _ = try Self.readKey(for: .chrome, keychain: keychain)
                        Issue.record("Expected a no-UI read failure")
                    } catch {
                        BrowserCookieAccessGate.recordIfNeeded(error)
                    }
                }
                #expect(!BrowserCookieAccessGate.hasActiveDenial(for: .chrome))
                try ProviderInteractionContext.$current.withValue(.userInitiated) {
                    try BrowserCookieAccessGate.withExplicitRetry {
                        _ = try Self.readKey(for: .chrome, keychain: keychain)
                    }
                }
            }
        }
        #expect(keychain.interactiveQueries == 1)
    }

    @Test(arguments: [Browser.chrome, .braveOrigin, .claudeDesktop, .chromeDev])
    func `an actual interactive denial blocks the next manual action`(browser: Browser) {
        let keychain = FakeKeychain(interactiveFailure: errSecAuthFailed)
        self.withFakeKeychain {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                ProviderInteractionContext.$current.withValue(.userInitiated) {
                    BrowserCookieAccessGate.withExplicitRetry {
                        _ = try? Self.readKey(for: browser, keychain: keychain)
                    }
                    #expect(BrowserCookieAccessGate.hasActiveDenial(for: browser))
                    BrowserCookieAccessGate.withExplicitRetry {
                        #expect(!BrowserCookieAccessGate.shouldAttempt(browser))
                        #expect(!BrowserCookieAccessGate.shouldAttempt(.brave))
                        _ = try? Self.readKey(for: browser, keychain: keychain)
                    }
                }
            }
        }
        #expect(keychain.interactiveQueries == 1)
    }

    @Test
    func `spent allowance still permits cached reads with interaction required metadata`() throws {
        let keychain = FakeKeychain()
        try self.withFakeKeychain {
            try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
                .interactionRequired
            } operation: {
                try ProviderInteractionContext.$current.withValue(.userInitiated) {
                    try BrowserCookieAccessGate.withExplicitRetry {
                        _ = try Self.readKey(for: .chrome, keychain: keychain)
                        #expect(BrowserCookieAccessGate.shouldAttempt(.chrome))
                        _ = try Self.readKey(for: .chrome, keychain: keychain)
                    }
                }
            }
        }
        #expect(keychain.interactiveQueries == 1)
    }

    @Test
    func `acknowledged no UI recovery clears the browser denial`() throws {
        let keychain = FakeKeychain(promptFreeBrowser: .chrome)
        try self.withFakeKeychain {
            BrowserCookieAccessGate.recordDenied(for: .chrome)
            try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                try ProviderInteractionContext.$current.withValue(.userInitiated) {
                    try BrowserCookieAccessGate.withExplicitRetry(bypassingCooldown: true) {
                        _ = try Self.readKey(for: .chrome, keychain: keychain)
                        BrowserCookieAccessGate.recordAllowed(for: .chrome)
                    }
                    #expect(!BrowserCookieAccessGate.hasActiveDenial(for: .chrome))
                    #expect(BrowserCookieAccessGate.shouldAttempt(.chrome))
                }
            }
        }
        #expect(keychain.interactiveQueries == 0)
    }

    @Test
    func `a sibling no UI failure cannot record an interactive denial`() throws {
        try self.withFakeKeychain {
            try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                try ProviderInteractionContext.$current.withValue(.userInitiated) {
                    try BrowserCookieAccessGate.withExplicitRetry {
                        try BrowserCookieAccessGate.withRecordReadInteractionPolicy {
                            if BrowserCookieKeychainAccessGate.isUserInteractionDisallowed {
                                throw BrowserCookieError.accessDenied(browser: .chrome, details: "Synthetic")
                            }
                            // Another read fails while this action's interactive read is still pending.
                            do {
                                try BrowserCookieAccessGate.withRecordReadInteractionPolicy { () throws in
                                    throw BrowserCookieError.accessDenied(browser: .chrome, details: "Synthetic")
                                }
                            } catch {
                                BrowserCookieAccessGate.recordIfNeeded(error)
                            }
                            #expect(!BrowserCookieAccessGate.hasActiveDenial(for: .chrome))
                        }
                        BrowserCookieAccessGate.recordAllowed(for: .chrome)
                        #expect(!BrowserCookieAccessGate.hasActiveDenial(for: .chrome))
                    }
                }
            }
        }
    }

    @Test
    func `concurrent escaped imports share one atomic allowance`() {
        let keychain = FakeKeychain()
        self.withFakeKeychain {
            let read = ProviderInteractionContext.$current.withValue(.userInitiated) {
                BrowserCookieAccessGate.withExplicitRetry {
                    BrowserCookieAccessGate.operationPreservingAccessContext { (browser: Browser) in
                        try KeychainAccessGate.withTaskOverrideForTesting(false) {
                            try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in
                                .allowed
                            } operation: {
                                try Self.readKey(for: browser, keychain: keychain)
                            }
                        }
                    }
                }
            }
            let browsers: [Browser] = [.chrome, .brave, .arc, .edge]
            DispatchQueue.concurrentPerform(iterations: browsers.count) { index in
                _ = try? read(browsers[index])
            }
        }
        #expect(keychain.interactiveQueries == 1)
    }

    @Test @MainActor
    func `settings observation refresh does not inherit interactive permission`() async throws {
        let fixture = CodexBackgroundRefreshCoalescingTests()
        let settings = try fixture.makeSettingsStore(suite: "BrowserCookiePromptContractTests-observation")
        settings.statusChecksEnabled = false
        settings.costUsageEnabled = false
        settings.openAIWebAccessEnabled = false
        let store = fixture.makeStore(settings: settings)
        var observed: [ProviderInteraction] = []
        store._test_providerRefreshOverride = { _ in observed.append(ProviderInteractionContext.current) }
        defer { store._test_providerRefreshOverride = nil }
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await store.refreshForSettingsChange()
        }
        #expect(!observed.isEmpty)
        #expect(observed.allSatisfy { $0 == .background })
    }

    @Test @MainActor
    func `queued settings refresh cannot be promoted by a manual refresh`() {
        var automatic = UsageStore.RequiredRefreshRequest(
            throughGeneration: 1, coalesceProviderRefreshes: false, interaction: .background)
        var manual = UsageStore.RequiredRefreshRequest(
            throughGeneration: 2, coalesceProviderRefreshes: true, interaction: .userInitiated)
        automatic.merge(manual)
        manual.merge(automatic)
        #expect(automatic.interaction == .background)
        #expect(manual.interaction == .background)
    }

    @Test
    func `background automatic provider import never makes interactive queries`() throws {
        #expect(try self.auditProvider(interaction: .background, preflight: .interactionRequired) == 0)
        // Even a stale allowed preflight cannot promote the actual background decryption read to UI.
        #expect(try self.auditProvider(interaction: .background, preflight: .allowed) == 0)
    }

    @Test
    func `manual automatic provider import bounds unauthorized browsers to one prompt`() throws {
        #expect(try self.auditProvider(interaction: .userInitiated, preflight: .interactionRequired) == 1)
    }

    @Test
    func `manual automatic provider import bounds stale preflight grants to one prompt`() throws {
        #expect(try self.auditProvider(interaction: .userInitiated, preflight: .allowed) <= 1)
    }

    @Test
    func `manual retry respects a recent browser denial`() {
        BrowserCookieAccessGate.resetForTesting()
        defer { BrowserCookieAccessGate.resetForTesting() }
        let now = Date()
        BrowserCookieAccessGate.recordDenied(for: .brave, now: now)
        KeychainAccessGate.withTaskOverrideForTesting(false) {
            KeychainAccessPreflight
                .withCheckGenericPasswordOverrideForTesting { _, _ in .interactionRequired } operation: {
                    BrowserCookieAccessGate.withExplicitRetry {
                        ProviderInteractionContext.$current.withValue(.userInitiated) {
                            #expect(!BrowserCookieAccessGate.shouldAttempt(.brave, now: now.addingTimeInterval(1)))
                        }
                    }
                }
        }
    }
}

extension BrowserCookiePromptContractTests {
    @Test(arguments: [errSecUserCanceled, OSStatus(CSSMERR_CSP_USER_CANCELED)], [false, true])
    func `cancelling Opera blocks further Chromium reads in the same manual action`(
        status: OSStatus, interactive: Bool)
    {
        let keychain = interactive ? FakeKeychain(interactiveFailure: status) : FakeKeychain(silentFailure: status)
        let failures = BrowserCookieAccessGate.AccessFailureCollector()
        self.withFakeKeychain {
            KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { _, _ in .allowed } operation: {
                ProviderInteractionContext.$current.withValue(.userInitiated) {
                    BrowserCookieAccessGate.withExplicitRetry(bypassingCooldown: true) {
                        _ = failures.observe {
                            #expect {
                                _ = try Self.readKey(for: .opera, keychain: keychain)
                            } throws: { error in
                                guard case BrowserCookieError.keychainCancelled(.opera, _) = error else { return false }
                                return true
                            }
                        }
                        #expect(failures.classifiedError?.kind == .permissionDenied)
                        #expect(!BrowserCookieAccessGate.claimCredentialRead(service: "synthetic"))
                        #expect(!BrowserCookieAccessGate.shouldAttempt(.chrome))
                        #expect(!BrowserCookieAccessGate.shouldAttempt(.opera))
                    }
                    #expect(keychain.silentQueries == (interactive ? 2 : 1))
                    #expect(keychain.interactiveQueries == (interactive ? 1 : 0))
                    #expect(BrowserCookieAccessGate.hasActiveDenial(for: .opera))
                    BrowserCookieAccessGate.withExplicitRetry {
                        #expect(!BrowserCookieAccessGate.shouldAttempt(.opera))
                        #expect(!BrowserCookieAccessGate.shouldAttempt(.chrome))
                    }
                    BrowserCookieAccessGate.withExplicitRetry(bypassingCooldown: true) {
                        #expect(BrowserCookieAccessGate.shouldAttempt(.opera))
                    }
                }
            }
        }
    }
}

/// Cooldown resets in one suite must not erase another suite's denial state.
struct BrowserCookiePromptFixtures: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool {
        true
    }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void) async throws
    {
        try await BrowserCookieAccessGate.withIsolatedStateForTesting {
            try await function()
        }
    }
}
