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
}
