import Testing
@testable import CodexBar

/// `startLoginFlow` runs the post-login refresh as a user-initiated request only when the provider flow
/// returns `true`. A user-initiated request replaces in-flight refreshes; a background one coalesces into
/// them and can republish data fetched with the previous credentials. These tests cover the outcome decision
/// directly so they stay off live `NSStatusBar` items.
struct LoginFlowRefreshContractTests {
    @Test
    func `successful Antigravity login asks for the user initiated refresh`() {
        let result = AntigravityLoginRunner.Result(outcome: .success("person@example.com"))
        #expect(result.requestsPostLoginRefresh)
        #expect(AntigravityLoginRunner.Result(outcome: .success(nil)).requestsPostLoginRefresh)
    }

    @Test
    func `unsuccessful Antigravity login does not request a refresh`() {
        let outcomes: [AntigravityLoginRunner.Result.Outcome] = [
            .cancelled,
            .timedOut,
            .launchFailed("missing browser"),
            .failed("token exchange failed"),
        ]
        for outcome in outcomes {
            #expect(!AntigravityLoginRunner.Result(outcome: outcome).requestsPostLoginRefresh)
        }
    }

    @Test(arguments: [
        CLILoginRunner.Result.Outcome.cancelled,
        .timedOut,
        .failed(status: 1),
        .missingBinary,
        .launchFailed("spawn failed"),
    ])
    func `unsuccessful Codex login does not request a refresh`(outcome: CLILoginRunner.Result.Outcome) {
        #expect(!CLILoginRunner.Result(outcome: outcome, output: "").requestsPostLoginRefresh)
    }

    @Test
    func `successful Codex login asks for the user initiated refresh`() {
        let result = CLILoginRunner.Result(outcome: .success, output: "Successfully logged in")
        #expect(result.requestsPostLoginRefresh)
    }
}
