import Foundation

// swiftformat:disable:next redundantSendable
struct AntigravityQuotaSummaryGroup: Sendable, Equatable {
    let displayName: String
    let description: String?
    let buckets: [AntigravityQuotaSummaryBucket]
}

// swiftformat:disable:next redundantSendable
struct AntigravityQuotaSummaryBucket: Sendable, Equatable {
    let bucketId: String
    let displayName: String
    let remainingFraction: Double?
    let resetTime: Date?
    let resetDescription: String?
    let disabled: Bool
    let window: String?
}

extension AntigravityStatusProbe {
    static func parseQuotaSummaryResponse(_ data: Data) throws -> AntigravityStatusSnapshot {
        try JSONDecoder().decode(AntigravityQuotaSummaryResponse.self, from: data).snapshot()
    }

    static func parseCLIUsageReport(_ data: Data) throws -> AntigravityStatusSnapshot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let report = try decoder.decode(QuotaSummaryCLIReport.self, from: data)
        let snapshot: AntigravityStatusSnapshot
        if let command = report.command {
            guard report.status == "SUCCESS", command.name == "usage" else {
                throw AntigravityStatusProbeError.parseFailed("Unsuccessful CLI usage report")
            }
            snapshot = try Self.quotaSummarySnapshot(command.data)
        } else {
            guard report.status == nil else {
                throw AntigravityStatusProbeError.parseFailed("Missing CLI usage command")
            }
            snapshot = try decoder.decode(AntigravityQuotaSummaryResponse.self, from: data).snapshot()
        }
        guard snapshot.hasKnownQuotaSummary else {
            throw AntigravityStatusProbeError.parseFailed("CLI usage report has no known quota")
        }
        return snapshot
    }

    fileprivate static func quotaSummarySnapshot(_ payload: QuotaSummaryPayload) throws -> AntigravityStatusSnapshot {
        let groups = (payload.groups ?? []).compactMap(self.quotaSummaryGroup(from:))
        guard !groups.isEmpty else {
            throw AntigravityStatusProbeError.parseFailed("Missing quota groups")
        }
        return AntigravityStatusSnapshot(groups: groups)
    }

    private static func quotaSummaryGroup(from payload: QuotaSummaryGroupPayload) -> AntigravityQuotaSummaryGroup? {
        let buckets = (payload.buckets ?? []).compactMap(self.quotaSummaryBucket(from:))
        guard !buckets.isEmpty else { return nil }
        return AntigravityQuotaSummaryGroup(
            displayName: self.nonEmpty(payload.displayName ?? payload.name) ?? "Quota",
            description: payload.description,
            buckets: buckets)
    }

    private static func quotaSummaryBucket(from payload: QuotaSummaryBucketPayload) -> AntigravityQuotaSummaryBucket? {
        guard let bucketId = self.nonEmpty(payload.bucketId ?? payload.id) else { return nil }
        let resetTime = payload.resetTime.flatMap { Self.parseDate($0) }
        return AntigravityQuotaSummaryBucket(
            bucketId: bucketId,
            displayName: self.nonEmpty(payload.displayName ?? payload.name) ?? bucketId,
            remainingFraction: payload.remainingFraction ?? payload.remaining?.remainingFraction,
            resetTime: resetTime,
            resetDescription: payload.description,
            disabled: payload.disabled ?? false,
            window: payload.window)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return value.isEmpty ? nil : value
    }
}

private struct QuotaSummaryCLIReport: Decodable {
    let status: String?
    let command: Command?

    struct Command: Decodable {
        let name: String
        let data: QuotaSummaryPayload
    }
}

struct AntigravityQuotaSummaryResponse: Decodable {
    private let code: CodeValue?
    private let response: QuotaSummaryPayload?
    private let summary: QuotaSummaryPayload?
    private let description: String?
    private let groups: [QuotaSummaryGroupPayload]?

    func snapshot() throws -> AntigravityStatusSnapshot {
        if let invalid = self.code?.failure {
            throw AntigravityStatusProbeError.apiError(invalid)
        }
        let root = self.groups.map { QuotaSummaryPayload(description: self.description, groups: $0) }
        guard let payload = self.response ?? self.summary ?? root else {
            throw AntigravityStatusProbeError.parseFailed("Missing quota summary")
        }
        return try AntigravityStatusProbe.quotaSummarySnapshot(payload)
    }
}

private struct QuotaSummaryPayload: Decodable {
    let description: String?
    let groups: [QuotaSummaryGroupPayload]?
}

private struct QuotaSummaryGroupPayload: Decodable {
    let displayName: String?
    let name: String?
    let description: String?
    let buckets: [QuotaSummaryBucketPayload]?
}

private struct QuotaSummaryBucketPayload: Decodable {
    let bucketId: String?
    let id: String?
    let displayName: String?
    let name: String?
    let description: String?
    let disabled: Bool?
    let remainingFraction: Double?
    let remaining: QuotaSummaryRemainingPayload?
    let resetTime: String?
    let window: String?
}

private struct QuotaSummaryRemainingPayload: Decodable {
    let remainingFraction: Double?

    private enum CodingKeys: String, CodingKey {
        case remainingFraction
        case oneofCase = "case"
        case value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let remainingFraction = try container.decodeIfPresent(Double.self, forKey: .remainingFraction) {
            self.remainingFraction = remainingFraction
            return
        }
        let oneofCase = try container.decodeIfPresent(String.self, forKey: .oneofCase)
        self.remainingFraction = oneofCase == "remainingFraction"
            ? try container.decodeIfPresent(Double.self, forKey: .value) : nil
    }
}

private struct CodeValue: Decodable {
    let failure: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self.failure = value == 0 ? nil : String(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self.failure = ["ok", "success", "0"].contains(value.lowercased()) ? nil : value
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported code type")
    }
}
