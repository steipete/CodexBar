import Foundation
@testable import CodexBarCore

enum CostUsageLogFixture {
    static func claude(
        timestamp: String,
        model: String,
        usage: (input: Int, cacheCreation: Int?, cacheRead: Int?, output: Int),
        messageID: String? = nil,
        requestID: String? = nil,
        sessionID: String? = nil,
        isSidechain: Bool? = nil,
        metadata: [String: Any]? = nil,
        cwd: String? = nil) -> [String: Any]
    {
        var tokens: [String: Any] = ["input_tokens": usage.input, "output_tokens": usage.output]
        tokens["cache_creation_input_tokens"] = usage.cacheCreation
        tokens["cache_read_input_tokens"] = usage.cacheRead
        var message: [String: Any] = ["model": model, "usage": tokens]
        message["id"] = messageID
        var entry: [String: Any] = ["type": "assistant", "timestamp": timestamp, "message": message]
        entry["requestId"] = requestID
        entry["sessionId"] = sessionID
        entry["isSidechain"] = isSidechain
        entry["metadata"] = metadata
        entry["cwd"] = cwd
        return entry
    }
}

extension CostUsageTestEnvironment {
    func claudeOptions() -> CostUsageScanner.Options {
        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [self.claudeProjectsRoot],
            cacheRoot: self.cacheRoot)
        options.refreshMinIntervalSeconds = 0
        return options
    }

    func dailyReport(provider: UsageProvider, day: Date, options: CostUsageScanner.Options) -> CostUsageDailyReport {
        CostUsageScanner.loadDailyReport(provider: provider, since: day, until: day, now: day, options: options)
    }
}
