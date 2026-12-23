import CodexBarCore
import Foundation

@MainActor
extension UsageStore {
    func scheduleMemoryPressureRelief() {
        // Scans in the same burst reuse the decoded ledger, so drop it only after 30 quiet seconds.
        self.memoryPressureReliefTask?.cancel()
        self.memoryPressureReliefTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(30), tolerance: .seconds(5))
            guard !Task.isCancelled else { return }
            await CostUsageStoreAccess.releaseIdleScans()
        }
    }

    func trimRebuildableCachesForMemoryPressure() -> MemoryPressureCacheTrimSummary {
        let openAIWebDebugLineCount = self.openAIWebDebugLines.count
        let summary = MemoryPressureCacheTrimSummary(openAIWebDebugLines: openAIWebDebugLineCount)

        self.openAIWebDebugLines.removeAll(keepingCapacity: false)
        self.openAIDashboardCookieImportDebugLog = nil

        return summary
    }

    #if DEBUG
    func seedRebuildableCachesForMemoryPressureProof() {
        self.openAIWebDebugLines = [
            "debug memory pressure line 1",
            "debug memory pressure line 2",
        ]
        self.openAIDashboardCookieImportDebugLog = self.openAIWebDebugLines.joined(separator: "\n")
    }
    #endif
}
