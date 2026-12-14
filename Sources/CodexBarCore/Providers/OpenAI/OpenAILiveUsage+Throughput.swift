import Foundation

extension OpenAILiveUsageSnapshot {
    public var throughput: ProviderThroughputSnapshot {
        let points = self.series(for: .allModels)
        let summary = self.summary(of: points)
        return ProviderThroughputSnapshot(
            minutes: points.map {
                .init(
                    start: $0.start,
                    totalTokens: $0.totalTokens,
                    requests: $0.requests,
                    isPending: $0.isPending)
            },
            frontier: summary.latestMinuteStart,
            latestTokensPerMinute: summary.latestMinuteStart == nil ? nil : summary.latestTPM,
            peakTokensPerMinute: summary.peakTPM,
            peakAt: summary.peakMinuteStart,
            fiveMinuteAverageTokensPerMinute: summary.fiveMinuteAverageTPM,
            models: self.modelNames.map { name in
                let points = self.series(for: .model(name))
                let summary = self.summary(of: points)
                return .init(
                    name: name,
                    latestTPM: summary.latestTPM,
                    peakTPM: summary.peakTPM,
                    totalTokens: summary.totalTokens,
                    peakLimitCountedTokens: points.lazy.filter { !$0.isPending }.map(\.limitCountedTokens).max() ?? 0,
                    limitCountedTokensByMinute: points.map(\.limitCountedTokens))
            },
            windowMinutes: self.windowMinutes,
            fetchedAt: self.fetchedAt,
            projectID: self.projectID)
    }
}
