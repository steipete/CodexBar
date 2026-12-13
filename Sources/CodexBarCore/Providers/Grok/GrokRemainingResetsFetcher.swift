import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One unused SuperGrok usage-limit reset token from grok.com.
public struct GrokRemainingReset: Sendable, Equatable {
    public let tokenID: String
    public let grantedAt: Date?
    public let expiresAt: Date

    public init(tokenID: String, grantedAt: Date?, expiresAt: Date) {
        self.tokenID = tokenID
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
    }
}

/// Display-safe reset-credit inventory. Redemption token identifiers stay inside the
/// short-lived fetch cache and never enter a UsageSnapshot or its persisted JSON.
public struct GrokRateLimitResetCreditsSnapshot: Sendable, Equatable {
    static let detailLabel = "Limit Reset Credits"

    public let expirations: [Date]
    public let updatedAt: Date

    public init(expirations: [Date], updatedAt: Date) {
        self.expirations = expirations
            .filter { $0 > updatedAt }
            .sorted()
        self.updatedAt = updatedAt
    }

    public func availableExpirations(at date: Date) -> [Date] {
        self.expirations.filter { $0 > date }
    }
}

typealias GrokRemainingResetsLookup = @Sendable (
    _ credentials: GrokCredentials?,
    _ cookieHeader: String?,
    _ now: Date) -> GrokRemainingResetsLookupResult

struct GrokRemainingResetsLookupResult: Sendable {
    let tokens: [GrokRemainingReset]
    let snapshotTask: Task<GrokRateLimitResetCreditsSnapshot?, Never>?

    static let empty = GrokRemainingResetsLookupResult(tokens: [], snapshotTask: nil)
}

private final class GrokRemainingResetsCache: @unchecked Sendable {
    private struct Entry {
        let tokens: [GrokRemainingReset]
        let lastAttemptAt: Date
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<GrokRateLimitResetCreditsSnapshot?, Never>] = [:]

    func lookup(
        key: String,
        now: Date,
        refreshInterval: TimeInterval,
        startRefresh: @Sendable ([GrokRemainingReset]) -> Task<GrokRateLimitResetCreditsSnapshot?, Never>)
        -> GrokRemainingResetsLookupResult
    {
        self.lock.lock()
        defer { self.lock.unlock() }

        let entry = self.entries[key]
        let tokens = entry?.tokens ?? []
        if let task = self.inFlight[key] {
            return .init(tokens: tokens, snapshotTask: task)
        }
        if let entry, now.timeIntervalSince(entry.lastAttemptAt) < refreshInterval {
            return .init(tokens: tokens, snapshotTask: nil)
        }
        let task = startRefresh(tokens)
        self.inFlight[key] = task
        return .init(tokens: tokens, snapshotTask: task)
    }

    func finishRefresh(key: String, tokens: [GrokRemainingReset]?, attemptedAt: Date) {
        self.lock.lock()
        defer { self.lock.unlock() }

        let retained = self.entries[key]?.tokens ?? []
        self.entries[key] = Entry(tokens: tokens ?? retained, lastAttemptAt: attemptedAt)
        self.inFlight.removeValue(forKey: key)
    }

    func reset() {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.entries.removeAll()
        self.inFlight.removeAll()
    }
}

/// SuperGrok usage-limit reset coupons live on grok.com's consumer billing RPC, not on the
/// CLI-proxy credits payload. A successful weekly-usage refresh must not fail just because
/// this extra inventory call times out or returns an empty set.
enum GrokRemainingResetsFetcher {
    static let defaultEndpoint = URL(
        string: "https://grok.com/prod_mc_billing.ConsumerUiSvc/GetRemainingResets")!
    static let requestTimeoutSeconds: TimeInterval = 2
    static let joinGrace = Duration.seconds(2)
    static let cacheRefreshInterval: TimeInterval = 60
    private static let cache = GrokRemainingResetsCache()

    typealias Refresh = @Sendable (
        _ credentials: GrokCredentials?,
        _ cookieHeader: String?,
        _ now: Date) async -> [GrokRemainingReset]?

    static func cachedLookupAndRefresh(
        credentials: GrokCredentials?,
        cookieHeader: String?,
        now: Date = .init(),
        refresh: @escaping Refresh = {
            await Self.fetchResult(credentials: $0, cookieHeader: $1, now: $2)
        }) -> GrokRemainingResetsLookupResult
    {
        guard let key = cacheKey(credentials: credentials, cookieHeader: cookieHeader) else {
            return .empty
        }
        return Self.cache.lookup(
            key: key,
            now: now,
            refreshInterval: Self.cacheRefreshInterval,
            startRefresh: { retainedTokens in
                Task {
                    let tokens = await refresh(credentials, cookieHeader, now)
                    Self.cache.finishRefresh(key: key, tokens: tokens, attemptedAt: now)
                    return Self.snapshot(tokens: tokens ?? retainedTokens, now: now)
                }
            })
    }

    static func resetCacheForTesting() {
        self.cache.reset()
    }

    static func fetch(
        credentials: GrokCredentials?,
        cookieHeader: String?,
        now: Date = .init(),
        session transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        endpoint: URL = Self.defaultEndpoint) async -> [GrokRemainingReset]
    {
        await self.fetchResult(
            credentials: credentials,
            cookieHeader: cookieHeader,
            now: now,
            session: transport,
            endpoint: endpoint) ?? []
    }

    static func fetchResult(
        credentials: GrokCredentials?,
        cookieHeader: String?,
        now: Date = .init(),
        session transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        endpoint: URL = Self.defaultEndpoint) async -> [GrokRemainingReset]?
    {
        let authorizationHeader = credentials.map { "Bearer \($0.accessToken)" }
        guard authorizationHeader != nil || !(cookieHeader?.isEmpty ?? true) else {
            return []
        }

        let sourceTask = Task<[GrokRemainingReset], Error> {
            try await Self.fetchOnce(
                authorizationHeader: authorizationHeader,
                cookieHeader: cookieHeader,
                now: now,
                transport: transport,
                endpoint: endpoint)
        }
        let outcome = await BoundedTaskJoin(sourceTask: sourceTask).value(joinGrace: Self.joinGrace)
        if Task.isCancelled {
            return []
        }
        switch outcome {
        case let .value(tokens):
            return tokens
        case .timedOut, .failure:
            return nil
        }
    }

    private static func cacheKey(credentials: GrokCredentials?, cookieHeader: String?) -> String? {
        var components: [String] = []
        if let credentials {
            components.append("bearer:\(CookieHeaderCache.credentialFingerprint(credentials.accessToken))")
        }
        if let cookieHeader = GrokCredentialRouting.normalizedWebCookie(cookieHeader) {
            components.append("cookie:\(CookieHeaderCache.credentialFingerprint(cookieHeader))")
        }
        return components.isEmpty ? nil : components.joined(separator: "|")
    }

    static func detailSections(tokens: [GrokRemainingReset], now: Date) -> [ProviderDetailSection] {
        self.detailSections(snapshot: self.snapshot(tokens: tokens, now: now), now: now)
    }

    static func detailSections(
        snapshot: GrokRateLimitResetCreditsSnapshot?,
        now: Date) -> [ProviderDetailSection]
    {
        guard let expirations = snapshot?.availableExpirations(at: now), let next = expirations.first else { return [] }
        return [
            .makeSection(
                rows: [
                    .makeRow(
                        label: GrokRateLimitResetCreditsSnapshot.detailLabel,
                        value: "\(expirations.count) available",
                        secondaryValue: "Expires \(UsageFormatter.resetDescription(from: next, now: now))"),
                ]),
        ]
    }

    static func snapshot(
        tokens: [GrokRemainingReset],
        now: Date) -> GrokRateLimitResetCreditsSnapshot?
    {
        let snapshot = GrokRateLimitResetCreditsSnapshot(
            expirations: tokens.compactMap { $0.tokenID.isEmpty ? nil : $0.expiresAt },
            updatedAt: now)
        return snapshot.expirations.isEmpty ? nil : snapshot
    }

    static func parseTokens(_ data: Data, now: Date = .init()) throws -> [GrokRemainingReset] {
        let payloads = GrokWebBillingFetcher.protobufPayloads(from: data)
        guard !payloads.isEmpty else { throw GrokWebBillingError.parseFailed }
        try GrokWebBillingFetcher.validateGRPCWebTrailers(data)

        var tokens: [GrokRemainingReset] = []
        for payload in payloads where !payload.isEmpty {
            guard let fields = GrokProtobufField.fields(in: Array(payload))
            else { throw GrokWebBillingError.parseFailed }
            let records = fields.compactMap { $0.number == 10 ? $0.message : nil }
            guard !records.isEmpty else { throw GrokWebBillingError.parseFailed }
            for record in records {
                guard let token = Self.parseToken(record) else { throw GrokWebBillingError.parseFailed }
                if token.expiresAt > now { tokens.append(token) }
            }
        }
        return tokens.sorted { $0.expiresAt < $1.expiresAt }
    }

    private static func fetchOnce(
        authorizationHeader: String?,
        cookieHeader: String?,
        now: Date,
        transport: any ProviderHTTPTransport,
        endpoint: URL) async throws -> [GrokRemainingReset]
    {
        var request = GrokWebBillingFetcher.grpcRequest(endpoint: endpoint, timeout: Self.requestTimeoutSeconds)
        request.httpShouldHandleCookies = false
        request.httpBody = Data([0x00, 0x00, 0x00, 0x00, 0x00])
        if let authorizationHeader {
            request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        }
        if let cookieHeader, !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        let data = try await GrokWebBillingFetcher.grpcResponse(for: request, transport: transport)
        return try Self.parseTokens(data, now: now)
    }

    private static func parseToken(_ bytes: [UInt8]) -> GrokRemainingReset? {
        guard let fields = GrokProtobufField.fields(in: bytes) else { return nil }
        var tokenID = ""
        var grantedAt: Date?
        var expiresAt: Date?
        for field in fields {
            guard let message = field.message else { continue }
            switch field.number {
            case 10: tokenID = String(bytes: message, encoding: .utf8) ?? ""
            case 20: grantedAt = Self.timestamp(from: message)
            case 30: expiresAt = Self.timestamp(from: message)
            default: break
            }
        }
        guard !tokenID.isEmpty, let expiresAt else { return nil }
        return GrokRemainingReset(tokenID: tokenID, grantedAt: grantedAt, expiresAt: expiresAt)
    }

    private static func timestamp(from bytes: [UInt8]) -> Date? {
        guard let fields = GrokProtobufField.fields(in: bytes),
              let seconds = fields.first(where: {
                  $0.number == 1 && $0.varint.map { (1_700_000_000...2_100_000_000).contains($0) } == true
              })?.varint else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}
