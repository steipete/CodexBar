import Foundation
#if os(macOS)
import SweetCookieKit
#endif
import Testing
@testable import CodexBarCore

struct DeepSeekPlatformTokenImporterTests {
    @Test
    func `extracts plain user token`() {
        let token = "browser-user-token-1234567890"
        #expect(DeepSeekPlatformTokenImporter.extractUserToken(from: token) == token)
    }

    @Test
    func `extracts JSON encoded user token`() {
        let token = "browser-user-token-abcdefghij"
        let value = "{\"userToken\":\"\(token)\"}"
        #expect(DeepSeekPlatformTokenImporter.extractUserToken(from: value) == token)
    }

    @Test
    func `extracts DeepSeek value wrapped user token`() {
        let token = "browser-user-token-value-wrapped"
        let value = "{\"value\":\"\(token)\",\"expiresAt\":1234567890}"
        #expect(DeepSeekPlatformTokenImporter.extractUserToken(from: value) == token)
    }

    @Test
    func `does not treat an unrecognized JSON object as a token`() {
        #expect(DeepSeekPlatformTokenImporter.extractUserToken(from: "{\"expiresAt\":1234567890}") == nil)
    }

    @Test
    func `rejects short or whitespace values`() {
        #expect(DeepSeekPlatformTokenImporter.extractUserToken(from: "short") == nil)
        #expect(DeepSeekPlatformTokenImporter.extractUserToken(from: "token with embedded spaces 12345") == nil)
    }

    #if os(macOS)
    @Test
    func `discovers a Chromium session without Chrome`() {
        let localStorage = BrowserLocalStorageAPI { _, browsers, _, _ in
            guard browsers.contains(where: { $0.rawValue == "chromium" }) else { return [] }
            return [.init(
                id: "chromium:Default",
                label: "Chromium Default",
                entries: [.init(key: "userToken", value: "synthetic-chromium-platform-token")])]
        }
        let tokens = DeepSeekPlatformTokenImporter.importTokens(
            browserDetection: BrowserDetection(homeDirectory: "/nonexistent/deepseek-test", cacheTTL: 0),
            localStorage: localStorage)
        #expect(tokens.map(\.id) == ["chromium:Default"])
    }

    @Test
    func `imports platform token through browser local storage host API`() {
        let localStorage = BrowserLocalStorageAPI { _, _, _, _ in
            [
                BrowserLocalStorageAPI.Profile(
                    id: "chrome:Profile 2",
                    label: "Chrome — Work",
                    entries: [
                        BrowserLocalStorageAPI.Entry(
                            key: "userToken",
                            value: "browser-user-token-through-host-api"),
                    ]),
            ]
        }

        let tokens = DeepSeekPlatformTokenImporter.importTokens(
            browserDetection: BrowserDetection(cacheTTL: 0),
            localStorage: localStorage)

        #expect(tokens.map(\.id) == ["chrome:Profile 2"])
        #expect(tokens.map(\.sourceLabel) == ["Chrome — Work"])
    }

    @Test
    func `imports Chromium and Helium sessions without Google Chrome installed`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("deepseek-storage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        for browser in [Browser.chromium, .helium] {
            let root = try #require(ChromiumProfileLocator.roots(for: [browser], homeDirectories: [home]).first)
            try Self.seedUserToken(in: root.url)
        }

        let tokens = DeepSeekPlatformTokenImporter.importTokens(
            browserDetection: BrowserDetection(homeDirectory: home.path, cacheTTL: 0),
            localStorage: Self.storageAPI(home: home))

        #expect(tokens.map(\.id) == ["chromium:Default", "helium:Default"])
        #expect(Set(ChromiumLocalStorageDiscovery.defaultBrowsers)
            .isSuperset(of: [Browser.chrome, .chromium, .helium]))
    }

    @Test
    func `a saved Chrome profile selection still wins after the browser allowlist widens`() async {
        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: [
                Self.candidate(id: "chromium:Default", token: "chromium-token"),
                Self.candidate(id: "helium:Default", token: "helium-token"),
                Self.candidate(id: "chrome:Default", token: "chrome-token"),
            ],
            selectedProfileID: "chrome:Default",
            cache: .init(validityTTL: 0),
            validate: { token in
                Self.summary(marker: token == "chrome-token" ? 3 : 1)
            })

        #expect(resolution.profiles.map(\.id) == ["chrome:Default"])
        #expect(resolution.selectedSummary?.todayTokens == 3)
        #expect(resolution.detailedUsageState == .available)
    }

    @Test
    func `a saved Chrome profile selection does not silently switch to another browser`() async {
        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: [
                Self.candidate(id: "chromium:Default", token: "chromium-token"),
                Self.candidate(id: "helium:Default", token: "helium-token"),
            ],
            selectedProfileID: "chrome:Default",
            cache: .init(validityTTL: 0),
            validate: { _ in Self.summary(marker: 1) })

        #expect(resolution.profiles.map(\.id).sorted() == ["chromium:Default", "helium:Default"])
        #expect(resolution.selectedSummary == nil)
        #expect(resolution.detailedUsageState == .profileSelectionRequired)
    }

    private static let fixtureToken = "synthetic-browser-user-token-1234567890"

    private static func storageAPI(home: URL) -> BrowserLocalStorageAPI {
        BrowserLocalStorageAPI { origin, browsers, detection, logger in
            let installed = browsers.browsersWithProfileData(using: detection)
            return ChromiumProfileLocator.roots(for: installed, homeDirectories: [home]).flatMap { root in
                BrowserLocalStorageAPI.loadProfiles(
                    origin: origin,
                    root: root.url,
                    browserID: root.browser.rawValue,
                    labelPrefix: root.labelPrefix,
                    logger: logger)
            }
        }
    }

    /// Writes a minimal Chromium leveldb log holding only the Platform `userToken` entry.
    private static func seedUserToken(in root: URL) throws {
        let levelDB = root.appendingPathComponent("Default/Local Storage/leveldb")
        try FileManager.default.createDirectory(at: levelDB, withIntermediateDirectories: true)
        let key = Data("_https://platform.deepseek.com\0userToken".utf8)
        var batch = Data(repeating: 0, count: 8)
        batch.append(contentsOf: [1, 0, 0, 0])
        batch.append(1)
        batch.append(UInt8(key.count))
        batch.append(key)
        let encoded = Data([1]) + Data(self.fixtureToken.utf8)
        batch.append(UInt8(encoded.count))
        batch.append(encoded)
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in Data([1]) + batch {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (crc & 1 == 1 ? 0x82F6_3B78 : 0)
            }
        }
        crc = ~crc
        var masked = (((crc >> 15) | (crc << 17)) &+ 0xA282_EAD8).littleEndian
        var record = Data()
        withUnsafeBytes(of: &masked) { record.append(contentsOf: $0) }
        var length = UInt16(batch.count).littleEndian
        withUnsafeBytes(of: &length) { record.append(contentsOf: $0) }
        record.append(1)
        record.append(batch)
        try record.write(to: levelDB.appendingPathComponent("000003.log"))
    }
    #endif

    @Test
    func `multiple profiles expose only server accepted sessions`() async {
        let candidates = [
            Self.candidate(id: "profile-1", token: "valid-1"),
            Self.candidate(id: "profile-2", token: "expired"),
            Self.candidate(id: "profile-3", token: "valid-3"),
        ]

        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            cache: .init(validityTTL: 0),
            validate: { token in
                guard token != "expired" else { throw DeepSeekUsageError.invalidPlatformToken }
                return Self.summary(marker: token == "valid-1" ? 1 : 3)
            })

        #expect(resolution.profiles.map(\.id) == ["profile-1", "profile-3"])
        #expect(resolution.selectedSummary == nil)
        #expect(resolution.detailedUsageState == .profileSelectionRequired)
    }

    @Test
    func `single accepted profile is selected automatically`() async {
        let candidates = [
            Self.candidate(id: "profile-1", token: "expired-1"),
            Self.candidate(id: "profile-2", token: "valid-2"),
            Self.candidate(id: "profile-3", token: "expired-3"),
        ]

        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            cache: .init(validityTTL: 0),
            validate: { token in
                guard token == "valid-2" else { throw DeepSeekUsageError.invalidPlatformToken }
                return Self.summary(marker: 2)
            })

        #expect(resolution.profiles.map(\.id) == ["profile-2"])
        #expect(resolution.selectedSummary?.todayTokens == 2)
        #expect(resolution.detailedUsageState == .available)
    }

    @Test
    func `selected profile preserves its detailed usage state`() async {
        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: [Self.candidate(id: "profile-1", token: "valid-1")],
            cache: .init(validityTTL: 0),
            validate: { _ in Self.summary(marker: 1, state: .notRequested) })

        #expect(resolution.selectedSummary?.todayTokens == 1)
        #expect(resolution.detailedUsageState == .notRequested)
    }

    @Test
    func `explicit selection requirement does not auto select a single accepted profile`() async {
        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: [Self.candidate(id: "profile-1", token: "valid-1")],
            requiresExplicitSelection: true,
            cache: .init(validityTTL: 0),
            validate: { _ in Self.summary(marker: 1) })

        #expect(resolution.profiles.map(\.id) == ["profile-1"])
        #expect(resolution.selectedSummary == nil)
        #expect(resolution.detailedUsageState == .profileSelectionRequired)
    }

    @Test
    func `stored selection chooses one of multiple accepted profiles`() async {
        let candidates = [
            Self.candidate(id: "profile-1", token: "valid-1"),
            Self.candidate(id: "profile-2", token: "valid-2"),
        ]
        let cache = DeepSeekPlatformValidationCache()
        _ = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            cache: cache,
            validate: { token in
                Self.summary(marker: token == "valid-1" ? 1 : 2)
            })

        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            selectedProfileID: "profile-2",
            cache: cache,
            validate: { token in
                Self.summary(marker: token == "valid-1" ? 1 : 2)
            })

        #expect(resolution.profiles.map(\.id) == ["profile-1", "profile-2"])
        #expect(resolution.selectedSummary?.todayTokens == 2)
        #expect(resolution.detailedUsageState == .available)
    }

    @Test
    func `stored selection does not wait for unrelated profile validation`() async {
        let releaseValidation = TestGate()
        defer { releaseValidation.open() }
        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: [
                Self.candidate(id: "profile-1", token: "selected"),
                Self.candidate(id: "profile-2", token: "unselected"),
            ],
            selectedProfileID: "profile-1",
            cache: .init(validityTTL: 0),
            validate: { token in
                if token == "unselected" {
                    await releaseValidation.waitWithTimeout()
                }
                return Self.summary(marker: token == "selected" ? 1 : 2)
            })

        #expect(releaseValidation.isOpen == false)
        #expect(resolution.profiles.map(\.id) == ["profile-1"])
        #expect(resolution.selectedSummary?.todayTokens == 1)
        #expect(resolution.detailedUsageState == .available)
    }

    @Test
    func `expired stored selection does not silently switch to another profile`() async {
        let candidates = [
            Self.candidate(id: "profile-1", token: "expired"),
            Self.candidate(id: "profile-2", token: "valid-2"),
        ]

        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            selectedProfileID: "profile-1",
            cache: .init(validityTTL: 0),
            validate: { token in
                guard token == "valid-2" else { throw DeepSeekUsageError.invalidPlatformToken }
                return Self.summary(marker: 2)
            })

        #expect(resolution.profiles.map(\.id) == ["profile-2"])
        #expect(resolution.selectedSummary == nil)
        #expect(resolution.detailedUsageState == .profileSelectionRequired)
    }

    @Test
    func `temporary validation failure is unavailable rather than signed out`() async {
        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: [Self.candidate(id: "profile-1", token: "maybe-valid")],
            cache: .init(validityTTL: 0),
            validate: { _ in throw DeepSeekUsageError.networkError("offline") })

        #expect(resolution.profiles.isEmpty)
        #expect(resolution.selectedSummary == nil)
        #expect(resolution.detailedUsageState == .unavailable)
    }

    @Test
    func `temporary validation failure keeps a previously accepted profile`() async {
        let candidate = Self.candidate(id: "profile-1", token: "valid-1")
        let cache = DeepSeekPlatformValidationCache(validityTTL: 0)
        _ = await DeepSeekPlatformTokenImporter.resolve(
            candidates: [candidate],
            cache: cache,
            validate: { _ in Self.summary(marker: 1) })

        let resolution = await DeepSeekPlatformTokenImporter.resolve(
            candidates: [candidate],
            cache: cache,
            validate: { _ in throw DeepSeekUsageError.networkError("offline") })

        #expect(resolution.profiles.map(\.id) == ["profile-1"])
        #expect(resolution.selectedSummary == nil)
        #expect(resolution.detailedUsageState == .unavailable)
    }

    @Test
    func `multiple profiles sharing the identical token auto select and refresh cleanly`() async {
        let candidates = [
            Self.candidate(id: "chrome:Default", token: "shared-token"),
            Self.candidate(id: "egoLite:Profile 1", token: "shared-token"),
        ]
        let cache = DeepSeekPlatformValidationCache(validityTTL: 30 * 60)

        let first = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            cache: cache,
            validate: { _ in Self.summary(marker: 7) })
        #expect(first.profiles.map(\.id) == ["chrome:Default", "egoLite:Profile 1"])
        #expect(first.selectedSummary?.todayTokens == 7)
        #expect(first.detailedUsageState == .available)

        let second = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            cache: cache,
            validate: { _ in Self.summary(marker: 9) })
        #expect(second.profiles.map(\.id) == ["chrome:Default", "egoLite:Profile 1"])
        #expect(second.selectedSummary?.todayTokens == 9)
        #expect(second.detailedUsageState == .available)

        let expired = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            cache: cache,
            validate: { _ in throw DeepSeekUsageError.invalidPlatformToken })
        #expect(expired.profiles.isEmpty)
        #expect(expired.selectedSummary == nil)
        #expect(expired.detailedUsageState == .webSessionRequired)
    }

    @Test(arguments: [nil, "removed"])
    func `an expired lone profile leaves the picker before it is chosen`(savedProfile: String?) async {
        let candidates = [Self.candidate(id: "profile-1", token: "only")]
        let cache = DeepSeekPlatformValidationCache(validityTTL: 30 * 60)
        func resolve(valid: Bool) async -> DeepSeekPlatformTokenImporter.Resolution {
            await DeepSeekPlatformTokenImporter.resolve(
                candidates: candidates,
                selectedProfileID: savedProfile,
                requiresExplicitSelection: savedProfile == nil,
                cache: cache,
                validate: { _ in
                    guard valid else { throw DeepSeekUsageError.invalidPlatformToken }
                    return Self.summary(marker: 1)
                })
        }
        let first = await resolve(valid: true)
        #expect(first.profiles.map(\.id) == ["profile-1"])
        #expect(first.detailedUsageState == .profileSelectionRequired)
        let expired = await resolve(valid: false)
        #expect(expired.profiles.isEmpty)
        #expect(expired.detailedUsageState == .webSessionRequired)
    }

    @Test
    func `identical tokens still respect explicit selection requirement and saved profile ID`() async {
        let candidates = [
            Self.candidate(id: "chrome:Default", token: "shared-token"),
            Self.candidate(id: "egoLite:Profile 1", token: "shared-token"),
        ]

        let explicit = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            requiresExplicitSelection: true,
            cache: .init(validityTTL: 0),
            validate: { _ in Self.summary(marker: 1) })
        #expect(explicit.selectedSummary == nil)
        #expect(explicit.detailedUsageState == .profileSelectionRequired)

        let missingSaved = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            selectedProfileID: "chrome:Profile 9",
            cache: .init(validityTTL: 0),
            validate: { _ in Self.summary(marker: 1) })
        #expect(missingSaved.selectedSummary == nil)
        #expect(missingSaved.detailedUsageState == .profileSelectionRequired)
    }

    @Test
    func `selected profile expiring evicts all cached same-token siblings`() async {
        actor CallCounter {
            private(set) var count = 0
            func increment() { self.count += 1 }
        }

        let candidates = [
            Self.candidate(id: "chrome:Default", token: "shared-token"),
            Self.candidate(id: "egoLite:Profile 1", token: "shared-token"),
            Self.candidate(id: "chromium:Default", token: "shared-token"),
        ]
        let cache = DeepSeekPlatformValidationCache(validityTTL: 30 * 60)

        let warm = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            cache: cache,
            validate: { _ in Self.summary(marker: 1) })
        #expect(warm.profiles.map(\.id) == ["chrome:Default", "egoLite:Profile 1", "chromium:Default"])

        let calls = CallCounter()
        let expired = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            selectedProfileID: "chrome:Default",
            cache: cache,
            validate: { _ in
                await calls.increment()
                throw DeepSeekUsageError.invalidPlatformToken
            })
        #expect(await calls.count == 1)
        #expect(expired.profiles.isEmpty)
        #expect(expired.selectedSummary == nil)
        #expect(expired.detailedUsageState == .webSessionRequired)

        for candidate in candidates {
            let lookup = await cache.lookup(candidate: candidate, now: Date())
            #expect(lookup.freshStatus == false)
        }
    }

    @Test
    func `selected profile expiring evicts dead same-token sibling while keeping other valid account`() async {
        let candidates = [
            Self.candidate(id: "profile-1", token: "token-1"),
            Self.candidate(id: "profile-2", token: "token-1"),
            Self.candidate(id: "profile-3", token: "token-2"),
        ]
        let cache = DeepSeekPlatformValidationCache(validityTTL: 30 * 60)

        let warm = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            cache: cache,
            validate: { token in Self.summary(marker: token == "token-1" ? 1 : 2) })
        #expect(warm.profiles.map(\.id) == ["profile-1", "profile-2", "profile-3"])

        let expired = await DeepSeekPlatformTokenImporter.resolve(
            candidates: candidates,
            selectedProfileID: "profile-1",
            cache: cache,
            validate: { token in
                guard token == "token-2" else { throw DeepSeekUsageError.invalidPlatformToken }
                return Self.summary(marker: 2)
            })
        #expect(expired.profiles.map(\.id) == ["profile-3"])
        #expect(expired.selectedSummary == nil)
        #expect(expired.detailedUsageState == .profileSelectionRequired)
        #expect(await cache.lookup(candidate: candidates[0], now: Date()).freshStatus == false)
        #expect(await cache.lookup(candidate: candidates[1], now: Date()).freshStatus == false)
        #expect(await cache.lookup(candidate: candidates[2], now: Date()).freshStatus == true)
    }

    @Test(arguments: [nil, "removed"])
    func `explicit or stale selection with duplicate same-token profiles re-validates on expiry`(
        savedProfile: String?) async
    {
        let candidates = [
            Self.candidate(id: "chrome:Default", token: "shared-token"),
            Self.candidate(id: "egoLite:Profile 1", token: "shared-token"),
        ]
        let cache = DeepSeekPlatformValidationCache(validityTTL: 30 * 60)
        func resolve(valid: Bool) async -> DeepSeekPlatformTokenImporter.Resolution {
            await DeepSeekPlatformTokenImporter.resolve(
                candidates: candidates,
                selectedProfileID: savedProfile,
                requiresExplicitSelection: savedProfile == nil,
                cache: cache,
                validate: { _ in
                    guard valid else { throw DeepSeekUsageError.invalidPlatformToken }
                    return Self.summary(marker: 1)
                })
        }

        let first = await resolve(valid: true)
        #expect(first.profiles.map(\.id) == ["chrome:Default", "egoLite:Profile 1"])
        #expect(first.selectedSummary == nil)
        #expect(first.detailedUsageState == .profileSelectionRequired)

        let expired = await resolve(valid: false)
        #expect(expired.profiles.isEmpty)
        #expect(expired.selectedSummary == nil)
        #expect(expired.detailedUsageState == .webSessionRequired)
    }

    private static func candidate(id: String, token: String) -> DeepSeekPlatformTokenImporter.TokenInfo {
        DeepSeekPlatformTokenImporter.TokenInfo(id: id, token: token, sourceLabel: "Chrome \(id)")
    }

    private static func summary(
        marker: Int,
        state: DeepSeekDetailedUsageState = .available) -> DeepSeekPlatformTokenImporter.PlatformSessionData
    {
        let summary = DeepSeekUsageSummary(
            todayTokens: marker,
            currentMonthTokens: marker,
            todayCost: nil,
            currentMonthCost: nil,
            requestCount: marker,
            currentMonthRequestCount: marker,
            topModel: nil,
            categoryBreakdown: [],
            daily: [],
            currency: "USD",
            updatedAt: Date(timeIntervalSince1970: 0))
        return .summary(summary, state: state)
    }
}
