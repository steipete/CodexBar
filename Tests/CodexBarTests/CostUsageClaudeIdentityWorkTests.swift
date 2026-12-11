import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageClaudeIdentityWorkTests {
    @Test
    func `ordinary request identities need no Foundation trims`() {
        let work = CostUsageScanner.ClaudeScanWorkRecorder()
        CostUsageScanner.withClaudeScanWorkRecorderForTesting(work) {
            for index in 0..<1000 {
                let message = "message-\(index)"
                let request = "request-\(index)"
                let session = "session-\(index)"
                #expect(CostUsageScanner.claudeCanonicalRowKey(Self.row(
                    message: message, request: request, session: session)) ==
                    .request(messageId: message, requestId: request, providerScope: 0))
                #expect(CostUsageScanner.claudeCanonicalRowKey(Self.row(
                    message: message, request: nil, session: session)) ==
                    .session(sessionId: session, messageId: message, isVertexAI: false))
            }
        }
        print("[claude-identity-work] keys=2000 Foundation_trims=\(work.snapshot().identifierTrims)")
        #expect(work.snapshot().identifierTrims == 0)
    }

    @Test
    func `content checks preserve Foundation whitespace and original identifier bytes`() {
        let values = [
            "", " \t\r\n", " message ", "message\n", "\0message", "\u{1F}",
            "\u{85}", "\u{A0}", "\u{200B}", "\u{FEFF}", "\u{200B}message", "😀", "e\u{301}",
        ]
        for value in values {
            let hasContent = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            for vertex in [false, true] {
                let scope = hasContent ? 0 : (vertex ? 2 : 1)
                let request = Self.row(message: value, request: value, session: value, vertex: vertex)
                #expect(CostUsageScanner.claudeCanonicalRowKey(request) ==
                    .request(messageId: value, requestId: value, providerScope: scope))
                let session = Self.row(message: value, request: nil, session: value, vertex: vertex)
                let expected: CostUsageScanner.ClaudeRowKey? = hasContent
                    ? .session(sessionId: value, messageId: value, isVertexAI: vertex) : nil
                #expect(CostUsageScanner.claudeCanonicalRowKey(session) == expected)
                if case let .request(messageID, requestID, _) = CostUsageScanner.claudeCanonicalRowKey(request) {
                    #expect(Array(messageID.utf8) == Array(value.utf8))
                    #expect(Array(requestID.utf8) == Array(value.utf8))
                }
            }
        }
        #expect(CostUsageScanner.claudeCanonicalRowKey(Self.row(message: nil, request: "request")) == nil)
        #expect(CostUsageScanner.claudeCanonicalRowKey(Self.row(message: "message", request: nil)) == nil)
    }

    private static func row(
        message: String?, request: String?, session: String? = nil, vertex: Bool = false)
        -> CostUsageScanner.ClaudeUsageRow
    {
        CostUsageScanner.ClaudeUsageRow(
            dayKey: "2026-07-01",
            model: "claude-sonnet-4-20250514",
            sessionId: session,
            messageId: message,
            requestId: request,
            timestampUnixMs: nil,
            isSidechain: false,
            pathRole: .parent,
            input: 10,
            cacheRead: 0,
            cacheCreate: 0,
            cacheCreate1h: nil,
            output: 5,
            costNanos: 0,
            costPriced: nil,
            isVertexAI: vertex)
    }
}
