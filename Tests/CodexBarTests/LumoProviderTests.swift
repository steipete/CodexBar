import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct LumoProviderTests {
    private static let account =
        #"{"store":"file","api_url":"https://lumo.proton.me/api","client_id":"linux-lumo-cli"}"#
    private static let credentials = """
    {"tokens":{"uid":"secretUID","access_token":"access-secret","refresh_token":"refresh-secret"},
     "master_key":"master-secret","api_key":{"key":"inference-secret"}}
    """

    private static func makeHome(
        account: String = Self.account,
        credentials: String = Self.credentials) throws -> URL
    {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent(".lumo")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(account.utf8).write(to: directory.appendingPathComponent("account.json"))
        try Data(credentials.utf8).write(to: directory.appendingPathComponent("credentials.json"))
        return home
    }

    private static func transport(
        status: Int = 200,
        body: String = #"{"Code":1000,"Balance":"5"}"#,
        headers: [String: String] = [:],
        responseURL: URL? = nil,
        record: (@Sendable (URLRequest) -> Void)? = nil) -> ProviderHTTPTransportHandler
    {
        ProviderHTTPTransportHandler { request in
            record?(request)
            let url = responseURL ?? request.url!
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
            return (Data(body.utf8), response)
        }
    }

    @Test
    func `descriptor is an opt-in balance-only provider`() {
        let descriptor = LumoProviderDescriptor.descriptor
        #expect(descriptor.id == .lumo)
        #expect(descriptor.metadata.displayName == "Proton Lumo")
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.metadata.balanceOnly)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .web])
    }

    @Test
    func `Lumo Code file login copies only the session and uses bearer transport`() async throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ["HOME": home.path]
        let session = try LumoSession.resolve(environment: environment)
        #expect(session.uid == "secretUID")
        #expect(session.token == "access-secret")
        #expect(session.source == .cli(clientID: "linux-lumo-cli"))

        let recorder = LumoRequestRecorder()
        let strategy = LumoFetchStrategy(transport: Self.transport { recorder.append($0) })
        let result = try await strategy.fetch(ProviderCutoverTestSupport.context(environment: environment))
        #expect(result.sourceLabel == "Lumo Code")
        #expect(result.usage.details.first?.rows.first?.value == "5 credits")
        let request = try #require(recorder.requests.first)
        #expect(request.url?.absoluteString == "https://lumo.proton.me/api/payments/v5/products/lumo-credit")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-secret")
        #expect(request.value(forHTTPHeaderField: "x-pm-uid") == "secretUID")
        #expect(request.value(forHTTPHeaderField: "x-pm-appversion") == "linux-lumo-cli@0.6.7")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.protonmail.v1+json")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(!request.httpShouldHandleCookies)
    }

    @Test
    func `LUMO_HOME overrides the login directory and rejects relative paths`() throws {
        let home = try Self.makeHome(
            account: Self.account.replacingOccurrences(of: "linux-lumo-cli", with: "macos-lumo-cli"))
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".lumo").path
        let session = try LumoSession.resolve(environment: ["LUMO_HOME": directory])
        #expect(session.source == .cli(clientID: "macos-lumo-cli"))
        #expect(LumoSession.readCLILogin(environment: ["LUMO_HOME": "relative/.lumo", "HOME": home.path]) == nil)
    }

    @Test
    func `invalid Lumo Code logins are not discovered`() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".lumo")
        let environment = ["HOME": home.path]
        for account in [
            Self.account.replacingOccurrences(of: "\"file\"", with: "\"keychain\""),
            Self.account.replacingOccurrences(of: "lumo.proton.me", with: "other.test"),
            Self.account.replacingOccurrences(of: "linux-lumo-cli", with: "other-client"),
            "{broken",
        ] {
            try Data(account.utf8).write(to: directory.appendingPathComponent("account.json"))
            #expect(LumoSession.readCLILogin(environment: environment) == nil)
        }
        try Data(Self.account.utf8).write(to: directory.appendingPathComponent("account.json"))
        for bad in ["env:ACCESS", "", "bad value", "=leading"] {
            let credentials = Self.credentials.replacingOccurrences(of: "access-secret", with: bad)
            try Data(credentials.utf8).write(to: directory.appendingPathComponent("credentials.json"))
            #expect(LumoSession.readCLILogin(environment: environment) == nil)
        }
        try FileManager.default.removeItem(at: directory.appendingPathComponent("credentials.json"))
        #expect(LumoSession.readCLILogin(environment: environment) == nil)
    }

    @Test
    func `manual cookie uses the web transport and takes precedence over the file login`() async throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let session = try LumoSession.resolve(environment: [
            "HOME": home.path,
            LumoSession.cookieEnvironmentKey: "Cookie: AUTH-sessionID=private-token",
        ])
        #expect(session.source == .cookie)
        let recorder = LumoRequestRecorder()
        _ = try await LumoUsageFetcher(transport: Self.transport { recorder.append($0) }).fetch(session: session)
        let request = try #require(recorder.requests.first)
        #expect(request.value(forHTTPHeaderField: "Cookie") == "AUTH-sessionID=private-token")
        #expect(request.value(forHTTPHeaderField: "x-pm-appversion") == "web-lumo@2.1.2.0")
        #expect(request.value(forHTTPHeaderField: "x-pm-uid") == "sessionID")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)

        let descriptor = LumoProviderDescriptor.descriptor
        let projected = descriptor.credentials?.applyConfig(
            base: [:],
            config: ProviderConfig(id: .lumo, cookieHeader: "AUTH-sessionID=private-token"))
        #expect(projected?[LumoSession.cookieEnvironmentKey] == "AUTH-sessionID=private-token")
    }

    @Test
    func `only a single AUTH cookie is accepted and invalid manual cookies never fall back`() throws {
        let punctuated = try LumoSession.parseCookie("AUTH-test-user=fake.cookie_value-+/=~")
        #expect(punctuated.uid == "test-user")
        #expect(punctuated.token == "fake.cookie_value-+/=~")
        for value in [
            "sk-example", "AUTH-=token", "AUTH-user=", "REFRESH-user=secret", "AUTH-user=bad value",
            "AUTH-user=token; other=value", "AUTH-user=token\r\nX-Bad: true", "AUTH-us er=token",
            "session=AUTH-user=token",
        ] {
            #expect(throws: LumoUsageError.invalidCredential) { try LumoSession.parseCookie(value) }
        }
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(throws: LumoUsageError.invalidCredential) {
            try LumoSession.resolve(environment: ["HOME": home.path, LumoSession.cookieEnvironmentKey: "other=1"])
        }
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(throws: LumoUsageError.missingCredential) {
            try LumoSession.resolve(environment: ["HOME": empty.path])
        }
    }

    @Test
    func `credit balance responses keep the reported precision without a percentage`() throws {
        let precise = try LumoUsageFetcher.parseBalance(Data(
            #"{"Code":1000,"Balance":"4.123456700","AutoTopUp":{"SpendingLimit":100,"Spent":75}}"#.utf8))
        #expect(precise.remaining == 4.1234567)
        #expect(precise.display == "4.1234567 credits")
        #expect(try LumoUsageFetcher.parseBalance(Data(#"{"Code":1000,"Balance":"1.00"}"#.utf8)).display
            == "1 credit")
        let zero = try LumoUsageFetcher.parseBalance(Data(#"{"Code":1000,"Balance":"0.00"}"#.utf8))
        #expect(zero.remaining == 0)
        #expect(zero.display == "0 credits")
        #expect(try LumoUsageFetcher.parseBalance(Data(#"{"Code":1000,"Balance":"-2"}"#.utf8)).remaining == 0)

        let snapshot = try LumoUsageFetcher.snapshot(balance: precise, now: Date(timeIntervalSince1970: 0))
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary == nil)
        #expect(snapshot.details.first?.rows.first?.label == "Balance")
        #expect(snapshot.details.first?.rows.first?.progress == nil)
    }

    @Test
    func `malformed credit responses are parse failures`() {
        for body in [
            #"{"Code":1000}"#, #"{"Code":1001,"Balance":"100"}"#, #"{"Code":1000,"Balance":true}"#,
            #"{"Code":1000,"Balance":5}"#, #"{"Code":1000,"Balance":"NaN"}"#,
            #"{"Code":1000,"Balance":"0 private-token"}"#, "{broken", "",
        ] {
            #expect(throws: LumoUsageError.invalidResponse) {
                try LumoUsageFetcher.parseBalance(Data(body.utf8))
            }
        }
        let oversized = #"{"Code":1000,"Balance":"5","pad":""#
            + String(repeating: "x", count: LumoUsageFetcher.maximumResponseBytes) + #""}"#
        #expect(throws: LumoUsageError.invalidResponse) {
            try LumoUsageFetcher.parseBalance(Data(oversized.utf8))
        }
    }

    @Test
    func `HTTP failures map to reconnect, rate limit, and API errors without exposing bodies`() async throws {
        let session = try LumoSession.parseCookie("AUTH-sessionID=private-token")
        let cases: [(Int, LumoUsageError)] = [
            (401, .reconnect), (403, .reconnect), (302, .reconnect),
            (429, .rateLimited(retryAfterSeconds: 90)), (503, .api(statusCode: 503)),
        ]
        for (status, expected) in cases {
            let fetcher = LumoUsageFetcher(transport: Self.transport(
                status: status,
                body: "private-token response-secret",
                headers: ["Retry-After": "90"]))
            await #expect(throws: expected) {
                try await fetcher.fetch(session: session)
            }
            #expect(!expected.classified.message.contains("response-secret"))
        }
        let redirected = LumoUsageFetcher(transport: Self.transport(
            responseURL: URL(string: "https://account.proton.me/lumo")))
        await #expect(throws: LumoUsageError.reconnect) {
            try await redirected.fetch(session: session)
        }
        #expect(LumoUsageError.reconnect.classified.kind == .authenticationExpired)
        #expect(LumoUsageError.rateLimited(retryAfterSeconds: 90).classified.kind == .rateLimited)
        #expect(LumoUsageError.invalidResponse.classified.kind == .parseFailure)
    }

    @Test
    func `missing login reports setup guidance through the pipeline`() async {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let context = ProviderCutoverTestSupport.context(environment: ["HOME": home.path], runtime: .cli)
        let pipeline = LumoProviderDescriptor.descriptor.fetchPlan.pipeline
        let outcome = await pipeline.fetch(context: context, provider: .lumo)
        guard case let .failure(error) = outcome.result else {
            Issue.record("Expected a missing credential error")
            return
        }
        #expect((error as? ProviderFetchClassifiedError)?.kind == .missingCredential)
        #expect(error.localizedDescription.contains("Lumo Code"))
    }
}

private final class LumoRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    var requests: [URLRequest] {
        self.lock.withLock { self.storage }
    }

    func append(_ request: URLRequest) {
        self.lock.withLock { self.storage.append(request) }
    }
}
