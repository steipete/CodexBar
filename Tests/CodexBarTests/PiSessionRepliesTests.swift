import Foundation
import Testing
@testable import CodexBarCore

struct PiSessionRepliesTests {
    @Test
    func `packed replies come back unchanged from the cache`() throws {
        let largest = PiPackedUsage(
            inputTokens: .max,
            cacheReadTokens: 0,
            cacheWriteTokens: 127,
            outputTokens: 128,
            totalTokens: 1 << 40,
            costNanos: .max,
            costSampleCount: 1,
            usageSampleCount: 1)
        let replies = [
            "a1": Self.reply("codex", "2026-09-10", "gpt-5.4"),
            "tab\t\"quote\"\nline": Self.reply("claude", "2026-09-10", "claude-sonnet-4-5"),
            "Antwort 🦞": Self.reply("codex", "2026-09-10", "gpt-5.4", largest),
            String(repeating: "x", count: 1024): Self.reply("pi", "2026-09-11", "vendor/model"),
        ]
        let packed = PiSessionReplies(replies)
        #expect(packed.byEntryID() == replies)
        let restored = try JSONDecoder().decode(PiSessionReplies.self, from: JSONEncoder().encode(packed))
        #expect(restored == packed)
        #expect(restored.byEntryID() == replies)
        #expect(PiSessionReplies([:]).byEntryID()?.isEmpty == true)
    }

    @Test
    func `damaged replies are not read as fewer replies`() throws {
        let packed = PiSessionReplies(["a1": Self.reply("codex", "2026-09-10", "gpt-5.4")])
        var object = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(packed)) as? [String: Any])
        let bytes = try #require((object["bytes"] as? String).flatMap { Data(base64Encoded: $0) })
        for damaged in [bytes.dropLast(), bytes + [0], [9] + bytes.dropFirst(), Data(repeating: 0xFF, count: 12)] {
            object["bytes"] = Data(damaged).base64EncodedString()
            let restored = try JSONDecoder().decode(
                PiSessionReplies.self, from: JSONSerialization.data(withJSONObject: object))
            #expect(restored.byEntryID() == nil)
        }
    }

    private static func reply(
        _ provider: String,
        _ day: String,
        _ model: String,
        _ usage: PiPackedUsage = .init(
            inputTokens: 300,
            outputTokens: 5,
            totalTokens: 305,
            costNanos: 1_234_567,
            costSampleCount: 1,
            usageSampleCount: 1)) -> PiSessionReply
    {
        PiSessionReply(providerRawValue: provider, dayKey: day, modelName: model, usage: usage)
    }
}
