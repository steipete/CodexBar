import CodexBarCore
import Foundation
import Testing

@Suite(.serialized)
struct GeminiStatusProbePlanTests {
    @Test
    func `selects project id for quota requests`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: nil)

        let expectedProject = "gen-lang-client-123"
        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }
            switch host {
            case "cloudresourcemanager.googleapis.com":
                let json = GeminiAPITestHelpers.jsonData([
                    "projects": [
                        ["projectId": expectedProject],
                    ],
                ])
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 200, body: json)
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.loadCodeAssistFreeTierResponse())
                }
                if url.path != "/v1internal:retrieveUserQuota" {
                    return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
                }
                let bodyText = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if !bodyText.contains(expectedProject) {
                    return GeminiAPITestHelpers.response(url: url.absoluteString, status: 400, body: Data())
                }
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.sampleFlashQuotaResponse())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let probe = GeminiStatusProbe(timeout: 1, homeDirectory: env.homeURL.path, dataLoader: dataLoader)
        let snapshot = try await probe.fetch()
        #expect(snapshot.modelQuotas.contains { $0.percentLeft == 40 })
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.secondary?.remainingPercent == 40)
        #expect(usage.tertiary == nil)
    }

    @Test
    func `prefers load code assist project for quota requests`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: nil)

        let loadCodeAssistProject = "cloudaicompanion-123"
        let fallbackProject = "gen-lang-client-should-not-use"
        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }
            switch host {
            case "cloudresourcemanager.googleapis.com":
                let json = GeminiAPITestHelpers.jsonData([
                    "projects": [
                        ["projectId": fallbackProject],
                    ],
                ])
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 200, body: json)
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.loadCodeAssistResponse(
                            tierId: "free-tier",
                            projectId: loadCodeAssistProject))
                }
                if url.path != "/v1internal:retrieveUserQuota" {
                    return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
                }
                let bodyText = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if !bodyText.contains(loadCodeAssistProject) {
                    return GeminiAPITestHelpers.response(url: url.absoluteString, status: 400, body: Data())
                }
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.sampleFlashQuotaResponse())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let probe = GeminiStatusProbe(timeout: 1, homeDirectory: env.homeURL.path, dataLoader: dataLoader)
        let snapshot = try await probe.fetch()
        #expect(snapshot.modelQuotas.contains { $0.percentLeft == 40 })
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.secondary?.remainingPercent == 40)
        #expect(usage.tertiary == nil)
    }

    @Test
    func `separates flash and flash lite quota buckets from api response`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: nil)

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }
            switch host {
            case "cloudresourcemanager.googleapis.com":
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.jsonData(["projects": []]))
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.loadCodeAssistStandardTierResponse())
                }
                if url.path != "/v1internal:retrieveUserQuota" {
                    return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
                }
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.sampleQuotaResponse())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let probe = GeminiStatusProbe(timeout: 1, homeDirectory: env.homeURL.path, dataLoader: dataLoader)
        let snapshot = try await probe.fetch()
        let usage = snapshot.toUsageSnapshot()

        #expect(usage.primary?.remainingPercent == 60.0)
        #expect(usage.secondary?.remainingPercent == 90.0)
        #expect(usage.tertiary?.remainingPercent == 80.0)
    }

    private struct PlanCase: Sendable {
        let name: String
        let idToken: String?
        let response: Data
        let status: Int
        let quota: Data
        let expected: String?
    }

    @Test(arguments: [
        PlanCase(
            name: "detects paid from standard tier",
            idToken: nil,
            response: GeminiAPITestHelpers.loadCodeAssistStandardTierResponse(),
            status: 200,
            quota: GeminiAPITestHelpers.sampleQuotaResponse(),
            expected: "Paid"),
        PlanCase(
            name: "detects workspace from free tier with hosted domain",
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@company.com", hostedDomain: "company.com"),
            response: GeminiAPITestHelpers.loadCodeAssistFreeTierResponse(),
            status: 200,
            quota: GeminiAPITestHelpers.sampleQuotaResponse(),
            expected: "Workspace"),
        PlanCase(
            name: "detects consumer plus from free tier with paid tier name",
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@gmail.com"),
            response: GeminiAPITestHelpers.loadCodeAssistConsumerPlusResponse(),
            status: 200,
            quota: GeminiAPITestHelpers.sampleQuotaResponse(),
            expected: "Plus"),
        PlanCase(
            name: "uses paid tier name for standard tier subscriptions",
            idToken: nil,
            response: GeminiAPITestHelpers.loadCodeAssistGoogleOneProResponse(),
            status: 200,
            quota: GeminiAPITestHelpers.sampleQuotaResponse(),
            expected: "Gemini Code Assist in Google One AI Pro"),
        PlanCase(
            name: "paid tier name overrides workspace fallback",
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com", hostedDomain: "example.com"),
            response: GeminiAPITestHelpers.loadCodeAssistResponse(tierId: "free-tier", paidTierName: "Plus"),
            status: 200,
            quota: GeminiAPITestHelpers.sampleQuotaResponse(),
            expected: "Plus"),
        PlanCase(
            name: "paid tier name survives unknown current tier",
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            response: GeminiAPITestHelpers.loadCodeAssistResponse(
                tierId: "future-tier",
                paidTierName: "Gemini Code Assist in Google One AI Pro"),
            status: 200,
            quota: GeminiAPITestHelpers.sampleQuotaResponse(),
            expected: "Gemini Code Assist in Google One AI Pro"),
        PlanCase(
            name: "paid tier name survives missing current tier",
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            response: GeminiAPITestHelpers.loadCodeAssistResponse(tierId: nil, paidTierName: "Plus"),
            status: 200,
            quota: GeminiAPITestHelpers.sampleQuotaResponse(),
            expected: "Plus"),
        PlanCase(
            name: "detects free from free tier without hosted domain",
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@gmail.com"),
            response: GeminiAPITestHelpers.loadCodeAssistFreeTierResponse(),
            status: 200,
            quota: GeminiAPITestHelpers.sampleFlashQuotaResponse(),
            expected: "Free"),
        PlanCase(
            name: "detects legacy from legacy tier",
            idToken: nil,
            response: GeminiAPITestHelpers.loadCodeAssistLegacyTierResponse(),
            status: 200,
            quota: GeminiAPITestHelpers.sampleQuotaResponse(),
            expected: "Legacy"),
        PlanCase(
            name: "leaves blank when load code assist fails",
            idToken: nil,
            response: Data(),
            status: 500,
            quota: GeminiAPITestHelpers.sampleQuotaResponse(),
            expected: nil),
    ])
    private func `detects account plan from tier and identity`(_ fixture: PlanCase) async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: fixture.idToken)

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }
            switch host {
            case "cloudresourcemanager.googleapis.com":
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.jsonData(["projects": []]))
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString, status: fixture.status, body: fixture.response)
                }
                if url.path == "/v1internal:retrieveUserQuota" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString, status: 200, body: fixture.quota)
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let probe = GeminiStatusProbe(timeout: 1, homeDirectory: env.homeURL.path, dataLoader: dataLoader)
        let snapshot = try await probe.fetch()
        #expect(snapshot.accountPlan == fixture.expected, "\(fixture.name)")
    }
}
