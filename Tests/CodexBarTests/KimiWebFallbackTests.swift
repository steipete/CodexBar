import Foundation
import Testing
@testable import CodexBarCore

struct KimiWebFallbackTests {
    @Test(arguments: KimiRegion.allCases)
    func `web strategy passes selected region to automatic sources and requests`(region: KimiRegion) async throws {
        let calls = KimiFallbackCalls()
        let strategy = KimiWebFetchStrategy(
            fetchUsage: { token, selected in
                #expect(selected == region)
                calls.add(token.token)
                return Self.usage()
            },
            desktopCredential: { selected in
                #expect(selected == region)
                return nil
            },
            browserTokens: { selected in
                #expect(selected == region)
                return ["regional-browser-token"]
            })
        #expect(await strategy.isAvailable(Self.context(region: region)))
        _ = try await strategy.fetch(Self.context(region: region))
        #expect(calls.snapshot == ["regional-browser-token"])
    }

    @Test
    func `quoted lowercase environment token wins before desktop and browser discovery`() async throws {
        let calls = KimiFallbackCalls()
        let strategy = Self.strategy(calls: calls) { _ in Self.usage() }
        let context = Self.context(environment: ["kimi_auth_token": "\"eyJ.fixture.token\""])
        _ = try await strategy.fetch(context)
        #expect(calls.snapshot == ["fetch:eyJ.fixture.token"])
    }

    @Test(arguments: ["manual", "environment"])
    func `explicit tokens remain authoritative when rejected`(source: String) async {
        let calls = KimiFallbackCalls()
        let strategy = Self.strategy(calls: calls) { _ in throw KimiAPIError.invalidToken }
        let context = Self.context(
            source: .manual,
            manual: source == "manual" ? "kimi-auth=explicit" : nil,
            environment: source == "environment" ? ["KIMI_AUTH_TOKEN": "kimi-auth=explicit"] : [:])
        do {
            _ = try await strategy.fetch(context)
            Issue.record("Expected authoritative token rejection")
        } catch KimiAPIError.invalidToken {} catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(calls.snapshot == ["fetch:explicit"])
    }

    @Test(arguments: [ProviderCookieSource.off, .manual], ["", "not-a-token"])
    func `disabled or invalid manual cookies never resolve automatic credentials`(
        source: ProviderCookieSource,
        manual: String) async
    {
        let calls = KimiFallbackCalls()
        let strategy = Self.strategy(calls: calls) { _ in Self.usage() }
        do {
            _ = try await strategy.fetch(Self.context(source: source, manual: manual))
            Issue.record("Expected missing token")
        } catch KimiAPIError.missingToken {} catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(calls.snapshot.isEmpty)
    }

    @Test(arguments: [
        ["KIMI_AUTH_TOKEN": "eyJ.fixture.token"],
        ["KIMI_AUTH_TOKEN": "raw-ambient-token"],
        ["KIMI_MANUAL_COOKIE": "kimi-auth=ambient-manual"],
    ])
    func `cookie source off ignores ambient environment tokens`(environment: [String: String]) async {
        let calls = KimiFallbackCalls()
        let strategy = Self.strategy(calls: calls) { _ in Self.usage() }
        let context = Self.context(source: .off, manual: "kimi-auth=saved", environment: environment)

        #expect(KimiCookieHeader.resolveCookieOverride(context: context) == nil)
        #expect(KimiWebFetchStrategy.hasDirectCredential(context) == false)
        #expect(await strategy.isAvailable(context) == false)
        do {
            _ = try await strategy.fetch(context)
            Issue.record("Expected missing token when cookieSource is off")
        } catch KimiAPIError.missingToken {} catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(calls.snapshot.isEmpty)
    }

    @Test(arguments: [
        ["KIMI_AUTH_TOKEN": "eyJ.fixture.token"],
        ["KIMI_AUTH_TOKEN": "raw-ambient-token"],
        ["KIMI_MANUAL_COOKIE": "kimi-auth=ambient-manual"],
    ])
    func `unparseable non-empty manual cookie does not fall through to ambient environment tokens`(
        environment: [String: String]) async
    {
        let calls = KimiFallbackCalls()
        let strategy = Self.strategy(calls: calls) { _ in Self.usage() }
        let context = Self.context(source: .manual, manual: "not-a-token", environment: environment)

        #expect(KimiCookieHeader.resolveCookieOverride(context: context) == nil)
        #expect(KimiWebFetchStrategy.hasDirectCredential(context) == false)
        #expect(await strategy.isAvailable(context) == false)
        do {
            _ = try await strategy.fetch(context)
            Issue.record("Expected missing token for unparseable manual cookie")
        } catch KimiAPIError.missingToken {} catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(calls.snapshot.isEmpty)
    }

    @Test(arguments: [nil, "", "   "])
    func `empty manual cookie preserves environment token fallback`(manual: String?) async throws {
        let calls = KimiFallbackCalls()
        let strategy = Self.strategy(calls: calls) { _ in Self.usage() }
        let context = Self.context(
            source: .manual,
            manual: manual,
            environment: ["KIMI_AUTH_TOKEN": "eyJ.fixture.token"])

        #expect(KimiCookieHeader.resolveCookieOverride(context: context)?.token == "eyJ.fixture.token")
        #expect(KimiWebFetchStrategy.hasDirectCredential(context))
        #expect(await strategy.isAvailable(context))
        _ = try await strategy.fetch(context)
        #expect(calls.snapshot == ["fetch:eyJ.fixture.token"])
    }

    @Test
    func `production web strategy skips repeated tokens and retries rejected browser profiles`() async throws {
        let calls = KimiFallbackCalls()
        let strategy = Self.strategy(calls: calls) { token in
            guard token == "browser-current" else { throw KimiAPIError.invalidToken }
            return Self.usage()
        }
        let result = try await strategy.fetch(Self.context())
        #expect(result.usage.primary?.usedPercent == 25)
        #expect(calls.snapshot == [
            "desktop", "fetch:desktop", "browser", "fetch:browser-old", "fetch:browser-current",
        ])
    }

    @Test
    func `successful desktop usage does not inspect browsers`() async throws {
        let calls = KimiFallbackCalls()
        _ = try await Self.strategy(calls: calls) { _ in Self.usage() }.fetch(Self.context())
        #expect(calls.snapshot == ["desktop", "fetch:desktop"])
    }

    @Test
    func `network errors do not advance to another account`() async {
        let calls = KimiFallbackCalls()
        do {
            _ = try await Self.strategy(calls: calls) { _ in throw URLError(.notConnectedToInternet) }
                .fetch(Self.context())
            Issue.record("Expected network failure")
        } catch {
            #expect((error as? URLError)?.code == .notConnectedToInternet)
        }
        #expect(calls.snapshot == ["desktop", "fetch:desktop"])
    }

    @Test(arguments: ["desktop", "browser-old"])
    func `cancellation racing token rejection stops further credential reads and requests`(cancelAt: String) async {
        let calls = KimiFallbackCalls()
        let task = Task {
            try await Self.strategy(calls: calls) { token in
                if token == cancelAt {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                throw KimiAPIError.invalidToken
            }.fetch(Self.context())
        }
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch {
            #expect(error is CancellationError)
        }
        let expected = cancelAt == "desktop"
            ? ["desktop", "fetch:desktop"]
            : ["desktop", "fetch:desktop", "browser", "fetch:browser-old"]
        #expect(calls.snapshot == expected)
    }

    private static func strategy(
        calls: KimiFallbackCalls,
        fetch: @escaping @Sendable (String) async throws -> KimiUsageSnapshot) -> KimiWebFetchStrategy
    {
        KimiWebFetchStrategy(
            fetchUsage: { token, _ in calls.add("fetch:\(token.token)"); return try await fetch(token.token) },
            desktopCredential: { _ in calls.add("desktop"); return KimiWebCredential(token: "desktop") },
            browserTokens: { _ in calls.add("browser"); return ["desktop", "browser-old", "browser-current"] })
    }

    private static func usage() -> KimiUsageSnapshot {
        KimiUsageSnapshot(
            weekly: .init(limit: "100", used: "25", remaining: "75", resetTime: nil),
            rateLimit: nil,
            updatedAt: Date(timeIntervalSince1970: 100))
    }

    private static func context(
        region: KimiRegion = .china,
        source: ProviderCookieSource = .auto,
        manual: String? = nil,
        environment: [String: String] = [:]) -> ProviderFetchContext
    {
        ProviderFetchTestFixture.make(
            runtime: .app,
            sourceMode: .web,
            env: environment,
            settings: .make(kimi: .init(cookieSource: source, manualCookieHeader: manual, region: region)),
            claudeFetcher: ProviderTestClaudeFetcher(error: ClaudeUsageError.parseFailed("fixture"), debug: "fixture"))
    }
}

private final class KimiFallbackCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String] = []

    func add(_ call: String) {
        self.lock.withLock { self.calls.append(call) }
    }

    var snapshot: [String] {
        self.lock.withLock { self.calls }
    }
}
