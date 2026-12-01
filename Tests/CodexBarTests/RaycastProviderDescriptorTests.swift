import Foundation
import Testing
@testable import CodexBarCore

struct RaycastProviderDescriptorTests {
    private static let noCookies = ProviderFetchClassifiedError(
        kind: .missingCredential,
        message: "No Raycast session cookies found. Sign in at www.raycast.com/settings or paste a Cookie header.")
    private static let signInExpired = ProviderFetchClassifiedError(
        kind: .authenticationExpired,
        message: RaycastOAuthConfig.signInExpiredMessage)
    private static let notSignedIn = ProviderFetchClassifiedError(
        kind: .missingCredential,
        message: RaycastOAuthConfig.missingCredentialMessage)

    @Test
    func `a revoked sign-in outranks missing cookies in auto`() async {
        let error = await Self.surfacedError(oauth: Self.signInExpired, cookie: Self.noCookies)
        #expect(error == Self.signInExpired)
    }

    @Test
    func `a never signed in user still sees the cookie error`() async {
        let error = await Self.surfacedError(oauth: Self.notSignedIn, cookie: Self.noCookies)
        #expect(error == Self.noCookies)
    }

    @Test(arguments: [
        ProviderFetchClassifiedError(kind: .authenticationExpired, message: "Raycast website session expired."),
        ProviderFetchClassifiedError(kind: .networkFailure, message: "offline"),
        ProviderFetchClassifiedError(kind: .permissionDenied, message: "denied"),
    ])
    func `other cookie failures after a revoked sign-in surface as is`(cookie: ProviderFetchClassifiedError) async {
        let error = await Self.surfacedError(oauth: Self.signInExpired, cookie: cookie)
        #expect(error == cookie)
    }

    @Test
    func `the resolver keeps cancellation and unclassified cookie errors`() {
        #expect(RaycastProviderDescriptor.resolveFallbackError(Self.signInExpired, CancellationError())
            is CancellationError)
        #expect(RaycastProviderDescriptor.resolveFallbackError(nil, Self.noCookies) as? ProviderFetchClassifiedError
            == Self.noCookies)
        #expect(RaycastProviderDescriptor.resolveFallbackError(Self.signInExpired, URLError(.timedOut)) is URLError)
    }

    @Test
    func `the descriptor pipeline surfaces sign-in expiry when the cookie header has no session`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-raycast-descriptor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RaycastOAuthCredentialsStore(fileURL: root.appendingPathComponent("oauth_creds.json"))
        // Expired access token and no refresh token: the OAuth step fails as sign-in expiry with no network call.
        try store.save(RaycastOAuthCredentials(
            accessToken: "fixture-access",
            refreshToken: "",
            expiresAt: Date(timeIntervalSince1970: 1),
            scope: nil,
            username: nil,
            email: nil,
            name: nil))
        let environment = [RaycastOAuthConfig.credentialsPathEnvironmentKey: store.fileURL.path]
        // A manual header without `__raycast_session` fails without reading any browser.
        let settings = ProviderSettingsSnapshot.make(raycast: .init(
            cookieSource: .manual,
            manualCookieHeader: "csrf_token=fixture"))
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 5,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: settings,
            fetcher: UsageFetcher(environment: environment),
            claudeFetcher: RaycastDescriptorUnusedClaudeFetcher(),
            browserDetection: BrowserDetection(
                homeDirectory: "/nonexistent/raycast-descriptor-fixture",
                fileExists: { _ in false },
                directoryContents: { _ in nil }))

        let outcome = await RaycastProviderDescriptor.descriptor.fetchPlan.pipeline.fetch(
            context: context,
            provider: .raycast)

        #expect(outcome.attempts.map(\.strategyID) == ["raycast.oauth", "raycast.js"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true, true])
        do {
            _ = try outcome.result.get()
            Issue.record("Expected the sign-in expiry")
        } catch {
            #expect(error as? ProviderFetchClassifiedError == Self.signInExpired)
        }
    }

    @Test
    func `an explicit oauth source without a sign-in surfaces the sign-in hint`() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-raycast-descriptor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = [
            RaycastOAuthConfig.credentialsPathEnvironmentKey: root.appendingPathComponent("oauth_creds.json").path,
        ]

        let outcome = await RaycastProviderDescriptor.descriptor.fetchPlan.pipeline.fetch(
            context: Self.context(sourceMode: .oauth, environment: environment, settings: nil),
            provider: .raycast)

        #expect(outcome.attempts.map(\.strategyID) == ["raycast.oauth"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        do {
            _ = try outcome.result.get()
            Issue.record("Expected the sign-in hint")
        } catch {
            #expect(error as? ProviderFetchClassifiedError == Self.notSignedIn)
            #expect(error.localizedDescription == RaycastOAuthConfig.missingCredentialMessage)
        }
    }

    @Test
    func `auto without a sign-in goes straight to the cookie script`() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-raycast-descriptor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = [
            RaycastOAuthConfig.credentialsPathEnvironmentKey: root.appendingPathComponent("oauth_creds.json").path,
        ]
        // A manual header without `__raycast_session` fails without reading any browser.
        let settings = ProviderSettingsSnapshot.make(raycast: .init(
            cookieSource: .manual,
            manualCookieHeader: "csrf_token=fixture"))

        let outcome = await RaycastProviderDescriptor.descriptor.fetchPlan.pipeline.fetch(
            context: Self.context(sourceMode: .auto, environment: environment, settings: settings),
            provider: .raycast)

        #expect(outcome.attempts.map(\.strategyID) == ["raycast.oauth", "raycast.js"])
        #expect(outcome.attempts.map(\.wasAvailable) == [false, true])
        do {
            _ = try outcome.result.get()
            Issue.record("Expected the cookie error")
        } catch {
            #expect(error as? ProviderFetchClassifiedError == Self.noCookies)
        }
    }

    private static func context(
        sourceMode: ProviderSourceMode,
        environment: [String: String],
        settings: ProviderSettingsSnapshot?) -> ProviderFetchContext
    {
        ProviderFetchContext(
            runtime: .cli,
            sourceMode: sourceMode,
            includeCredits: false,
            webTimeout: 5,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: settings,
            fetcher: UsageFetcher(environment: environment),
            claudeFetcher: RaycastDescriptorUnusedClaudeFetcher(),
            browserDetection: BrowserDetection(
                homeDirectory: "/nonexistent/raycast-descriptor-fixture",
                fileExists: { _ in false },
                directoryContents: { _ in nil }))
    }

    private static func surfacedError(
        oauth: ProviderFetchClassifiedError,
        cookie: ProviderFetchClassifiedError) async -> ProviderFetchClassifiedError?
    {
        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    RaycastFallbackFixtureStrategy(id: "raycast.oauth", kind: .oauth, error: oauth),
                    RaycastFallbackFixtureStrategy(id: "raycast.js", kind: .web, error: cookie),
                ]
            },
            resolveFallbackError: RaycastProviderDescriptor.resolveFallbackError)
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 5,
            webDebugDumpHTML: false,
            verbose: false,
            env: [:],
            settings: nil,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: RaycastDescriptorUnusedClaudeFetcher(),
            browserDetection: BrowserDetection(
                homeDirectory: "/nonexistent/raycast-descriptor-fixture",
                fileExists: { _ in false },
                directoryContents: { _ in nil }))
        let outcome = await pipeline.fetch(context: context, provider: .raycast)
        #expect(outcome.attempts.map(\.strategyID) == ["raycast.oauth", "raycast.js"])
        do {
            _ = try outcome.result.get()
            Issue.record("Expected a failure")
            return nil
        } catch {
            return error as? ProviderFetchClassifiedError
        }
    }
}

private struct RaycastFallbackFixtureStrategy: ProviderFetchStrategy {
    let id: String
    let kind: ProviderFetchKind
    let error: ProviderFetchClassifiedError

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        throw self.error
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        true
    }
}

private struct RaycastDescriptorUnusedClaudeFetcher: ClaudeUsageFetching {
    func detectVersion() -> String? {
        nil
    }

    func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
        throw CancellationError()
    }

    func debugRawProbe(model _: String) async -> String {
        "unused"
    }
}
