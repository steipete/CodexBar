import CodexBarCore
import Testing

struct ClaudeCredentialRoutingTests {
    @Test(arguments: [
        ("sk-ant-oat-test-token", nil, ClaudeCredentialRouting.oauth(accessToken: "sk-ant-oat-test-token")),
        ("Bearer sk-ant-oat-test-token", nil, .oauth(accessToken: "sk-ant-oat-test-token")),
        ("sk-ant-session-token", nil, .webCookie(header: "sessionKey=sk-ant-session-token")),
        (
            nil,
            "Cookie: sessionKey=sk-ant-session-token; foo=bar",
            .webCookie(header: "sessionKey=sk-ant-session-token; foo=bar")),
        (
            "Bearer sk-ant-oat-test-token",
            "Cookie: sessionKey=sk-ant-session-token",
            .oauth(accessToken: "sk-ant-oat-test-token")),
        ("   ", "\n", .none),
    ] as [(String?, String?, ClaudeCredentialRouting)])
    func `credential routing normalizes inputs and gives token accounts precedence`(
        token: String?,
        cookie: String?,
        expected: ClaudeCredentialRouting)
    {
        #expect(ClaudeCredentialRouting.resolve(tokenAccountToken: token, manualCookieHeader: cookie) == expected)
    }
}
