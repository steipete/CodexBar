import Foundation

public struct OpenAIOrgRateLimits: Sendable, Equatable {
    public struct Limit: Sendable, Equatable {
        public let tokensPerMinute: Int
        public let requestsPerMinute: Int?

        public init(tokensPerMinute: Int, requestsPerMinute: Int? = nil) {
            self.tokensPerMinute = tokensPerMinute
            self.requestsPerMinute = requestsPerMinute
        }
    }

    public let byModel: [String: Limit]
    public let projectsSampled: Int
    public let truncated: Bool
    public let fetchedAt: Date

    public init(byModel: [String: Limit], projectsSampled: Int, truncated: Bool, fetchedAt: Date) {
        self.byModel = byModel
        self.projectsSampled = projectsSampled
        self.truncated = truncated
        self.fetchedAt = fetchedAt
    }
}

public struct OpenAIOrgLimitResolver: Sendable {
    public let manual: [ProviderModelRateLimit]
    public let projectCaps: OpenAIOrgRateLimits?

    public init(manual: [ProviderModelRateLimit], projectCaps: OpenAIOrgRateLimits?) {
        self.manual = ProviderModelRateLimit.validated(manual)
        self.projectCaps = projectCaps
    }

    public func resolve(_ model: String) -> OpenAIOrgRateLimits.Limit? {
        guard let key = self.manualLimitKey(for: model),
              let entry = self.manual.first(where: { $0.model == key }) else { return nil }
        return .init(tokensPerMinute: entry.tokensPerMinute, requestsPerMinute: entry.requestsPerMinute)
    }

    public func manualLimitKey(for model: String) -> String? {
        Self.matchKey(model, in: self.manual.lazy.map(\.model))
    }

    public func projectCap(for model: String) -> OpenAIOrgRateLimits.Limit? {
        guard let limits = self.projectCaps?.byModel else { return nil }
        return Self.matchKey(model, in: limits.keys).flatMap { limits[$0] }
    }

    private static func matchKey(_ model: String, in keys: some Collection<String>) -> String? {
        if keys.contains(model) { return model }
        // Only dated snapshots inherit a family limit (gpt-5 covers gpt-5-2025-08-07, gpt-4 covers gpt-4-0613);
        // distinct models such as gpt-5-mini have their own limits.
        return keys.lazy.filter { key in
            guard model.hasPrefix(key + "-") else { return false }
            return model.dropFirst(key.count + 1).wholeMatch(of: /\d{4}-\d{2}-\d{2}|\d{4}/) != nil
        }.max { $0.count < $1.count }
    }
}

public struct OpenAIOrgLimitUtilization: Sendable, Equatable {
    public let limit: OpenAIOrgRateLimits.Limit
    public let pooledModels: [String]
    public let latestTPMPercent: Double
    public let peakTPMPercent: Double
    public let peakRPMPercent: Double?
}

extension OpenAILiveUsageSnapshot {
    public func utilization(
        for filter: OpenAILiveUsageModelFilter,
        limits: OpenAIOrgLimitResolver) -> OpenAIOrgLimitUtilization?
    {
        // Project-scoped usage is only a slice of the org-wide traffic that org limits apply to.
        guard self.projectID == nil,
              case let .model(name) = filter,
              let key = limits.manualLimitKey(for: name), let limit = limits.resolve(name) else { return nil }
        let pooledModels = self.modelNames.filter { limits.manualLimitKey(for: $0) == key }
        return self.utilization(for: pooledModels, limit: limit)
    }

    private func utilization(
        for pooledModels: [String],
        limit: OpenAIOrgRateLimits.Limit) -> OpenAIOrgLimitUtilization
    {
        let members = Set(pooledModels)
        let frontier = self.reportingFrontier
        let points = self.series { members.contains($0.name) }
        let latest = points.first { $0.start == frontier }
        let reported = points.lazy.filter { !$0.isPending }
        // Typed intermediates keep older Swift toolchains from timing out on type-checking.
        let tpmLimit = Double(limit.tokensPerMinute)
        let latestTokens: Int = latest?.limitCountedTokens ?? 0
        let peakTokens: Int = reported.map(\.limitCountedTokens).max() ?? 0
        let peakRPMPercent = limit.requestsPerMinute.map { rpm in
            Double(reported.map(\.limitCountedRequests).max() ?? 0) / Double(rpm) * 100
        }
        return OpenAIOrgLimitUtilization(
            limit: limit,
            pooledModels: pooledModels,
            latestTPMPercent: Double(latestTokens) / tpmLimit * 100,
            peakTPMPercent: Double(peakTokens) / tpmLimit * 100,
            peakRPMPercent: peakRPMPercent)
    }

    public func modelRows(limits: OpenAIOrgLimitResolver) -> [ModelRow] {
        self.modelNames.map { name in
            self.modelRow(
                name,
                utilization: self.utilization(for: .model(name), limits: limits),
                projectCap: limits.projectCap(for: name)?.tokensPerMinute)
        }
    }

    public func highestUtilization(limits: OpenAIOrgLimitResolver) -> ModelRow? {
        guard self.projectID == nil, !limits.manual.isEmpty else { return nil }
        // Dated snapshots sharing one limit also share one peak. Only the winner needs a model summary.
        let pools = Dictionary(grouping: self.modelNames, by: limits.manualLimitKey(for:))
        var best: (name: String, usage: OpenAIOrgLimitUtilization)?
        for (key, names) in pools {
            guard let key, let limit = limits.resolve(key), let name = names.min() else { continue }
            let usage = self.utilization(for: names, limit: limit)
            if let best {
                let peak = best.usage.peakTPMPercent
                if usage.peakTPMPercent < peak || (usage.peakTPMPercent == peak && name > best.name) { continue }
            }
            best = (name, usage)
        }
        return best.map {
            self.modelRow($0.name, utilization: $0.usage, projectCap: limits.projectCap(for: $0.name)?.tokensPerMinute)
        }
    }
}
