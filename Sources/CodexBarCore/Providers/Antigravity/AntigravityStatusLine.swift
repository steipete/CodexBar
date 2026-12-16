import Foundation

/// The agy callback publishes only quota fields. Reading its snapshot never launches a CLI or network request.
package enum AntigravityStatusLine {
    struct Bucket: Codable, Equatable {
        let fraction: Double?
        let amount: Double?
        let reset: Date?
    }

    struct Snapshot: Codable {
        let capturedAt: Date
        let quota: [String: Bucket]

        func usage(updatedAt: Date = Date()) throws -> UsageSnapshot {
            var groups: [String: [AntigravityQuotaSummaryBucket]] = [:]
            var amounts: [ProviderDetailSection.Row] = []
            for (id, bucket) in self.quota.sorted(by: { $0.key < $1.key }) {
                let name = AntigravityStatusLine.groupName(for: id)
                if let fraction = bucket.fraction {
                    groups[name, default: []].append(AntigravityQuotaSummaryBucket(
                        bucketId: id,
                        displayName: id,
                        remainingFraction: fraction,
                        resetTime: bucket.reset.flatMap(AntigravityStatusLine.knownReset),
                        resetDescription: nil,
                        disabled: false,
                        window: nil))
                } else if let amount = bucket.amount {
                    try amounts.append(ProviderDetailSection.Row(
                        label: id, value: amount.formatted(), usageValue: amount))
                }
            }
            var details = try amounts.isEmpty ? [] : [ProviderDetailSection(
                title: "Remaining",
                rows: Array(amounts.prefix(ProviderDetailSection.maximumRowsPerSection)))]
            guard !groups.isEmpty || !amounts.isEmpty else { throw StatusLineError.noSnapshot }
            try details.append(ProviderDetailSection(
                title: "Source",
                rows: [.init(label: "Updated", value: self.capturedAt.formatted())]))
            guard !groups.isEmpty else {
                return UsageSnapshot(primary: nil, secondary: nil, details: details, updatedAt: updatedAt)
            }
            let sortedGroups = groups.sorted { $0.key < $1.key }.map { name, buckets in
                AntigravityQuotaSummaryGroup(displayName: name, description: nil, buckets: buckets)
            }
            let summary = AntigravityQuotaSummary(description: nil, groups: sortedGroups)
            let usage = try AntigravityStatusSnapshot.usageSnapshot(
                from: summary, accountEmail: nil, accountPlan: nil, updatedAt: updatedAt)
            return usage.replacing(details: .value(details))
        }
    }

    private struct Event: Decodable {
        let quota: [String: InputBucket]?
    }

    private struct InputBucket: Decodable {
        let remainingFraction: Double?
        let remainingAmount: Double?
        let resetTime: String?
        let resetInSeconds: Double?
        let disabled: Bool?

        func normalized(at observedAt: Date) -> Bucket? {
            guard self.disabled != true else { return nil }
            let fraction = self.remainingFraction.flatMap { (0...1).contains($0) ? $0 : nil }
            let amount = self.remainingAmount.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            guard fraction != nil || amount != nil else { return nil }
            let absoluteReset = self.resetTime.flatMap { try? Date($0, strategy: .iso8601) } ??
                self.resetTime.flatMap { try? Date($0, strategy: .iso8601.time(includingFractionalSeconds: true)) }
            let reset = absoluteReset.flatMap(AntigravityStatusLine.knownReset) ??
                self.resetInSeconds.flatMap { $0 > 0 ? observedAt.addingTimeInterval($0) : nil }
            return Bucket(fraction: fraction, amount: amount, reset: reset)
        }
    }

    enum StatusLineError: LocalizedError {
        case noSnapshot
        case invalidData

        var errorDescription: String? {
            switch self {
            case .noSnapshot:
                "Waiting for an agy statusLine quota. Configure codexbar antigravity-statusline and open agy."
            case .invalidData:
                "The Antigravity statusLine quota snapshot could not be read."
            }
        }
    }

    static func fileURL(home: URL) -> URL {
        home.appendingPathComponent(".codexbar/antigravity/statusline.json")
    }

    static func homeURL(environment: [String: String]) -> URL {
        environment["HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ??
            FileManager.default.homeDirectoryForCurrentUser
    }

    package static func capture(
        from input: FileHandle,
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        try self.capture(
            self.readBounded(input),
            at: Date(),
            to: self.fileURL(home: self.homeURL(environment: environment)))
    }

    package static func captureFailureDescription(_ error: any Error) -> String {
        let reason = if error is DecodingError {
            "The agy event was not valid quota JSON."
        } else if case StatusLineError.invalidData = error {
            "The agy event exceeded the supported input size."
        } else {
            // Do not include file paths or raw event contents in callback diagnostics.
            "The snapshot could not be saved. Check free disk space and HOME directory permissions."
        }
        return "Could not capture the Antigravity status line. \(reason) " +
            "After fixing the problem, retry the callback and re-enable the status line or restart agy."
    }

    static func capture(_ data: Data, at observedAt: Date, to url: URL) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let event = try decoder.decode(Event.self, from: data)
        var quota: [String: Bucket] = [:]
        for (id, bucket) in event.quota ?? [:] where !id.isEmpty && id.utf8.count <= 100 {
            quota[id] = bucket.normalized(at: observedAt)
        }
        // agy also sends redraws with no quota, for example while signing in.
        guard !quota.isEmpty else { return }
        try PrivateFileWriteLock.withLock(for: url) {
            if let last = try? self.read(from: url) {
                guard observedAt >= last.capturedAt else { return }
                // Coalesce identical redraws. Only a real CLI event can advance the observation time.
                if last.quota == quota, observedAt.timeIntervalSince(last.capturedAt) < 60 { return }
            }
            let snapshot = Snapshot(capturedAt: observedAt, quota: quota)
            try CredentialFileWriter.writePrivate(JSONEncoder().encode(snapshot), to: url)
        }
    }

    static func read(from url: URL) throws -> Snapshot {
        guard FileManager.default.fileExists(atPath: url.path) else { throw StatusLineError.noSnapshot }
        guard try (url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw StatusLineError.invalidData
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try JSONDecoder().decode(Snapshot.self, from: self.readBounded(file))
    }

    private static func readBounded(_ file: FileHandle) throws -> Data {
        let limit = 1_048_576
        var data = Data()
        while let chunk = try file.read(upToCount: min(65536, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw StatusLineError.invalidData }
        }
        return data
    }

    /// agy uses the Unix epoch for an untouched quota with no reset scheduled.
    private static func knownReset(_ date: Date) -> Date? {
        date.timeIntervalSince1970 > 0 ? date : nil
    }

    private static func groupName(for id: String) -> String {
        let normalized = id.lowercased().replacingOccurrences(of: "_", with: "-")
        let suffix = ["-five-hour", "-5-hour", "-5h", "-session", "-weekly"].first { normalized.hasSuffix($0) }
        let group = String(normalized.dropLast(suffix?.count ?? 0))
        // Provider-specific by design: "gemini" is an agy quota-family key, not the separate Gemini provider.
        switch group {
        case "gemini": return "Gemini"
        case "3p", "third-party", "claude-gpt": return "Claude/GPT"
        default: return group.replacingOccurrences(of: "-", with: " ").localizedCapitalized
        }
    }
}

struct AntigravityStatusLineFetchStrategy: ProviderFetchStrategy {
    let id = "antigravity.statusline"
    let kind: ProviderFetchKind = .localProbe

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let home = AntigravityStatusLine.homeURL(environment: context.env)
        let snapshot = try AntigravityStatusLine.read(from: AntigravityStatusLine.fileURL(home: home))
        return try self.makeResult(
            usage: snapshot.usage(), sourceLabel: "statusline", observedAt: snapshot.capturedAt)
    }

    func diagnostic(forPriorFailure error: Error) -> String? {
        guard let failure = error as? AntigravityStatusProbeError, failure == .authenticationRequired else {
            return nil
        }
        return "Showing the last statusLine snapshot. " + failure.localizedDescription
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        context.sourceMode == .auto && !(error is CancellationError)
    }
}
