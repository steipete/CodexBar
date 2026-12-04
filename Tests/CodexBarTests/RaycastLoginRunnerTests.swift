import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct RaycastLoginRunnerTests {
    @Test
    func `authorization URL carries the PKCE loopback parameters and a root redirect`() throws {
        let redirectURI = "http://127.0.0.1:53682"
        let challenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        let url = try RaycastLoginRunner.makeAuthorizationURL(
            redirectURI: redirectURI,
            challenge: challenge,
            state: "state-1")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = try #require(components.queryItems)

        #expect(components.host == "www.raycast.com")
        #expect(components.path == "/oauth/authorize")
        #expect(items.map(\.name) == [
            "response_type",
            "client_id",
            "code_challenge",
            "code_challenge_method",
            "redirect_uri",
            "state",
        ])
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value) })
        #expect(values["response_type"] == "code")
        #expect(values["client_id"] == RaycastOAuthConfig.clientID)
        #expect(values["code_challenge"] == challenge)
        #expect(values["code_challenge_method"] == "S256")
        #expect(values["redirect_uri"] == redirectURI)
        #expect(values["state"] == "state-1")
        #expect(redirectURI.hasSuffix("/") == false)
    }

    @Test
    func `login alerts name Raycast and keep the manual URL`() {
        let timedOut = RaycastLoginRunner.Result(outcome: .timedOut)
        let timeout = StatusItemController.raycastLoginAlertInfo(for: timedOut)
        #expect(timeout?.title == "Raycast login timed out")
        #expect(timeout?.message == "The browser login did not complete in time. Try Raycast login again.")

        let launch = RaycastLoginRunner.Result(outcome: .launchFailed("http://127.0.0.1:53682"))
        let launchInfo = StatusItemController.raycastLoginAlertInfo(for: launch)
        #expect(launchInfo?.title == "Could not open browser for Raycast")
        #expect(launchInfo?.message.contains("http://127.0.0.1:53682") == true)
        #expect(launchInfo?.message.contains("Open this URL manually to continue login:") == true)

        let failed = RaycastLoginRunner.Result(outcome: .failed("Raycast login state mismatch."))
        let failedInfo = StatusItemController.raycastLoginAlertInfo(for: failed)
        #expect(failedInfo?.title == "Raycast login failed")
        #expect(failedInfo?.message == "Raycast login state mismatch.")

        #expect(StatusItemController.raycastLoginAlertInfo(
            for: RaycastLoginRunner.Result(outcome: .success("fixture-user"))) == nil)
        #expect(StatusItemController.raycastLoginAlertInfo(
            for: RaycastLoginRunner.Result(outcome: .cancelled)) == nil)
    }

    @Test
    func `callback page and token exchange agree for each loopback result`() async throws {
        let cases: [(OAuthCallbackProbe.Kind, OAuthLoopbackLoginOutcome, Bool)] = [
            (.missingState, .failed("Raycast login state mismatch."), false),
            (.mismatchedState, .failed("Raycast login state mismatch."), false),
            (.providerError, .cancelled, false),
            (.valid, .success(nil), true),
        ]
        for item in cases {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("raycast-oauth-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = RaycastOAuthCredentialsStore(
                fileURL: directory.appendingPathComponent("oauth_creds.json"))
            let transport = ProviderHTTPTransportStub { request in
                guard let http = HTTPURLResponse(
                    url: request.url ?? RaycastOAuthConfig.tokenURL,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil)
                else { throw URLError(.badServerResponse) }
                let body = Data(
                    #"{"access_token":"access","refresh_token":"refresh","expires_in":3600}"#.utf8)
                return (body, http)
            }
            let page = OAuthLoopbackLoginHarness.PageCapture()
            let result = await RaycastLoginRunner.run(
                timeout: 10,
                tokenClient: RaycastOAuthTokenClient(transport: transport),
                credentialsStore: store,
                openURL: OAuthLoopbackLoginHarness.open(item.0, into: page))
            let requests = await transport.requests()
            #expect(result.outcome == item.1)
            OAuthLoopbackPageCopy.assert(page.load(), accepted: item.2)
            #expect(requests.count == (item.2 ? 1 : 0))
            if item.2 {
                let body = try #require(requests.first?.httpBody)
                let text = try #require(String(bytes: body, encoding: .utf8))
                #expect(text.contains("code=abc"))
            }
        }
    }
}
