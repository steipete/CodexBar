import Foundation
import Testing
@testable import CodexBarCore

struct GoogleAIUltraProviderTests {
    @Test
    func `only the user export supplies quota and rereading preserves the observation time`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appendingPathComponent(".codexbar/googleaiultra.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = ProviderCutoverTestSupport.context(environment: ["HOME": home.path], runtime: .cli)
        let pipeline = GoogleAIUltraProviderDescriptor.descriptor.fetchPlan.pipeline
        let missing = await pipeline.fetch(context: context, provider: .googleaiultra)
        guard case let .failure(error) = missing.result else {
            Issue.record("Expected instructions for exporting a report")
            return
        }
        #expect(error.localizedDescription.contains("hermes usage --provider google-ai-ultra --json"))
        let report = #"""
        {"provider":"google-ai-ultra","source":"google","title":"Account limits","plan":null,
         "fetched_at":"2023-01-01T00:00:00.123456+00:00","details":[],"unavailable_reason":null,
         "windows":[{"label":"Monthly allowance","used_percent":24.5,"resets_at":null,"detail":null}]}
        """#
        try Data(report.utf8).write(to: url)
        for _ in 0..<2 {
            let outcome = await pipeline.fetch(context: context, provider: .googleaiultra)
            let result = try outcome.result.get()
            #expect(result.observedAt == result.usage.updatedAt)
            #expect(result.usage.primary?.usedPercent == 24.5)
            #expect(abs(result.usage.updatedAt.timeIntervalSince1970 - 1_672_531_200.123) < 0.001)
        }
    }
}
