import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct WorkBuddyMultiProfileCookieTests {
    private static let now = Date(timeIntervalSince1970: 1_790_985_600)
    private static let summaryJSON = #"""
    {
      "code": 0,
      "msg": "OK",
      "requestId": "fixture-request",
      "data": {
        "Packages": [{
          "PackageCode": "FIXTURE_FREE",
          "CycleTotalCapacity": "500",
          "CycleRemainCapacity": "450",
          "CycleUsedCapacity": "50",
          "CycleFrozenCapacity": "0",
          "CapacityUnit": "credits",
          "TotalCount": 1
        }],
        "SubscriptionPackageCode": "",
        "SubscriptionPackageName": "体验版",
        "IsPaidUser": false,
        "IsProtectedPriceUser": false
      }
    }
    """#
    private static let emptyPackagesJSON = #"{"code":0,"msg":"OK","data":{"Accounts":[],"TotalCount":0}}"#

    private final class SessionQueue: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: [ProviderPluginCookieSession]
        private var invalidatedIDs: [String] = []
        private var validatedIDs: [String] = []

        init(_ sessions: [ProviderPluginCookieSession]) {
            self.remaining = sessions
        }

        func next() -> ProviderPluginCookieSession? {
            self.lock.withLock {
                self.remaining.isEmpty ? nil : self.remaining.removeFirst()
            }
        }

        func invalidate(_ id: String) {
            self.lock.withLock { self.invalidatedIDs.append(id) }
        }

        func validate(_ id: String) {
            self.lock.withLock { self.validatedIDs.append(id) }
        }

        var invalidated: [String] {
            self.lock.withLock { self.invalidatedIDs }
        }

        var validated: [String] {
            self.lock.withLock { self.validatedIDs }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `host only parent cookies do not block a later workbuddy session`(
        engine: ProviderPluginEngineKind) async throws
    {
        let cookie = try #require(HTTPCookie(properties: [
            .name: "landing",
            .value: "synthetic",
            .domain: "workbuddy.cn",
            .path: "/",
            .secure: "TRUE",
        ]))
        let record = ProviderPluginCookieRecord(cookie: cookie)
        #expect(record.hostOnly)
        let unmatched = ProviderPluginCookieSession(
            header: "",
            source: "Chrome Default",
            origin: "https://www.workbuddy.cn",
            records: [record])
        let valid = ProviderPluginCookieSession(
            header: "session=fixture-session; locale=zh",
            source: "Chrome Work",
            origin: "https://www.workbuddy.cn")

        let queue = SessionQueue([unmatched, valid])
        let runtime = try BundledPluginTestSupport.runtime(
            "workbuddy",
            engine: engine,
            transport: ProviderHTTPTransportHandler { request in
                let path = request.url?.path ?? ""
                let body = path == "/billing/meter/get-user-resource-summary"
                    ? Self.summaryJSON
                    : Self.emptyPackagesJSON
                return try BundledPluginTestSupport.response(request, body: body, status: 200)
            })
        let snapshot = try await runtime.fetchUsage(
            now: Self.now,
            cookieSessionResolver: { _, _ in queue.next() },
            cookieSessionInvalidator: { _, id in queue.invalidate(id) },
            cookieSessionValidator: { _, id in queue.validate(id) })

        #expect(snapshot.primary?.usedPercent == 10)
        #expect(queue.invalidated == [unmatched.id])
        #expect(queue.validated == [valid.id])

        let onlyUnmatched = SessionQueue([unmatched])
        let failRuntime = try BundledPluginTestSupport.runtime(
            "workbuddy",
            engine: engine,
            transport: ProviderHTTPTransportHandler { _ in
                Issue.record("Unmatched host-only cookies must not send HTTP requests")
                throw URLError(.badURL)
            })
        await #expect {
            _ = try await failRuntime.fetchUsage(
                now: Self.now,
                cookieSessionResolver: { _, _ in onlyUnmatched.next() },
                cookieSessionInvalidator: { _, id in onlyUnmatched.invalidate(id) },
                cookieSessionValidator: { _, id in onlyUnmatched.validate(id) })
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .missingCredential
        }
        #expect(onlyUnmatched.invalidated == [unmatched.id])
        #expect(onlyUnmatched.validated.isEmpty)
    }
}
