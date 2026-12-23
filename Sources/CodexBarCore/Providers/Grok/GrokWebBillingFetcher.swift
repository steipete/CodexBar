import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct GrokProductUsage: Sendable, Equatable {
    public let product: String
    public let usedPercent: Double
}

extension GrokProductUsage {
    static let compositionTolerancePercent = 1.0

    static func composing(_ products: [GrokProductUsage], creditUsagePercent: Double) -> [GrokProductUsage] {
        // Shares must compose this payload's credit percentage; any malformed entry drops the breakdown.
        guard !products.isEmpty else { return [] }
        let sum = products.reduce(0) { $0 + $1.usedPercent }
        return abs(sum - creditUsagePercent) <= Self.compositionTolerancePercent ? products : []
    }
}

public struct GrokWebBillingSnapshot: Sendable, Equatable {
    public internal(set) var usedPercent: Double?
    public internal(set) var resetsAt: Date?
    /// Full duration measured from provider period bounds, never from time remaining until reset.
    public internal(set) var windowMinutes: Int?
    public internal(set) var subscriptionTier: String?
    /// False when `usedPercent` was inferred rather than read off the wire. The credits frame can
    /// describe a billing period while carrying no percentage field at all, and that shape is
    /// reported as 0 for the surface's own no-usage-yet contract. A caller that merges two billing
    /// surfaces must not promote such a value to a published percent.
    public internal(set) var usedPercentIsWirePublished = true
    /// The parser validated an active current period with an omitted proto3 usage scalar.
    public internal(set) var usedPercentIsImplicitZero = false
    /// Shares compose this snapshot's credit `usedPercent` from the same payload before clamping; empty if unverified.
    public internal(set) var productUsage: [GrokProductUsage] = []
    /// Purchased credits from the CLI proxy, denominated in USD separately from the included quota.
    public internal(set) var prepaidBalanceUSD: Double?

    /// Overlay the CLI settings plan name. Usage percent stays on the existing credits rules.
    func applying(subscriptionTier raw: String?) -> GrokWebBillingSnapshot {
        var snapshot = self
        snapshot.subscriptionTier = GrokPlan.displayName(from: raw) ?? self.subscriptionTier
        return snapshot
    }

    /// Keep period and plan metadata a second billing surface did not publish. Usage percent
    /// always stays with the surface that produced this snapshot, so an unknown percent is
    /// never backfilled from another response. Product shares compose that same payload's
    /// `usedPercent` and are never borrowed from another billing surface.
    func completing(with other: GrokWebBillingSnapshot) -> GrokWebBillingSnapshot {
        var snapshot = self
        if let resetsAt = other.resetsAt {
            snapshot.resetsAt = resetsAt
            snapshot.windowMinutes = other.windowMinutes
        }
        snapshot.subscriptionTier = self.subscriptionTier ?? other.subscriptionTier
        snapshot.prepaidBalanceUSD = self.prepaidBalanceUSD ?? other.prepaidBalanceUSD
        return snapshot
    }
}

public enum GrokWebBillingError: LocalizedError, Sendable {
    case missingCredentials
    case emptyResponse
    case invalidResponse
    case requestFailed(Int, String)
    case rpcFailed(Int, String)
    case teamUsageUnsupported
    case parseFailed

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Grok web billing requires a signed-in grok.com browser session or `grok login`."
        case .emptyResponse:
            "Grok web billing returned no protobuf payload."
        case .invalidResponse:
            "Grok web billing returned an invalid response."
        case let .requestFailed(status, body):
            if status == 401 || status == 403 {
                Self.reauthMessage
            } else {
                "Grok web billing request failed with HTTP \(status): \(body)"
            }
        case let .rpcFailed(status, message):
            if Self.isWebKeyExchangeCredentialRejection(status: status, message: message) {
                Self.webKeyExchangeReauthMessage
            } else if Self.isAuthenticationFailure(status: status, message: message) {
                Self.reauthMessage
            } else {
                "Grok web billing RPC failed with status \(status): \(message)"
            }
        case .teamUsageUnsupported:
            "Grok team usage is unavailable from the current billing surface."
        case .parseFailed:
            "Could not parse Grok web billing usage."
        }
    }

    private static let reauthMessage =
        "Grok web billing rejected credentials. Sign in to grok.com in Chrome or run `grok login` to refresh xAI auth."
    private static let webKeyExchangeReauthMessage =
        "grok.com billing no longer accepts browser-cookie sign-in for this endpoint. Run `grok login` so CodexBar "
            + "can read usage via the Grok CLI token."

    static func isWebKeyExchangeCredentialRejection(status: Int, message: String) -> Bool {
        guard status == 16 else { return false }
        let lower = message.lowercased()
        return lower.contains("no-credentials") || lower.contains("no credentials presented")
    }

    static func isAuthenticationFailure(status: Int, message: String) -> Bool {
        if status == 16 {
            return true
        }
        guard status == 7 else { return false }
        let lower = message.lowercased()
        return lower.contains("bad-credentials") || lower.contains("unauthenticated")
            || (lower.contains("oauth2") && lower.contains("could not be validated"))
            || (lower.contains("access token")
                && (lower.contains("invalid") || lower.contains("expired")
                    || lower.contains("could not be validated")))
    }
}

public enum GrokWebBillingFetcher {
    public static let defaultEndpoint =
        URL(string: "https://grok.com/grok_api_v2.GrokBuildBilling/GetGrokCreditsConfig")!
    private static let requestTimeoutSeconds: TimeInterval = 15

    public static func fetch(
        credentials: GrokCredentials,
        session transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        endpoint: URL = Self.defaultEndpoint) async throws -> GrokWebBillingSnapshot
    {
        try await self.fetch(credentials: credentials, cookieHeader: nil, transport: transport, endpoint: endpoint)
    }

    public static func fetch(
        cookieHeader: String,
        session transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        endpoint: URL = Self.defaultEndpoint) async throws -> GrokWebBillingSnapshot
    {
        try await self.fetch(credentials: nil, cookieHeader: cookieHeader, transport: transport, endpoint: endpoint)
    }

    private static func fetch(
        credentials: GrokCredentials?,
        cookieHeader: String?,
        transport: any ProviderHTTPTransport,
        endpoint: URL) async throws -> GrokWebBillingSnapshot
    {
        var request = self.grpcRequest(
            endpoint: endpoint,
            timeout: Self.requestTimeoutSeconds,
            credentials: credentials,
            cookieHeader: cookieHeader)
        request.httpBody = Data([0x00, 0x00, 0x00, 0x00, 0x02, 0x08, 0x00])
        let isTeam = credentials.map { !$0.isExpired && $0.isTeamPrincipal } ?? false
        var canRetry = true
        while true {
            do {
                let data = try await self.grpcResponse(for: request, transport: transport)
                try self.validateGRPCWebTrailers(data)
                return try self.parseGRPCWebResponse(data)
            } catch {
                if canRetry, self.shouldRetry(error) {
                    canRetry = false
                    continue
                }
                if isTeam, case let GrokWebBillingError.rpcFailed(status, message) = error,
                   self.isTeamBillingUnavailable(status: status, message: message)
                {
                    throw GrokWebBillingError.teamUsageUnsupported
                }
                throw error
            }
        }
    }

    static func grpcRequest(
        endpoint: URL,
        timeout: TimeInterval,
        credentials: GrokCredentials?,
        cookieHeader: String?) -> URLRequest
    {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("https://grok.com", forHTTPHeaderField: "Origin")
        request.setValue("https://grok.com/?_s=usage", forHTTPHeaderField: "Referer")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("application/grpc-web+proto", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "x-grpc-web")
        request.setValue("connect-es/2.1.1", forHTTPHeaderField: "x-user-agent")
        request.setValue("CodexBar", forHTTPHeaderField: "User-Agent")
        if let credentials {
            request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let cookieHeader, !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    static func grpcResponse(for request: URLRequest, transport: any ProviderHTTPTransport) async throws -> Data {
        let response = try await self.billingResponse(for: request, transport: transport)
        try Self.validateGRPCStatusFields(Self.grpcHeaderFields(from: response.response.allHeaderFields))
        return response.data
    }

    static func billingResponse(
        for request: URLRequest, transport: any ProviderHTTPTransport) async throws -> ProviderHTTPResponse
    {
        let response: ProviderHTTPResponse
        do {
            response = try await transport.response(for: request)
        } catch let error as URLError where error.code == .badServerResponse {
            throw GrokWebBillingError.invalidResponse
        }
        guard response.statusCode == 200 else {
            let body = String(data: response.data.prefix(400), encoding: .utf8) ?? ""
            throw GrokWebBillingError.requestFailed(response.statusCode, body)
        }
        return response
    }

    private static func shouldRetry(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            return urlError.code == .timedOut || urlError.code == .networkConnectionLost
        }
        if case let GrokWebBillingError.requestFailed(status, body) = error {
            if [408, 502, 503, 504].contains(status) {
                return true
            }
            return body.localizedCaseInsensitiveContains("timeout")
                || body.localizedCaseInsensitiveContains("deadline")
        }
        guard case let GrokWebBillingError.rpcFailed(status, message) = error else { return false }
        if status == 4 {
            return true
        }
        guard status == 1 else { return false }
        return message.localizedCaseInsensitiveContains("timeout")
            || message.localizedCaseInsensitiveContains("deadline")
            || message.localizedCaseInsensitiveContains("expired")
    }

    static func parseGRPCWebResponse(_ data: Data, now: Date = Date()) throws
        -> GrokWebBillingSnapshot
    {
        let payloads = Self.protobufPayloads(from: data)
        guard !payloads.isEmpty else { throw GrokWebBillingError.emptyResponse }

        var scan = ProtobufScan()
        for payload in payloads {
            scan.read(Array(payload), path: [], frameStart: scan.fixed32Fields.count)
        }

        let parsedPercentField = scan.fixed32Fields
            .filter { field in
                field.path.last == 1 && field.value.isFinite && field.value >= 0 && field.value <= 100
            }
            .min { lhs, rhs in
                lhs.path.count == rhs.path.count ? lhs.order < rhs.order : lhs.path.count < rhs.path.count
            }
        let parsedPercent = parsedPercentField.map { Double($0.value) }

        let resetFields = scan.varintFields.compactMap { field -> (path: [UInt64], date: Date)? in
            let raw = field.value
            guard raw >= 1_700_000_000, raw <= 2_100_000_000 else { return nil }
            return (field.path, Date(timeIntervalSince1970: TimeInterval(raw)))
        }
        let futureResetFields = resetFields.filter { $0.date > now }
        let reset =
            futureResetFields
                .filter { $0.path == [1, 5, 1] }
                .map(\.date)
                .min()
                ?? futureResetFields
                .map(\.date)
                .min()

        let hasPeriodType = scan.varintFields.contains {
            $0.path == [1, 8, 1] && ($0.value == 1 || $0.value == 2)
        }
        let hasUsagePeriod = hasPeriodType || scan.varintFields.contains { $0.path.starts(with: [1, 6]) }
        let noUsageYet =
            parsedPercent == nil && scan.fixed32Fields.isEmpty && reset != nil && hasUsagePeriod
        let currentPeriodStart = resetFields.first { $0.path == [1, 8, 2, 1] }?.date
        let currentPeriodEnd = resetFields.first { $0.path == [1, 8, 3, 1] }?.date
        let hasActiveCurrentPeriod = hasPeriodType
            && currentPeriodStart.map { $0 <= now } == true && currentPeriodEnd.map { $0 > now } == true
        guard let percent = parsedPercent ?? (noUsageYet ? 0 : nil) else {
            throw GrokWebBillingError.parseFailed
        }
        let productUsage: [GrokProductUsage] = if payloads.count == 1, scan.isComplete,
                                                  let parsedPercent, parsedPercentField?.path == [1, 1]
        {
            GrokProductUsage.composing(
                Self.decodeProductUsage(payloads[0]), creditUsagePercent: parsedPercent)
        } else {
            []
        }
        return GrokWebBillingSnapshot(
            usedPercent: percent,
            resetsAt: reset,
            usedPercentIsWirePublished: parsedPercent != nil,
            usedPercentIsImplicitZero: noUsageYet && payloads.count == 1 && scan.isComplete && hasActiveCurrentPeriod,
            productUsage: productUsage)
    }

    static func protobufPayloads(from data: Data) -> [Data] {
        let frames = self.grpcWebDataFrames(from: data)
        return frames.isEmpty && self.looksLikeProtobufPayload(data) ? [data] : frames
    }

    static func looksLikeProtobufPayload(_ data: Data) -> Bool {
        guard let first = data.first else { return false }
        let fieldNumber = first >> 3
        let wireType = first & 0x07
        return fieldNumber > 0 && (wireType == 0 || wireType == 1 || wireType == 2 || wireType == 5)
    }

    /// gRPC-web frames in order; `isComplete` is false when trailing bytes do not form a whole frame.
    private static func grpcWebFrames(in data: Data) -> (frames: [(flags: UInt8, payload: Data)], isComplete: Bool) {
        let bytes = [UInt8](data)
        var frames: [(flags: UInt8, payload: Data)] = []
        var index = 0
        while index + 5 <= bytes.count {
            let length = bytes[(index + 1)..<(index + 5)].reduce(0) { $0 << 8 | Int($1) }
            let start = index + 5
            guard length <= bytes.count - start else { break }
            frames.append((bytes[index], Data(bytes[start..<(start + length)])))
            index = start + length
        }
        return (frames, index == bytes.count)
    }

    static func grpcWebDataFrames(from data: Data) -> [Data] {
        let (frames, isComplete) = self.grpcWebFrames(in: data)
        guard isComplete, frames.allSatisfy({ $0.flags == 0 || $0.flags == 0x80 }) else { return [] }
        return frames.filter { $0.flags == 0 }.map(\.payload)
    }

    static func validateGRPCWebTrailers(_ data: Data) throws {
        try self.validateGRPCStatusFields(self.grpcWebTrailerFields(from: data))
    }

    static func validateGRPCStatusFields(_ fields: [String: String]) throws {
        guard let rawStatus = fields["grpc-status"],
              let status = Int(rawStatus),
              status != 0
        else {
            return
        }
        throw GrokWebBillingError.rpcFailed(status, fields["grpc-message"] ?? "")
    }

    static func isTeamBillingUnavailable(status: Int, message: String) -> Bool {
        guard status == 9 else { return false }
        let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "no personal team" || normalized == "no personal team."
    }

    static func grpcHeaderFields(from headers: [AnyHashable: Any]) -> [String: String] {
        var fields: [String: String] = [:]
        for (key, value) in headers {
            let normalizedKey = String(describing: key)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard normalizedKey.hasPrefix("grpc-") else { continue }
            fields[normalizedKey] =
                String(describing: value)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .removingPercentEncoding ?? ""
        }
        return fields
    }

    static func grpcWebTrailerFields(from data: Data) -> [String: String] {
        var fields: [String: String] = [:]
        for frame in self.grpcWebFrames(in: data).frames where frame.flags & 0x80 != 0 {
            guard let text = String(data: frame.payload, encoding: .utf8) else { continue }
            for line in text.components(separatedBy: .newlines) {
                guard let separator = line.firstIndex(of: ":") else { continue }
                let key = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                fields[key] = line[line.index(after: separator)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .removingPercentEncoding ?? ""
            }
        }
        return fields
    }

    private struct ProtobufScan {
        struct Fixed32Field {
            var path: [UInt64]
            var value: Float
            var order: Int
        }

        struct VarintField {
            var path: [UInt64]
            var value: UInt64
        }

        var fixed32Fields: [Fixed32Field] = []
        var varintFields: [VarintField] = []
        var isComplete = true

        mutating func read(_ bytes: [UInt8], path: [UInt64], frameStart: Int) {
            var index = 0
            while index < bytes.count {
                guard let field = GrokProtobufField.read(bytes, index: &index) else {
                    self.isComplete = false
                    return
                }
                let fieldPath = path + [field.number]
                if let value = field.varint {
                    self.varintFields.append(VarintField(path: fieldPath, value: value))
                } else if let message = field.message, GrokWebBillingFetcher.isKnownBillingMessage(path: fieldPath) {
                    self.read(message, path: fieldPath, frameStart: frameStart)
                } else if let value = field.fixed32 {
                    let order = self.fixed32Fields.count - frameStart
                    self.fixed32Fields.append(Fixed32Field(path: fieldPath, value: value, order: order))
                }
            }
        }
    }

    private static func isKnownBillingMessage(path: [UInt64]) -> Bool {
        // The billing descriptor declares these messages; other length-delimited fields may be opaque bytes.
        switch path {
        case [1],
             [1, 2], [1, 3], [1, 4], [1, 5], [1, 6], [1, 7], [1, 8], [1, 12],
             [1, 6, 1], [1, 6, 2], [1, 6, 3], [1, 8, 2], [1, 8, 3],
             [1, 6, 3, 2], [1, 6, 3, 3]:
            true
        default:
            false
        }
    }

    private static func decodeProductUsage(_ payload: Data) -> [GrokProductUsage] {
        guard let root = GrokProtobufField.fields(in: Array(payload)) else { return [] }
        let configs = root.filter { $0.number == 1 }
        guard configs.count == 1, let message = configs[0].message,
              let config = GrokProtobufField.fields(in: message),
              config.filter({ $0.number == 1 }).count == 1 else { return [] }
        var products: [GrokProductUsage] = []
        var seenIDs: Set<UInt64> = []
        for field in config where field.number == 7 {
            guard let entry = field.message,
                  let (id, percent) = Self.decodeProductEntry(entry), seenIDs.insert(id).inserted else { return [] }
            // Only live-verified product IDs are named.
            let name: String? = switch id {
            case 2: "GrokBuild"
            case 4: "GrokChat"
            default: nil
            }
            if let name {
                products.append(GrokProductUsage(product: name, usedPercent: percent))
            } else if percent > 0 {
                return []
            }
        }
        return products
    }

    private static func decodeProductEntry(_ bytes: [UInt8]) -> (UInt64, Double)? {
        guard let fields = GrokProtobufField.fields(in: bytes) else { return nil }
        let ids = fields.filter { $0.number == 1 }
        let percentages = fields.filter { $0.number == 2 }
        guard ids.count == 1, let id = ids[0].varint, percentages.count <= 1,
              percentages.isEmpty || percentages[0].fixed32 != nil else { return nil }
        let percent = Double(percentages.first?.fixed32 ?? 0)
        guard percent.isFinite, percent >= 0 else { return nil }
        return (id, percent)
    }
}
