import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct LumoPluginTests {
    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        body: String,
        status: Int = 200,
        cli: Bool = false) async throws -> ProviderPluginResult
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "lumo", engine: engine, transport: ProviderHTTPTransportHandler { request in
                #expect(request.url?.absoluteString == "https://lumo.proton.me/api/payments/v5/products/lumo-credit")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.protonmail.v1+json")
                #expect(request.value(forHTTPHeaderField: "x-pm-uid") == "fixture-user")
                #expect(request.value(forHTTPHeaderField: "x-pm-appversion") ==
                    (cli ? "macos-lumo-cli@0.6.8" : "web-lumo@2.1.2.4"))
                #expect(request.value(forHTTPHeaderField: "Authorization") == (cli ? "Bearer fixture-token" : nil))
                #expect(request.value(forHTTPHeaderField: "Cookie") == (cli ? nil : "AUTH-fixture-user=fixture-token"))
                return try BundledPluginTestSupport.response(request, body: body, status: status)
            })
        return try await runtime.fetchResult(
            settings: cli ? ["CLIENT_ID": "macos-lumo-cli"] : [:],
            secrets: ["UID": "fixture-user", "TOKEN": "fixture-token"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `both sessions return the precise API balance without a quota`(engine: ProviderPluginEngineKind) async throws {
        let body = #"{"Code":1000,"Balance":"4.123456700","AutoTopUp":{"SpendingLimit":100,"Spent":75}}"#
        let result = try await Self.fetch(engine, body: body, cli: true)
        #expect(result.sourceLabel == "Lumo Code")
        #expect(result.usage.detailRow(label: "Balance")?.value == "4.1234567 credits")
        #expect(result.usage.primary == nil && result.usage.secondary == nil)
        #expect(result.usage.identity == nil)
        #expect(result.persist.isEmpty)
        let cookie = try await Self.fetch(engine, body: #"{"Code":1000,"Balance":"15.0000000000"}"#)
        #expect(cookie.sourceLabel == "cookie")
        #expect(cookie.usage.detailRow(label: "Balance")?.value == "15 credits")
        let zero = try await Self.fetch(engine, body: #"{"Code":1000,"Balance":"0.00"}"#)
        #expect(zero.usage.detailRow(label: "Balance")?.value == "0 credits")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed balances fail without displaying a body`(engine: ProviderPluginEngineKind) async {
        for body in [
            #"{"Code":1000}"#, #"{"Code":1001,"Balance":"100"}"#, #"{"Code":1000,"Balance":true}"#,
            #"{"Code":1000,"Balance":5}"#, #"{"Code":1000,"Balance":"NaN"}"#,
            #"{"Code":1000,"Balance":"0 private-marker"}"#, "{broken", "",
        ] {
            await #expect {
                try await Self.fetch(engine, body: body)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure &&
                    !error.localizedDescription.contains("private-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `long waits prevent early retries`(engine: ProviderPluginEngineKind) async throws {
        for (header, seconds) in [("Thu, 01 Jan 1970 00:00:05 GMT", 5), ("90", 90)] {
            let runtime = try BundledPluginTestSupport.runtime(
                "lumo", engine: engine, transport: ProviderHTTPTransportHandler { request in
                    let url = try #require(request.url)
                    let response = try #require(HTTPURLResponse(
                        url: url,
                        statusCode: 429,
                        httpVersion: nil,
                        headerFields: ["Retry-After": header]))
                    return (Data(), response)
                })
            await #expect {
                try await runtime.fetchUsage(
                    secrets: ["UID": "fixture-user", "TOKEN": "fixture-token"],
                    now: Date(timeIntervalSince1970: 0))
            } throws: { error in
                guard let failure = error as? ProviderFetchClassifiedError else { return false }
                return failure.kind == .rateLimited && failure.message.contains("\(seconds) seconds") &&
                    failure.retryAfterSeconds == (seconds == 5 ? 5 : nil)
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `old clients and expired logins give different recovery steps`(engine: ProviderPluginEngineKind) async {
        let cases: [(Int, Bool, ProviderFetchClassifiedError.Kind, String)] = [
            (422, true, .apiFailure, "Update CodexBar"),
            (505, false, .apiFailure, "Update CodexBar"),
            (401, true, .authenticationExpired, "lumo login"),
            (302, false, .authenticationExpired, "AUTH cookie"),
            (403, false, .permissionDenied, "account"),
            (429, false, .rateLimited, "later"),
        ]
        for (status, cli, kind, advice) in cases {
            let body = status == 422 ? #"{"Code":5003,"Error":"private-marker"}"# : "private-marker"
            await #expect {
                try await Self.fetch(engine, body: body, status: status, cli: cli)
            } throws: { error in
                let message = error.localizedDescription
                return (error as? ProviderFetchClassifiedError)?.kind == kind && message.contains(advice) &&
                    !message.contains("private-marker") && !message.contains("fixture-token") &&
                    !message.contains("fixture-user")
            }
        }
    }
}
