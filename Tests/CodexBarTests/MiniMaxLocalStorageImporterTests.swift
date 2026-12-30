import Foundation
import SweetCookieKit
import Testing
@testable import CodexBarCore

struct MiniMaxLocalStorageImporterTests {
    @Test(arguments: ChromiumLocalStorageDiscovery.defaultBrowsers)
    func `discovers each storage fallback across the Chromium catalog`(browser: Browser) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("minimax-storage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try #require(ChromiumProfileLocator.roots(for: [browser], homeDirectories: [home]).first)
        let profile = root.url.appendingPathComponent("Default")
        let databaseName = "https_platform.minimax.io_0.indexeddb.leveldb"
        for path in ["Local Storage/leveldb", "Session Storage", "IndexedDB/\(databaseName)"] {
            try FileManager.default.createDirectory(
                at: profile.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let detection = BrowserDetection(homeDirectory: home.path)
        let fixtures: [(ChromiumLocalStorageDiscovery.Storage, String, String)] = [
            (.localStorage, "Local Storage/leveldb", ""),
            (.sessionStorage, "Session Storage", " (Session Storage)"),
            (MiniMaxLocalStorageImporter.indexedDBStorage, "IndexedDB/\(databaseName)", " (IndexedDB)"),
        ]
        for (storage, path, suffix) in fixtures {
            let candidates = MiniMaxLocalStorageImporter.storageCandidates(
                browserDetection: detection, storage: storage, homeDirectories: [home])
            #expect(candidates.map { $0.url.resolvingSymlinksInPath().path } == [
                profile.appendingPathComponent(path).resolvingSymlinksInPath().path,
            ])
            #expect(candidates.map(\.label) == ["\(root.labelPrefix) Default\(suffix)"])
        }
    }

    @Test
    func `IndexedDB discovery keeps only MiniMax origins in supported profiles`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("minimax-indexeddb-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let allowed = [
            "https_platform.minimax.io_0", "https_www.minimax.io_0", "https_minimax.io_0",
            "https_platform.minimax.cn_0", "https_www.minimax.cn_0", "https_minimax.cn_0",
            "https_platform.minimaxi.com_0", "https_www.minimaxi.com_0", "https_minimaxi.com_0",
        ].map { "\($0).indexeddb.leveldb" }
        let excluded = [
            "https_other.example_0.indexeddb.leveldb",
            "https_minimax.io.evil_0.indexeddb.leveldb",
            "https_minimax.io_0.indexeddb.blob",
            ".https_minimax.io_0.indexeddb.leveldb",
        ]
        for profile in ["Default", "Profile 2", "user-work", "Guest Profile", ".hidden"] {
            for database in allowed + excluded {
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent("\(profile)/IndexedDB/\(database)"),
                    withIntermediateDirectories: true)
            }
        }
        let nonDirectory = root.appendingPathComponent("Default/IndexedDB/https_minimax.io_1.indexeddb.leveldb")
        try Data().write(to: nonDirectory)
        let candidates = ChromiumLocalStorageDiscovery.profileCandidates(
            root: root, labelPrefix: "Fixture", storage: MiniMaxLocalStorageImporter.indexedDBStorage)
        #expect(candidates.count == 27)
        #expect(Set(candidates.map(\.url.lastPathComponent)) == Set(allowed))
        #expect(candidates.map(\.label) == ["Default", "Profile 2", "user-work"].flatMap { profile in
            Array(repeating: "Fixture \(profile) (IndexedDB)", count: allowed.count)
        })
    }

    @Test
    func `extracts access tokens from JSON preferring long tokens`() {
        let shortToken = String(repeating: "b", count: 24)
        let longToken = String(repeating: "a", count: 72)
        let payload = """
        {"access_token":"\(shortToken)","nested":{"token":"\(longToken)"}}
        """

        let tokens = MiniMaxLocalStorageImporter.extractAccessTokens(from: payload)

        #expect(tokens.contains(longToken))
        #expect(tokens.contains(shortToken) == false)
    }

    @Test
    func `extracts group ID from JSON string`() {
        let payload = """
        {"user":{"groupId":"98765"}}
        """

        let groupID = MiniMaxLocalStorageImporter.extractGroupID(from: payload)

        #expect(groupID == "98765")
    }

    @Test
    func `resolves group ID from JWT claims`() {
        let token = Self.makeJWT(payload: [
            "iss": "minimax",
            "group_id": "12345",
            "pad": String(repeating: "x", count: 80),
        ])

        #expect(MiniMaxLocalStorageImporter.isMiniMaxJWT(token))
        #expect(MiniMaxLocalStorageImporter.groupID(fromJWT: token) == "12345")
    }

    @Test
    func `resolves PascalCase GroupID from JWT without returning GroupName or booleans`() {
        let token = Self.makeJWT(payload: [
            "GroupName": "My Engineering Team",
            "isGroup": false,
            "GroupID": "1845678901234567890",
            "pad": String(repeating: "x", count: 80),
        ])

        #expect(MiniMaxLocalStorageImporter.isMiniMaxJWT(token))
        #expect(MiniMaxLocalStorageImporter.groupID(fromJWT: token) == "1845678901234567890")
    }

    @Test
    func `rejects GroupName and boolean flags when no numeric group ID is present`() {
        let token = Self.makeJWT(payload: [
            "GroupID": false,
            "GroupName": "My Team",
            "isGroup": true,
            "groupType": "personal",
            "pad": String(repeating: "z", count: 80),
        ])

        #expect(MiniMaxLocalStorageImporter.groupID(fromJWT: token) == nil)
        #expect(MiniMaxLocalStorageImporter.extractGroupID(from: #"{"groups":[{"GroupName":"Team 12345"}]}"#) == nil)
    }

    @Test
    func `extracts PascalCase GroupID from JSON ignoring GroupName and booleans`() {
        let payload = """
        {"orgId":"55555","groupName":"My Team","isGroup":false,"user":{"GroupID":1845678901234567890}}
        """

        let groupID = MiniMaxLocalStorageImporter.extractGroupID(from: payload)

        #expect(groupID == "1845678901234567890")
    }

    @Test
    func `preserves numeric 0 and 1 GroupID values while rejecting JSON booleans`() {
        #expect(MiniMaxLocalStorageImporter.extractGroupID(from: #"{"GroupID":0}"#) == "0")
        #expect(MiniMaxLocalStorageImporter.extractGroupID(from: #"{"GroupID":1}"#) == "1")
        #expect(MiniMaxLocalStorageImporter.extractGroupID(from: #"{"GroupID":false}"#) == nil)
        #expect(MiniMaxLocalStorageImporter.extractGroupID(from: #"{"GroupID":true}"#) == nil)
    }

    @Test
    func `rejects non mini max JW ts without signal`() {
        let token = Self.makeJWT(payload: [
            "iss": "other",
            "pad": String(repeating: "y", count: 80),
        ])

        #expect(MiniMaxLocalStorageImporter.isMiniMaxJWT(token) == false)
    }

    @Test
    func `region cookie queries and cache scopes strictly isolate global and china mainland`() {
        let globalQuery = MiniMaxCookieImporter.cookieQuery(for: .global)
        let chinaQuery = MiniMaxCookieImporter.cookieQuery(for: .chinaMainland)

        #expect(globalQuery.domainMatch == .exact)
        #expect(chinaQuery.domainMatch == .exact)
        #expect(Set(globalQuery.domains).isDisjoint(with: Set(chinaQuery.domains)))
        #expect(Set(globalQuery.domains + chinaQuery.domains) == Set(MiniMaxCookieImporter.cookieQuery.domains))

        for host in ["platform.minimax.io", "account.minimax.io", "minimax.io"] {
            #expect(BrowserCookieDomainMatcher.matches(
                domain: host,
                patterns: globalQuery.domains,
                match: globalQuery.domainMatch))
            #expect(!BrowserCookieDomainMatcher.matches(
                domain: host,
                patterns: chinaQuery.domains,
                match: chinaQuery.domainMatch))
        }
        for host in ["platform.minimax.cn", "minimax.cn", "platform.minimaxi.com", "minimaxi.com"] {
            #expect(BrowserCookieDomainMatcher.matches(
                domain: host,
                patterns: chinaQuery.domains,
                match: chinaQuery.domainMatch))
            #expect(!BrowserCookieDomainMatcher.matches(
                domain: host,
                patterns: globalQuery.domains,
                match: globalQuery.domainMatch))
        }

        #expect(MiniMaxAPIRegion.global.cookieCacheScope == nil)
        #expect(MiniMaxAPIRegion.chinaMainland.cookieCacheScope == .providerVariant("minimax.cn"))
        let globalKey = CookieHeaderCache.key(
            for: .minimax,
            scope: MiniMaxAPIRegion.global.cookieCacheScope)
        let chinaKey = CookieHeaderCache.key(
            for: .minimax,
            scope: MiniMaxAPIRegion.chinaMainland.cookieCacheScope)
        #expect(globalKey != chinaKey)
    }

    @Test
    func `region IndexedDB discovery strictly isolates global and china mainland origins`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("minimax-region-idb-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let globalDBs = [
            "https_platform.minimax.io_0.indexeddb.leveldb",
            "https_www.minimax.io_0.indexeddb.leveldb",
            "https_minimax.io_0.indexeddb.leveldb",
        ]
        let chinaDBs = [
            "https_platform.minimax.cn_0.indexeddb.leveldb",
            "https_www.minimax.cn_0.indexeddb.leveldb",
            "https_minimax.cn_0.indexeddb.leveldb",
            "https_platform.minimaxi.com_0.indexeddb.leveldb",
            "https_www.minimaxi.com_0.indexeddb.leveldb",
            "https_minimaxi.com_0.indexeddb.leveldb",
        ]
        for database in globalDBs + chinaDBs {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Default/IndexedDB/\(database)"),
                withIntermediateDirectories: true)
        }

        let globalCandidates = ChromiumLocalStorageDiscovery.profileCandidates(
            root: root,
            labelPrefix: "Fixture",
            storage: MiniMaxLocalStorageImporter.indexedDBStorage(for: .global))
        let chinaCandidates = ChromiumLocalStorageDiscovery.profileCandidates(
            root: root,
            labelPrefix: "Fixture",
            storage: MiniMaxLocalStorageImporter.indexedDBStorage(for: .chinaMainland))

        #expect(Set(globalCandidates.map(\.url.lastPathComponent)) == Set(globalDBs))
        #expect(Set(chinaCandidates.map(\.url.lastPathComponent)) == Set(chinaDBs))
        #expect(Set(MiniMaxAPIRegion.global.localStorageOrigins)
            .isDisjoint(with: Set(MiniMaxAPIRegion.chinaMainland.localStorageOrigins)))
    }

    @Test
    func `effective region honors MiniMax endpoint overrides over default region`() {
        #expect(MiniMaxSettingsReader.effectiveRegion(
            configuredRegion: .global,
            environment: [MiniMaxSettingsReader.hostKey: "platform.minimaxi.com"]) == .chinaMainland)
        #expect(MiniMaxSettingsReader.effectiveRegion(
            configuredRegion: .global,
            environment: [MiniMaxSettingsReader.hostKey: "platform.minimax.cn"]) == .chinaMainland)
        #expect(MiniMaxSettingsReader.effectiveRegion(
            configuredRegion: .chinaMainland,
            environment: [
                MiniMaxSettingsReader.codingPlanURLKey:
                    "https://platform.minimax.io/user-center/payment/coding-plan?cycle_type=3",
            ]) == .global)
        #expect(MiniMaxSettingsReader.effectiveRegion(
            configuredRegion: .global,
            environment: [
                MiniMaxSettingsReader.remainsURLKey:
                    "https://www.minimax.cn/backend/account/token_plan/remains_percent",
            ]) == .chinaMainland)
        #expect(MiniMaxSettingsReader.effectiveRegion(
            configuredRegion: .chinaMainland,
            environment: [MiniMaxSettingsReader.hostKey: "proxy.example.invalid"]) == .chinaMainland)
        #expect(MiniMaxSettingsReader.effectiveRegion(
            configuredRegion: .global,
            environment: [:]) == .global)

        let context = ProviderFetchContext(
            runtime: .app,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 5,
            webDebugDumpHTML: false,
            verbose: false,
            env: [MiniMaxSettingsReader.hostKey: "platform.minimaxi.com"],
            settings: ProviderSettingsSnapshot.make(minimax: .init(cookieSource: .auto, apiRegion: .global)),
            fetcher: UsageFetcher(),
            claudeFetcher: ClaudeUsageFetcher(),
            browserDetection: BrowserDetection())
        #expect(MiniMaxCodingPlanFetchStrategy.effectiveRegion(context: context) == .chinaMainland)
    }

    private static func makeJWT(payload: [String: Any]) -> String {
        let header = ["alg": "none", "typ": "JWT"]
        let headerData = try? JSONSerialization.data(withJSONObject: header)
        let payloadData = try? JSONSerialization.data(withJSONObject: payload)
        let headerPart = self.base64URL(headerData ?? Data())
        let payloadPart = self.base64URL(payloadData ?? Data())
        let signature = String(repeating: "s", count: 32)
        return "\(headerPart).\(payloadPart).\(signature)"
    }

    private static func base64URL(_ data: Data) -> String {
        let raw = data.base64EncodedString()
        return raw
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
