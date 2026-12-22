import Foundation

@MainActor
extension UsageStore {
    func scheduleMemoryPressureRelief() {
        // Restart a running cycle: state retained after its last pass would otherwise stay resident.
        self.memoryPressureReliefTask?.cancel()
        self.memoryPressureReliefTask = Task.detached(priority: .utility) {
            // Scans in the same burst reuse the decoded ledger, so drop it only after 30 quiet seconds.
            for (delay, isQuiet) in [(Duration.seconds(2), false), (.seconds(8), false), (.seconds(20), true)] {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await MemoryPressureRelief.release(includingIdleScans: isQuiet)
            }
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
