import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum VertexAIFetchError: LocalizedError, Sendable {
    case unauthorized
    case forbidden
    case noProject
    case networkError(Error)
    case invalidResponse(String)
    case noData

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            "Vertex AI request unauthorized. Run `gcloud auth application-default login`."
        case .forbidden:
            "Access forbidden. Check your IAM permissions for Cloud Monitoring."
        case .noProject:
            "No Google Cloud project configured. Run `gcloud config set project PROJECT_ID`."
        case let .networkError(error):
            "Vertex AI network error: \(error.localizedDescription)"
        case let .invalidResponse(message):
            "Vertex AI response was invalid: \(message)"
        case .noData:
            "No Vertex AI usage data found for the current project."
        }
    }
}

public struct VertexAIUsageResponse: Sendable {
    public let requestsUsedPercent: Double
    public let tokensUsedPercent: Double?
    public let resetsAt: Date?
    public let resetDescription: String?
    public let rawData: String?

    public init(
        requestsUsedPercent: Double,
        tokensUsedPercent: Double?,
        resetsAt: Date?,
        resetDescription: String?,
        rawData: String?)
    {
        self.requestsUsedPercent = requestsUsedPercent
        self.tokensUsedPercent = tokensUsedPercent
        self.resetsAt = resetsAt
        self.resetDescription = resetDescription
        self.rawData = rawData
    }
}

public enum VertexAIUsageFetcher {
    private static let log = CodexBarLog.logger(LogCategories.provider(.vertexai, scope: "fetcher"))

    // Cloud Monitoring API endpoint for time series
    private static let monitoringEndpoint = "https://monitoring.googleapis.com/v3/projects"
    private static let usageWindowSeconds: TimeInterval = 24 * 60 * 60

    public static func fetchUsage(
        accessToken: String,
        projectId: String?,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) async throws -> VertexAIUsageResponse
    {
        guard let projectId, !projectId.isEmpty else {
            throw VertexAIFetchError.noProject
        }

        func quotas(_ metric: String) async throws -> [QuotaKey: Double] {
            let filter = """
            metric.type="serviceruntime.googleapis.com/quota/\(metric)" \
            AND resource.type="consumer_quota" \
            AND resource.label.service="aiplatform.googleapis.com"
            """
            return try await Self.fetchTimeSeries(
                accessToken: accessToken,
                projectId: projectId,
                filter: filter,
                transport: transport)
        }

        let usageByKey = try await quotas("allocation/usage")
        let limitByKey = try await quotas("limit")
        var maxPercent: Double?
        var matchedCount = 0
        var matchedLimitKeys: Set<QuotaKey> = []
        for (usageKey, usage) in usageByKey {
            guard let (limitKey, limit) = Self.matchingLimit(for: usageKey, in: limitByKey) else { continue }
            matchedLimitKeys.insert(limitKey)
            matchedCount += 1
            let percent = (usage / limit) * 100.0
            maxPercent = max(maxPercent ?? percent, percent)
        }

        guard let usedPercent = maxPercent else { throw VertexAIFetchError.noData }

        Self.log.debug("Quota series preview", metadata: [
            "usageKeys": Self.previewKeys(usageByKey),
            "limitKeys": Self.previewKeys(limitByKey),
        ])
        Self.log.info("Parsed quota", metadata: [
            "usedPercent": "\(usedPercent)",
            "usageSeries": "\(usageByKey.count)",
            "limitSeries": "\(limitByKey.count)",
            "matchedSeries": "\(matchedCount)",
            "unmatchedUsage": "\(usageByKey.count - matchedCount)",
            "unmatchedLimit": "\(limitByKey.count - matchedLimitKeys.count)",
        ])

        return VertexAIUsageResponse(
            requestsUsedPercent: usedPercent,
            tokensUsedPercent: nil,
            resetsAt: nil,
            resetDescription: nil,
            rawData: nil)
    }

    private static func matchingLimit(
        for usageKey: QuotaKey,
        in limitByKey: [QuotaKey: Double]) -> (key: QuotaKey, value: Double)?
    {
        if let exactLimit = limitByKey[usageKey], exactLimit > 0 {
            return (usageKey, exactLimit)
        }

        guard usageKey.limitName.isEmpty else { return nil }
        var candidate: (key: QuotaKey, value: Double)?
        for entry in limitByKey where entry.value > 0
            && entry.key.quotaMetric == usageKey.quotaMetric && entry.key.location == usageKey.location
        {
            guard candidate == nil else { return nil }
            candidate = entry
        }
        return candidate
    }

    private struct MonitoringTimeSeriesResponse: Decodable {
        let timeSeries: [MonitoringTimeSeries]?
        let nextPageToken: String?
    }

    private struct MonitoringTimeSeries: Decodable {
        let metric: MonitoringLabels
        let resource: MonitoringLabels
        let points: [MonitoringPoint]
    }

    private struct MonitoringLabels: Decodable {
        let type: String?
        let labels: [String: String]?
    }

    private struct MonitoringPoint: Decodable {
        let value: MonitoringValue
    }

    private struct MonitoringValue: Decodable {
        let doubleValue: Double?
        let int64Value: String?

        var number: Double? {
            self.doubleValue ?? self.int64Value.flatMap(Double.init)
        }
    }

    private struct QuotaKey: Hashable {
        let quotaMetric: String
        let limitName: String
        let location: String
    }

    private static func fetchTimeSeries(
        accessToken: String,
        projectId: String,
        filter: String,
        transport: any ProviderHTTPTransport) async throws -> [QuotaKey: Double]
    {
        let now = Date()
        let start = now.addingTimeInterval(-Self.usageWindowSeconds)
        let formatter = ISO8601DateFormatter()
        var pageToken: String?
        var seenPageTokens: Set<String> = []
        var buckets: [QuotaKey: Double] = [:]
        let decoder = JSONDecoder()
        guard var components = URLComponents(
            string: "\(Self.monitoringEndpoint)/\(projectId)/timeSeries")
        else {
            throw VertexAIFetchError.invalidResponse("Invalid Monitoring URL")
        }

        let query = [
            URLQueryItem(name: "filter", value: filter),
            URLQueryItem(name: "interval.startTime", value: formatter.string(from: start)),
            URLQueryItem(name: "interval.endTime", value: formatter.string(from: now)),
            URLQueryItem(name: "aggregation.alignmentPeriod", value: "3600s"),
            URLQueryItem(name: "aggregation.perSeriesAligner", value: "ALIGN_MAX"),
            URLQueryItem(name: "view", value: "FULL"),
        ]
        repeat {
            var queryItems = query
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = queryItems

            guard let url = components.url else {
                throw VertexAIFetchError.invalidResponse("Invalid Monitoring URL")
            }

            var request = URLRequest(url: url)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 30

            let response: ProviderHTTPResponse

            do {
                response = try await transport.response(for: request)
            } catch {
                throw VertexAIFetchError.networkError(error)
            }

            switch response.statusCode {
            case 401:
                throw VertexAIFetchError.unauthorized
            case 403:
                throw VertexAIFetchError.forbidden
            case 200:
                break
            default:
                let body = String(data: response.data, encoding: .utf8) ?? ""
                throw VertexAIFetchError.invalidResponse("HTTP \(response.statusCode): \(body)")
            }

            let decoded = try decoder.decode(MonitoringTimeSeriesResponse.self, from: response.data)
            for entry in decoded.timeSeries ?? [] {
                guard let key = Self.quotaKey(from: entry),
                      let value = entry.points.lazy.compactMap(\.value.number).max()
                else { continue }
                buckets[key] = max(buckets[key] ?? 0, value)
            }
            // Retain this distinct page before stopping a repeated cursor.
            guard let nextToken = decoded.nextPageToken, !nextToken.isEmpty,
                  seenPageTokens.insert(nextToken).inserted else { break }
            guard seenPageTokens.count < 100 else {
                throw VertexAIFetchError.invalidResponse("Monitoring page limit exceeded")
            }
            pageToken = nextToken
        } while true

        return buckets
    }

    private static func quotaKey(from series: MonitoringTimeSeries) -> QuotaKey? {
        let metricLabels = series.metric.labels ?? [:]
        let resourceLabels = series.resource.labels ?? [:]
        let quotaMetric = metricLabels["quota_metric"]
            ?? resourceLabels["quota_id"]
        guard let quotaMetric, !quotaMetric.isEmpty else { return nil }
        let limitName = metricLabels["limit_name"] ?? ""
        let location = resourceLabels["location"] ?? "global"
        return QuotaKey(quotaMetric: quotaMetric, limitName: limitName, location: location)
    }

    private static func previewKeys(_ map: [QuotaKey: Double]) -> String {
        let maxCount = 3
        let keys = map.keys.prefix(maxCount).map { key in
            "\(key.quotaMetric)|\(key.limitName)|\(key.location)"
        }
        let suffix = map.count > maxCount ? " +\(map.count - maxCount)" : ""
        return keys.joined(separator: ", ") + suffix
    }
}
