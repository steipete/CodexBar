import CodexBarCore
import Commander
import Foundation

struct ServeOptions: CommanderParsable {
    @Flag(name: .long("all-accounts"), help: "Include all local accounts in dashboard snapshots")
    var allAccounts: Bool = false

    @Flag(names: [.short("v"), .long("verbose")], help: "Enable verbose logging")
    var verbose: Bool = false

    @Flag(name: .long("json-output"), help: "Emit machine-readable logs")
    var jsonOutput: Bool = false

    @Option(name: .long("log-level"), help: "Set log level (trace|verbose|debug|info|warning|error|critical)")
    var logLevel: String?

    @Option(name: .long("port"), help: "Local HTTP port (default: 8080)")
    var port: Int?

    @Option(name: .long("host"), help: "IPv4 bind address or localhost (default: 127.0.0.1)")
    var host: String?

    @Option(name: .long("refresh-interval"), help: "Response cache TTL in seconds (default: 60)")
    var refreshInterval: Double?

    @Option(
        name: .long("request-timeout"),
        help: "Total per-request deadline in seconds; 0 disables (default: 30)")
    var requestTimeout: Double?

    @Option(
        name: .long("dashboard-token"),
        help: "Bearer token for /dashboard/v1/snapshot (prefer CODEXBAR_DASHBOARD_TOKEN)")
    var dashboardBearer: String?

    @Flag(
        name: .long("allow-plain-http"),
        help: "Accept sending the dashboard token over cleartext HTTP on a non-loopback host")
    var allowPlainHTTP: Bool = false

    @Option(
        name: .long("identity"),
        help: "Account identity detail: full or redacted. Expanded snapshots are private by default; " +
            "ordinary snapshots and account discovery follow the app privacy setting.")
    var identity: String?

    @Option(
        name: .long("user-plugins"),
        help: "Include approved local plugins in the web dashboard with redacted or full labels (default: off)")
    var userPluginIdentity: String?
}

enum CLIServeRoute: Equatable {
    case webUI
    case providerIcon(name: String)
    case health
    case accounts(id: String?)
    case usage(provider: String?, allAccounts: Bool = false)
    case cost(provider: String?)
    case dashboardSnapshot(provider: String?, detail: String?)
}

enum CLIServeRouteError: Error, Equatable {
    case methodNotAllowed
    case notFound
}

enum CLIServeRouter {
    static func route(method: String, path: String, queryItems: [String: String]) throws -> CLIServeRoute {
        guard method.uppercased() == "GET" else {
            throw CLIServeRouteError.methodNotAllowed
        }

        let provider = queryItems["provider"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedProvider = provider?.isEmpty == false ? provider : nil

        switch path {
        case "/":
            return .webUI
        case let path where path.hasPrefix("/icons/") && path.hasSuffix(".svg"):
            // Static brand art; the name is validated against the embedded set
            // in the handler, so traversal or unknown names 404 there.
            return .providerIcon(name: String(path.dropFirst("/icons/".count).dropLast(".svg".count)))
        case "/health":
            return .health
        case "/accounts":
            return .accounts(id: nil)
        case let path where path.hasPrefix("/accounts/"):
            let id = String(path.dropFirst("/accounts/".count))
            guard !id.isEmpty, !id.contains("/") else { throw CLIServeRouteError.notFound }
            return .accounts(id: id)
        case "/usage":
            return .usage(
                provider: normalizedProvider,
                allAccounts: ["true", "1", "yes"].contains(
                    queryItems["allAccounts"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""))
        case "/cost":
            return .cost(provider: normalizedProvider)
        case "/dashboard/v1/snapshot":
            let detail = queryItems["detail"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .dashboardSnapshot(
                provider: normalizedProvider,
                detail: detail)
        default:
            throw CLIServeRouteError.notFound
        }
    }
}

private struct ServeErrorPayload: Encodable {
    let error: String
}

private struct ServeHealthPayload: Encodable {
    let status: String
    let version: String?
}

struct CLIServeConfigSnapshot {
    let config: CodexBarConfig
    let cacheToken: String
    fileprivate let source: Data?

    var defaultSelection: ProviderSelection {
        CodexBarCLI
            .defaultProviderSelection(enabled: self.config.enabledProviders().compactMap(\.activeFirstPartyProvider))
    }
}

struct ServeRuntime {
    let configStore: CodexBarConfigStore
    let cache: CLIServeResponseCache
    let providerOperations: CLIServeOperationCoordinator<UsageCommandOutput>
    let costOperations: CLIServeOperationCoordinator<CostPayload>
    let refreshInterval: TimeInterval
    let requestTimeout: TimeInterval
    let healthVersion: String?
    let dashboardAuth: CLIServeDashboardAuth
    /// Identity detail for dashboard snapshots. `nil` means no `--identity` startup
    /// option was given: expanded snapshots are private, while ordinary snapshots
    /// follow the app's "Hide personal information" setting. An explicit `--identity redacted` hides email local
    /// parts from authorized dashboard clients and ignores the app setting.
    let dashboardIdentityMode: DashboardIdentityMode?
    let dashboardAllAccounts: Bool
    let dashboardPluginIdentity: DashboardIdentityMode?
    let dashboardPluginOperations = CLIServeOperationCoordinator<DashboardProviderPayload>()
    /// True for non-loopback binds: every data route (`/accounts`, `/usage`, `/cost`,
    /// `/dashboard/v1/snapshot`) then requires the bearer token, so account data
    /// is never exposed to the network unauthenticated. `/` and `/health` stay open.
    /// Resolved once at startup from the bind host.
    let dataRoutesRequireAuth: Bool

    init(
        configStore: CodexBarConfigStore,
        cache: CLIServeResponseCache,
        providerOperations: CLIServeOperationCoordinator<UsageCommandOutput>,
        costOperations: CLIServeOperationCoordinator<CostPayload>,
        refreshInterval: TimeInterval,
        requestTimeout: TimeInterval,
        healthVersion: String?,
        dashboardAuth: CLIServeDashboardAuth,
        dashboardIdentityMode: DashboardIdentityMode? = nil,
        dashboardAllAccounts: Bool = false,
        dashboardPluginIdentity: DashboardIdentityMode? = nil,
        bindHost: String)
    {
        self.configStore = configStore
        self.cache = cache
        self.providerOperations = providerOperations
        self.costOperations = costOperations
        self.refreshInterval = refreshInterval
        self.requestTimeout = requestTimeout
        self.healthVersion = healthVersion
        self.dashboardAuth = dashboardAuth
        self.dashboardIdentityMode = dashboardIdentityMode
        self.dashboardAllAccounts = dashboardAllAccounts
        self.dashboardPluginIdentity = dashboardPluginIdentity
        self.dataRoutesRequireAuth = !CLIServeSecurity.isLoopbackHost(bindHost)
    }

    fileprivate func usageContext(
        _ snapshot: CLIServeConfigSnapshot,
        startedAt: ContinuousClock.Instant,
        forceRefresh: Bool,
        allAccounts: Bool,
        includeCodex: Bool) -> ServeUsageContext
    {
        ServeUsageContext(
            config: snapshot.config,
            configFingerprint: snapshot.cacheToken,
            refreshInterval: self.refreshInterval,
            providerTimeout: CodexBarCLI.serveProviderTimeout(requestTimeout: self.requestTimeout),
            providerDeadline: CodexBarCLI.serveProviderDeadline(
                startedAt: startedAt, requestTimeout: self.requestTimeout),
            providerOperations: self.providerOperations,
            includeAllCodexAccounts: includeCodex,
            includeAllAccounts: allAccounts,
            forceRefresh: forceRefresh)
    }

    fileprivate func costContext(
        _ snapshot: CLIServeConfigSnapshot,
        startedAt: ContinuousClock.Instant) -> ServeCostCollectionContext
    {
        ServeCostCollectionContext(
            configFingerprint: snapshot.cacheToken,
            providerTimeout: CodexBarCLI.serveProviderTimeout(requestTimeout: self.requestTimeout),
            requestDeadline: CodexBarCLI.serveRequestDeadline(
                startedAt: startedAt, requestTimeout: self.requestTimeout),
            now: { ContinuousClock().now },
            providerOperations: self.costOperations)
    }
}

struct CLIServeCoordinatedResponse: Sendable {
    let response: CLILocalHTTPResponse
    let isCommitted: Bool
}

struct ServeUsageContext: Sendable {
    let config: CodexBarConfig
    let configFingerprint: String
    let refreshInterval: TimeInterval
    let providerTimeout: TimeInterval?
    let providerDeadline: ContinuousClock.Instant?
    let providerOperations: CLIServeOperationCoordinator<UsageCommandOutput>
    var includeAllCodexAccounts = true
    var includeAllAccounts = false
    var forceRefresh = false
}

struct DashboardSnapshotContext: Sendable {
    let config: CodexBarConfig
    let usage: ServeUsageContext
    let costCollection: ServeCostCollectionContext
    let costRefreshesPricingInBackground: Bool
    let codexBarVersion: String?
}

struct ServeCostCollectionContext: Sendable {
    let configFingerprint: String
    let providerTimeout: TimeInterval?
    let requestDeadline: ContinuousClock.Instant?
    let now: @Sendable () -> ContinuousClock.Instant
    let providerOperations: CLIServeOperationCoordinator<CostPayload>
    var period: CostReportingPeriod = .rolling(days: 30)
    var snapshotDate = Date()
    var calendar = Calendar.current
}

actor CLIServeResponseCache {
    static let maximumStaleTTL: TimeInterval = 3600
    nonisolated let operations: CLIServeOperationCoordinator<CLIServeCoordinatedResponse>
    nonisolated let wallClock: @Sendable () -> Date

    init(
        operations: CLIServeOperationCoordinator<CLIServeCoordinatedResponse> = CLIServeOperationCoordinator(),
        wallClock: @escaping @Sendable () -> Date = { Date() })
    {
        self.operations = operations
        self.wallClock = wallClock
    }

    private struct Entry {
        let expiresAt: Date
        let response: CLILocalHTTPResponse
    }

    struct CachePolicy {
        /// How long a successful response stays fresh.
        let ttl: TimeInterval
        /// How long a last-good response may stand in for a failed refresh.
        let staleTTL: TimeInterval
    }

    private struct LastGoodEntry {
        let recordedAt: Date
        let response: CLILocalHTTPResponse
    }

    private enum ItemKey: Hashable {
        case usage(provider: String, accountID: String)
        case cost(provider: String)
    }

    private struct LastGoodItem {
        let recordedAt: Date
        let data: Data

        var item: [String: Any]? {
            try? JSONSerialization.jsonObject(with: self.data) as? [String: Any]
        }
    }

    private var entries: [String: Entry] = [:]
    private var lastGood: [String: LastGoodEntry] = [:]
    private var lastGoodItems: [String: [ItemKey: LastGoodItem]] = [:]
    private var lastGoodCostOrder: [String: [ItemKey]] = [:]

    private var lastConfig: CLIServeConfigSnapshot?

    func configSnapshot(from store: CodexBarConfigStore) throws -> CLIServeConfigSnapshot {
        // Check the bytes even on fresh hits. A same-size edit can preserve the modification date.
        if let lastConfig, let source = lastConfig.source, (try? Data(contentsOf: store.fileURL)) == source {
            return lastConfig
        }
        self.lastConfig = nil
        let snapshot = try CodexBarCLI.loadServeConfigSnapshot(configStore: store)
        self.lastConfig = snapshot
        return snapshot
    }

    private func pruneExpiredEntries(now: Date) {
        self.entries = self.entries.filter { $0.value.expiresAt > now }
        self.lastGood = self.lastGood.filter {
            now.timeIntervalSince($0.value.recordedAt) <= Self.maximumStaleTTL
        }
        self.lastGoodItems = self.lastGoodItems.compactMapValues { items in
            let retained = items.filter {
                now.timeIntervalSince($0.value.recordedAt) <= Self.maximumStaleTTL
            }
            return retained.isEmpty ? nil : retained
        }
        self.lastGoodCostOrder = self.lastGoodCostOrder.filter { self.lastGoodItems[$0.key] != nil }
    }

    func cachedResponse(for key: String, now: Date) -> CLILocalHTTPResponse? {
        self.pruneExpiredEntries(now: now)
        return self.entries[key]?.response
    }

    /// Returns a recently expired whole response for stale-while-revalidate.
    /// Failure fallback keeps its provider-specific merge rules in
    /// `completeFetch`; this path is only used before a refresh starts.
    func staleResponseForRevalidation(
        for key: String,
        staleTTL: TimeInterval,
        now: Date) -> CLILocalHTTPResponse?
    {
        guard staleTTL > 0,
              let entry = self.lastGood[key],
              now.timeIntervalSince(entry.recordedAt) <= staleTTL
        else {
            return nil
        }
        return entry.response
    }

    /// Transforms a fetched response through the cache's stale policy. Successful
    /// responses are cached normally. Failed non-usage
    /// fetches may use a whole-response fallback within `staleTTL`; usage
    /// responses only replace keyed error rows from the same identified account.
    func completeFetch(
        _ response: CLILocalHTTPResponse,
        for key: String,
        policy: CachePolicy,
        now: Date,
        shouldCache: Bool) -> CLILocalHTTPResponse
    {
        self.pruneExpiredEntries(now: now)
        let merged = self.mergeLastGoodItems(
            into: response, for: key, staleTTL: policy.staleTTL, now: now, replaceCachedItems: shouldCache)
        if shouldCache {
            if policy.ttl > 0, response.status == .ok {
                self.entries[key] = Entry(expiresAt: now.addingTimeInterval(policy.ttl), response: response)
            }
            self.lastGood[key] = LastGoodEntry(recordedAt: now, response: response)
            return response
        }
        return merged ?? self.staleResponse(for: key, staleTTL: policy.staleTTL, now: now) ?? response
    }

    private func staleResponse(
        for key: String,
        staleTTL: TimeInterval,
        now: Date) -> CLILocalHTTPResponse?
    {
        guard staleTTL > 0 else { return nil }
        // A timeout cannot prove which usage account is currently active.
        if key.hasPrefix("usage:") {
            return nil
        }
        if key.hasPrefix("cost:") {
            return self.staleCostResponse(for: key, staleTTL: staleTTL, now: now)
        }
        let stale = self.staleResponseForRevalidation(for: key, staleTTL: staleTTL, now: now)
        if stale == nil { self.lastGood[key] = nil }
        return stale
    }

    private func mergeLastGoodItems(
        into response: CLILocalHTTPResponse,
        for key: String,
        staleTTL: TimeInterval,
        now: Date,
        replaceCachedItems: Bool) -> CLILocalHTTPResponse?
    {
        let isCost = key.hasPrefix("cost:")
        guard isCost || key.hasPrefix("usage:"),
              response.status == .ok,
              staleTTL > 0,
              var items = try? JSONSerialization.jsonObject(with: response.body) as? [[String: Any]]
        else {
            return nil
        }

        // Cost rows must identify a unique provider. Usage rows additionally need an
        // unambiguous account key; a missing key never authorizes stale substitution.
        var seen = Set<ItemKey>()
        var duplicateKeys = Set<ItemKey>()
        let itemKeys = items.indices.map { index -> ItemKey? in
            guard let provider = items[index]["provider"] as? String, !provider.isEmpty else { return nil }
            let itemKey: ItemKey
            if isCost {
                itemKey = .cost(provider: provider)
            } else {
                guard let keys = response.usageCacheKeys, keys.indices.contains(index),
                      let accountID = keys[index], !accountID.isEmpty else { return nil }
                itemKey = .usage(provider: provider, accountID: accountID)
            }
            if !seen.insert(itemKey).inserted { duplicateKeys.insert(itemKey) }
            return itemKey
        }
        if isCost {
            guard seen.count == items.count else { return response }
            self.lastGoodCostOrder[key] = itemKeys.compactMap(\.self)
        }

        var cachedItems = replaceCachedItems ? [:] : self.lastGoodItems[key] ?? [:]
        if !replaceCachedItems {
            cachedItems = cachedItems.filter {
                !duplicateKeys.contains($0.key) && now.timeIntervalSince($0.value.recordedAt) <= staleTTL
            }
        }
        var replacedError = false

        for index in items.indices {
            let item = items[index]
            guard let itemKey = itemKeys[index], !duplicateKeys.contains(itemKey) else { continue }

            if Self.hasError(item) {
                if let cachedItem = cachedItems[itemKey]?.item {
                    items[index] = cachedItem
                    replacedError = true
                }
            } else if let data = try? JSONSerialization.data(withJSONObject: item, options: [.sortedKeys]) {
                cachedItems[itemKey] = LastGoodItem(recordedAt: now, data: data)
            }
        }
        self.lastGoodItems[key] = cachedItems

        guard replacedError || (isCost && !replaceCachedItems),
              let body = try? JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])
        else {
            return response
        }
        return CLILocalHTTPResponse(
            status: response.status,
            body: body,
            contentType: response.contentType,
            usageCacheKeys: response.usageCacheKeys)
    }

    fileprivate static func hasError(_ item: [String: Any]) -> Bool {
        guard let error = item["error"] else { return false }
        return !(error is NSNull)
    }

    private func staleCostResponse(
        for key: String,
        staleTTL: TimeInterval,
        now: Date) -> CLILocalHTTPResponse?
    {
        guard let order = self.lastGoodCostOrder[key], !order.isEmpty,
              let cachedItems = self.lastGoodItems[key]
        else {
            return nil
        }
        let rows = order.compactMap { provider -> Any? in
            guard let cached = cachedItems[provider],
                  now.timeIntervalSince(cached.recordedAt) <= staleTTL
            else {
                return nil
            }
            return cached.item
        }
        guard rows.count == order.count,
              let body = try? JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
        else {
            return nil
        }
        return CLILocalHTTPResponse(status: .ok, body: body)
    }

    func cachedEntryCount() -> Int {
        self.entries.count
    }

    func cachedStaleVariantCount() -> Int {
        Set(self.lastGood.keys).union(self.lastGoodItems.keys).count
    }
}

private struct CLIServeTimeoutError: LocalizedError {
    let errorDescription: String?
}

extension CodexBarCLI {
    static let defaultServeRequestTimeout: TimeInterval = 30
    static let serveCostRefreshesPricingInBackground = true
    private static let maximumServeRequestTimeout: TimeInterval = 86400

    static func clampedServeRequestTimeout(_ requestTimeout: TimeInterval) -> TimeInterval {
        min(max(requestTimeout, 0), self.maximumServeRequestTimeout)
    }

    static func serveTimeoutResponse() -> CLILocalHTTPResponse {
        self.serveError(status: .gatewayTimeout, message: "request timed out")
    }

    static func runServe(_ values: ParsedValues) async {
        let output = CLIOutputPreferences(format: .json, jsonOnly: true, pretty: false)
        func fail(_ message: String) -> Never {
            Self.exit(code: .failure, message: message, output: output, kind: .args)
        }

        guard let port = Self.decodeServePort(from: values) else {
            fail("--port must be between 1 and 65535.")
        }
        guard let host = Self.decodeServeHost(from: values) else {
            fail("--host must be 'localhost' or an IPv4 address.")
        }
        guard let refreshInterval = Self.decodeServeRefreshInterval(from: values) else {
            fail("--refresh-interval must be zero or greater.")
        }
        guard let requestTimeout = Self.decodeServeRequestTimeout(from: values) else {
            fail("--request-timeout must be zero or greater.")
        }

        let dashboardBearer: String?
        switch Self.resolveDashboardToken(from: values, environment: ProcessInfo.processInfo.environment) {
        case .absent:
            dashboardBearer = nil
        case let .token(bearer):
            dashboardBearer = bearer
        case let .empty(source):
            fail("\(source) must not be empty or whitespace.")
        }

        let bindHost = CLIServeSecurity.bindHost(host)
        let allowPlainHTTP = Self.decodeServeAllowPlainHTTP(from: values)
        guard let decodedIdentityMode = Self.decodeDashboardIdentityMode(from: values) else {
            fail("--identity must be redacted or full.")
        }
        // An absent flag stays unresolved so each request can read the app's privacy
        // setting; an explicit flag is captured once and never second-guessed.
        let dashboardIdentityMode = Self.dashboardIdentityFlagPresent(in: values)
            ? decodedIdentityMode
            : nil
        let pluginIdentity = values.options["userPluginIdentity"]?.last.flatMap(DashboardIdentityMode.init(rawValue:))
        if values.options["userPluginIdentity"] != nil, pluginIdentity != .redacted, pluginIdentity != .full {
            fail("--user-plugins must be redacted or full.")
        }
        if let startupError = Self.validateServeStartup(
            host: bindHost,
            hasConfiguredBearer: dashboardBearer != nil,
            allowPlainHTTP: allowPlainHTTP)
        {
            fail(startupError.localizedDescription)
        }

        #if canImport(Darwin)
        CLIServeMemoryRelief.restartWithAppAllocatorPolicy()
        #endif
        let memoryRelief = CLIServeMemoryRelief(
            quietDelay: CLIServeMemoryRelief.quietDelay(refreshInterval: refreshInterval))

        // Resolve the running build version once, at startup, before an in-place
        // app/tarball update can replace the on-disk binary. Resolving it lazily
        // per request would let a stale serve report the newly installed version
        // and defeat the client stale-process detection this field exists for.
        let runtime = ServeRuntime(
            configStore: CodexBarConfigStore(),
            cache: CLIServeResponseCache(
                operations: CLIServeOperationCoordinator(sourceFinished: memoryRelief.workFinished)),
            providerOperations: CLIServeOperationCoordinator(),
            // A scan can outlive the request that timed out waiting for it.
            costOperations: CLIServeOperationCoordinator(sourceFinished: memoryRelief.workFinished),
            refreshInterval: refreshInterval,
            requestTimeout: requestTimeout,
            healthVersion: Self.currentVersion(),
            dashboardAuth: CLIServeDashboardAuth(bearer: dashboardBearer),
            dashboardIdentityMode: dashboardIdentityMode,
            dashboardAllAccounts: values.flags.contains("allAccounts"),
            dashboardPluginIdentity: pluginIdentity,
            bindHost: bindHost)
        let server = CLILocalHTTPServer(
            host: bindHost,
            port: port,
            allowedHosts: CLIServeSecurity.allowedHosts(forBindHost: bindHost))
        { request in
            await Self.handleServeRequest(request, runtime: runtime)
        }
        let signalMonitor = CLITerminationSignalMonitor { _ in
            TTYCommandRunner.terminateActiveProcessesForAppShutdown()
            server.stop()
        }
        defer { signalMonitor.cancel() }

        do {
            try await server.run {
                Self.writeStderr("CodexBar server listening on http://\(bindHost):\(port)\n")
                if !CLIServeSecurity.isLoopbackHost(bindHost) {
                    Self.writeStderr(
                        "Warning: plain HTTP on a non-loopback host; the bearer token gating "
                            + "/usage, /cost, and /dashboard/v1/snapshot crosses the network "
                            + "in cleartext on every request.\n")
                }
            }
        } catch {
            await Self.shutdownServeRuntime(runtime)
            Self.exit(code: .failure, message: error.localizedDescription, output: output, kind: .runtime)
        }
        await Self.shutdownServeRuntime(runtime)
    }

    private static func shutdownServeRuntime(_ runtime: ServeRuntime) async {
        await runtime.cache.operations.shutdown()
        await runtime.providerOperations.shutdown()
        await runtime.costOperations.shutdown()
        await runtime.dashboardPluginOperations.shutdown()
        TTYCommandRunner.terminateActiveProcessesForAppShutdown()
    }

    static let dashboardTokenEnvironmentVariable = "CODEXBAR_DASHBOARD_TOKEN"

    enum CLIServeDashboardTokenResolution: Equatable {
        case absent
        case token(String)
        /// The named source supplied an empty or whitespace-only token.
        case empty(source: String)
    }

    /// Resolves the dashboard token, preferring the environment variable over
    /// `--dashboard-token` (a token in argv leaks through `ps`). Empty or
    /// whitespace-only values are startup errors rather than silent no-token modes.
    static func resolveDashboardToken(
        from values: ParsedValues,
        environment: [String: String]) -> CLIServeDashboardTokenResolution
    {
        let fromEnvironment = environment[dashboardTokenEnvironmentVariable]
        guard let raw = fromEnvironment ?? values.options["dashboardBearer"]?.last else { return .absent }
        let bearer = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bearer.isEmpty else { return .token(bearer) }
        return .empty(source: fromEnvironment == nil ? "--dashboard-token" : self.dashboardTokenEnvironmentVariable)
    }

    static func decodeServeHost(from values: ParsedValues) -> String? {
        let raw = values.options["host"]?.last ?? "127.0.0.1"
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        let bindHost = CLIServeSecurity.bindHost(host)
        return CLIServeSecurity.isSupportedIPv4BindHost(bindHost) ? host : nil
    }

    static func decodeServeAllowPlainHTTP(from values: ParsedValues) -> Bool {
        // Parsed keys are the ServeOptions property names, not the kebab-case
        // option names: `allowPlainHTTP` for --allow-plain-http.
        values.flags.contains("allowPlainHTTP")
    }

    static func decodeServePort(from values: ParsedValues) -> UInt16? {
        guard let raw = values.options["port"]?.last else { return 8080 }
        guard let port = Int(raw), port > 0 else { return nil }
        return UInt16(exactly: port)
    }

    static func decodeServeRefreshInterval(from values: ParsedValues) -> TimeInterval? {
        self.serveInterval(values.options["refreshInterval"]?.last, default: 60)
    }

    static func decodeServeRequestTimeout(from values: ParsedValues) -> TimeInterval? {
        self.serveInterval(values.options["requestTimeout"]?.last, default: self.defaultServeRequestTimeout)
    }

    private static func serveInterval(_ raw: String?, default fallback: TimeInterval) -> TimeInterval? {
        guard let raw else { return fallback }
        guard let interval = Double(raw), interval.isFinite, interval >= 0 else { return nil }
        return interval
    }

    static func handleServeRequest(
        _ request: CLILocalHTTPRequest,
        runtime: ServeRuntime) async -> CLILocalHTTPResponse
    {
        let startedAt = ContinuousClock().now
        let route: CLIServeRoute
        let noStore = request.path == "/accounts" || request.path.hasPrefix("/accounts/") ||
            request.path.hasPrefix("/dashboard/v1/")
        do {
            route = try CLIServeRouter.route(
                method: request.method,
                path: request.path,
                queryItems: request.queryItems)
        } catch CLIServeRouteError.methodNotAllowed {
            let response = Self.serveError(status: .methodNotAllowed, message: "method not allowed")
            return noStore ? Self.addingNoStore(response) : response
        } catch {
            let response = Self.serveError(status: .notFound, message: "not found")
            return noStore ? Self.addingNoStore(response) : response
        }

        do {
            let forceRefresh = request.queryItems["refresh"] == "1"

            func cached(
                _ key: String,
                fingerprint: String,
                staleWhileRevalidate: Bool = true,
                refresh: Bool,
                build: @escaping @Sendable () async -> CLILocalHTTPResponse) async -> CLILocalHTTPResponse
            {
                await Self.addingNoStore(Self.cachedServeResponse(
                    key: key,
                    cache: runtime.cache,
                    refreshInterval: runtime.refreshInterval,
                    requestTimeout: runtime.requestTimeout,
                    startedAt: startedAt,
                    configFingerprint: fingerprint,
                    staleWhileRevalidate: staleWhileRevalidate,
                    forceRefresh: refresh,
                    makeResponse: build))
            }

            switch route {
            case .webUI:
                return CLIServeWebUI.response()
            case let .providerIcon(name):
                return CLIServeWebUI.iconResponse(name: name) ?? Self.serveError(
                    status: .notFound,
                    message: "not found")
            case .health:
                return Self.serveHealthResponse(version: runtime.healthVersion)
            case let .accounts(id):
                return Self.serveAccountsRoute(request, id: id, runtime: runtime)
            case let .usage(provider, allAccounts):
                // Check auth before any cache access: an unauthenticated request must not warm, read or join it.
                guard !runtime.dataRoutesRequireAuth || runtime.dashboardAuth.authorize(request) else {
                    return Self.serveUnauthorizedResponse()
                }
                let snapshot = try await runtime.cache.configSnapshot(from: runtime.configStore)
                let selection = try provider.map(Self.parseServeProvider)
                let key = Self.serveOperationKey(kind: "usage", provider: selection)
                    + (allAccounts ? ":all-accounts" : "")
                return await cached(key, fingerprint: snapshot.cacheToken, refresh: forceRefresh) {
                    await Self.serveUsage(
                        selection: selection ?? snapshot.defaultSelection,
                        context: runtime.usageContext(
                            snapshot,
                            startedAt: startedAt,
                            forceRefresh: forceRefresh,
                            allAccounts: allAccounts,
                            includeCodex: true))
                }
            case let .cost(provider):
                guard !runtime.dataRoutesRequireAuth || runtime.dashboardAuth.authorize(request) else {
                    return Self.serveUnauthorizedResponse()
                }
                let now = Date()
                let period = Self.costReportingPeriodFromDefaults()
                let calendar = CostUsageBucketTimeZone.calendar(
                    identifier: Self.stringFromAppDefaults("tokenCostUsageBucketTimeZone"))
                let periodID = period.identity(now: now, calendar: calendar)
                let snapshot = try await runtime.cache.configSnapshot(from: runtime.configStore)
                let selection = try provider.map(Self.parseServeProvider)
                let key = Self.serveOperationKey(kind: "cost", provider: selection)
                return await cached(key, fingerprint: snapshot.cacheToken + periodID, refresh: false) {
                    var context = runtime.costContext(snapshot, startedAt: startedAt)
                    context.period = period
                    context.snapshotDate = now
                    context.calendar = calendar
                    return await Self.serveCost(
                        selection: selection ?? snapshot.defaultSelection,
                        config: snapshot.config,
                        context: context)
                }
            case let .dashboardSnapshot(provider, rawDetail):
                guard runtime.dashboardAuth.authorize(request) else { return Self.serveUnauthorizedResponse() }
                // The app's privacy and fill preferences can change while the server runs.
                let allAccounts = runtime.dashboardAllAccounts
                let identity = Self.resolveDashboardIdentityMode(
                    configured: runtime.dashboardIdentityMode,
                    hidesPersonalInfo: Self.hidePersonalInfoFromDefaults(),
                    allAccounts: allAccounts)
                let showUsed = Self.usageBarsShowUsedFromDefaults()
                let snapshot = try await runtime.cache.configSnapshot(from: runtime.configStore)
                let enabledPlugins = DashboardLocalPlugin.enabled(
                    in: snapshot.config, identityMode: runtime.dashboardPluginIdentity)
                let selectedPlugin = enabledPlugins.first { $0.id == provider }
                let plugins = selectedPlugin.map { [$0] } ?? (provider == nil ? enabledPlugins : [])
                let key = try Self.serveDashboardOperationKey(
                    identityMode: identity,
                    usageBarsShowUsed: showUsed,
                    provider: provider,
                    allAccounts: allAccounts,
                    userPluginID: selectedPlugin?.id)
                let providers = selectedPlugin == nil ? try provider.map(Self.parseServeProvider)?.asList : []
                if try Self.dashboardSnapshotDetail(rawDetail) == .shell {
                    let shell = DashboardSnapshotBuilder.makeShellSnapshot(
                        config: snapshot.config,
                        providers: providers,
                        generatedAt: Date(),
                        refreshInterval: runtime.refreshInterval,
                        codexBarVersion: runtime.healthVersion,
                        usageBarsShowUsed: showUsed)
                    let payload = shell.appendingPlugins(plugins.map { $0.row(detail: .shell) })
                    return Self.addingNoStore(Self.serveJSON(payload))
                }
                return await cached(
                    key, fingerprint: snapshot.cacheToken, staleWhileRevalidate: false, refresh: forceRefresh)
                {
                    await Self.serveDashboardSnapshot(
                        context: DashboardSnapshotContext(
                            config: snapshot.config,
                            usage: runtime.usageContext(
                                snapshot,
                                startedAt: startedAt,
                                forceRefresh: forceRefresh,
                                allAccounts: allAccounts,
                                includeCodex: allAccounts),
                            costCollection: runtime.costContext(snapshot, startedAt: startedAt),
                            costRefreshesPricingInBackground: Self.serveCostRefreshesPricingInBackground,
                            codexBarVersion: runtime.healthVersion),
                        identityMode: identity,
                        providers: providers,
                        plugins: plugins,
                        pluginOperations: runtime.dashboardPluginOperations,
                        usageBarsShowUsed: showUsed)
                }
            }
        } catch {
            let status: CLIHTTPStatus = error is CLIArgumentError ? .badRequest : .internalServerError
            return Self.addingNoStore(Self.serveError(status: status, message: error.localizedDescription))
        }
    }

    private static func dashboardSnapshotDetail(_ rawDetail: String?) throws -> DashboardSnapshotDetail {
        guard let rawDetail else { return .full }
        guard let detail = DashboardSnapshotDetail(rawValue: rawDetail) else {
            throw CLIArgumentError("Unknown dashboard detail '\(rawDetail)'.")
        }
        return detail
    }

    static func loadServeConfigSnapshot(
        configStore: CodexBarConfigStore = CodexBarConfigStore()) throws -> CLIServeConfigSnapshot
    {
        let loaded = try configStore.loadSnapshot()
        let config = loaded.config ?? CodexBarConfig.makeDefault()
        return try CLIServeConfigSnapshot(
            config: config,
            cacheToken: Self.serveConfigCacheToken(for: config),
            source: loaded.data)
    }

    static func serveDashboardOperationKey(
        identityMode: DashboardIdentityMode,
        usageBarsShowUsed: Bool,
        provider: String?,
        allAccounts: Bool = false,
        userPluginID: String? = nil) throws -> String
    {
        let kind = "dashboard-\(identityMode.rawValue)-\(usageBarsShowUsed ? "used" : "remaining")"
            + (allAccounts ? "-all-accounts" : "")
        if let userPluginID { return "\(kind):plugin:\(userPluginID)" }
        return try self.serveOperationKey(kind: kind, provider: provider.map(Self.parseServeProvider))
    }

    static func serveOperationKey(kind: String, provider: ProviderSelection?) -> String {
        guard let providers = provider?.asList else { return "\(kind):default" }
        return "\(kind):\(providers.map(\.rawValue).joined(separator: ","))"
    }

    static func serveCacheKey(operationKey: String, configToken: String) -> String {
        "\(operationKey):\(configToken)"
    }

    static func serveConfigCacheToken(for config: CodexBarConfig) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(config.normalized())
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    static let serveForcedRefreshMinimumInterval: Duration = .seconds(5)

    static func cachedServeResponse(
        key: String,
        cache: CLIServeResponseCache,
        refreshInterval: TimeInterval,
        requestTimeout: TimeInterval = CodexBarCLI.defaultServeRequestTimeout,
        startedAt: ContinuousClock.Instant = ContinuousClock().now,
        configFingerprint: String = "",
        staleWhileRevalidate: Bool = false,
        forceRefresh: Bool = false,
        makeResponse: @Sendable @escaping () async -> CLILocalHTTPResponse) async -> CLILocalHTTPResponse
    {
        let deadline = Self.serveRequestDeadline(startedAt: startedAt, requestTimeout: requestTimeout)
        let cacheKey = Self.serveCacheKey(operationKey: key, configToken: configFingerprint)
        if !forceRefresh, let response = await cache.cachedResponse(for: cacheKey, now: cache.wallClock()) {
            return response
        }

        let policy = CLIServeResponseCache.CachePolicy(
            ttl: refreshInterval,
            staleTTL: Self.serveStaleTTL(refreshInterval: refreshInterval))
        if !forceRefresh, staleWhileRevalidate,
           let stale = await cache.staleResponseForRevalidation(
               for: cacheKey, staleTTL: policy.staleTTL, now: cache.wallClock())
        {
            Task.detached { _ = await refresh() }
            return stale
        }
        return await refresh()

        @Sendable func refresh() async -> CLILocalHTTPResponse {
            @Sendable func commit(_ response: CLILocalHTTPResponse) async -> CLILocalHTTPResponse {
                await cache.completeFetch(
                    response,
                    for: cacheKey,
                    policy: policy,
                    now: cache.wallClock(),
                    shouldCache: Self.shouldCacheServeResponse(response))
            }
            let outcome = await cache.operations.value(
                for: key,
                fingerprint: configFingerprint,
                deadline: deadline,
                timeoutValue: CLIServeCoordinatedResponse(response: Self.serveTimeoutResponse(), isCommitted: false),
                accept: { fetched in
                    await CLIServeCoordinatedResponse(response: commit(fetched.response), isCommitted: true)
                },
                operation: {
                    if !forceRefresh, let response = await cache.cachedResponse(for: cacheKey, now: cache.wallClock()) {
                        return CLIServeCoordinatedResponse(response: response, isCommitted: false)
                    }
                    return await CLIServeCoordinatedResponse(response: makeResponse(), isCommitted: false)
                })
            // A timed-out waiter still needs the stale policy while the source finishes independently.
            return outcome.isCommitted ? outcome.response : await commit(outcome.response)
        }
    }

    static func serveRequestDeadline(
        startedAt: ContinuousClock.Instant,
        requestTimeout: TimeInterval) -> ContinuousClock.Instant?
    {
        let timeout = Self.clampedServeRequestTimeout(requestTimeout)
        guard timeout > 0 else { return nil }
        return startedAt.advanced(by: .seconds(timeout))
    }

    static func serveProviderDeadline(
        startedAt: ContinuousClock.Instant,
        requestTimeout: TimeInterval) -> ContinuousClock.Instant?
    {
        guard let timeout = self.serveProviderTimeout(requestTimeout: requestTimeout) else { return nil }
        return startedAt.advanced(by: .seconds(timeout))
    }

    /// How long a last-good response may be served in place of a failed
    /// refresh. Ten refresh intervals, with a five-minute floor and one-hour
    /// ceiling. Zero (stale fallback disabled) when response caching is disabled.
    static func serveStaleTTL(refreshInterval: TimeInterval) -> TimeInterval {
        guard refreshInterval > 0 else { return 0 }
        guard refreshInterval.isFinite else { return CLIServeResponseCache.maximumStaleTTL }
        return min(max(refreshInterval * 10, 300), CLIServeResponseCache.maximumStaleTTL)
    }

    static func shouldCacheServeResponse(_ response: CLILocalHTTPResponse) -> Bool {
        guard response.status == .ok else { return false }
        guard let payload = try? JSONSerialization.jsonObject(with: response.body) as? [[String: Any]] else {
            return true
        }
        return !payload.contains(where: CLIServeResponseCache.hasError)
    }

    private static func serveUsage(
        selection: ProviderSelection,
        context: ServeUsageContext) async -> CLILocalHTTPResponse
    {
        do {
            let output = try await Self.serveUsageOutput(selection: selection, context: context)
            return Self.serveJSON(output.payload, usageCacheKeys: output.payload.map(\.cacheAccountKey))
        } catch {
            return self.serveError(status: .internalServerError, message: error.localizedDescription)
        }
    }

    /// Per-provider fetch budget for `/usage` and `/cost`. Finite provider work
    /// is bounded below the outer request deadline so the empty 504 stays a last resort.
    /// `nil` preserves the documented disabled serve deadline without changing
    /// provider-specific internal timeouts.
    static func serveProviderTimeout(requestTimeout: TimeInterval) -> TimeInterval? {
        guard requestTimeout > 0, requestTimeout.isFinite else { return nil }
        let clampedTimeout = min(requestTimeout, Self.maximumServeRequestTimeout)
        // 0.8x keeps the budget strictly below the finite deadline at every
        // value (including sub-second and capped timeouts), so the empty-504
        // deadline can never preempt a provider's own bound.
        return clampedTimeout * 0.8
    }

    /// Collects usage for each provider concurrently. When `deadline` is non-nil,
    /// a provider that exceeds its budget contributes a provider error
    /// row instead of blocking the others, so the overall response still renders
    /// every healthy provider. (Per-account error rows that carry a
    /// cache key are merged with last-known-good by `CLIServeResponseCache`; a
    /// default timeout row is account-agnostic and is not reconstructed. Expanded
    /// dashboards can publish completed siblings plus account-local timeout rows;
    /// unfinished accounts carry no cache key, so stale usage is never reassigned.) Each
    /// deadline is absolute from HTTP request entry. The operation coordinator
    /// retains timed-out sources until they really exit, preventing a later route
    /// from stacking work for that provider. Results are merged in caller order.
    static func serveCollectUsageOutputs(
        providers: [UsageProvider],
        configFingerprint: String,
        deadline: ContinuousClock.Instant?,
        operations: CLIServeOperationCoordinator<UsageCommandOutput>,
        forceRefresh: Bool = false,
        fetch: @Sendable @escaping (
            UsageProvider,
            @escaping CLIServeOperationCoordinator<UsageCommandOutput>.PublishPartial) async -> UsageCommandOutput)
        async -> UsageCommandOutput
    {
        await withTaskGroup(of: (Int, UsageCommandOutput).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask {
                    let timeout = Self.serveProviderTimeoutOutput(provider: provider)
                    let output = await operations.value(
                        for: provider.rawValue,
                        fingerprint: configFingerprint,
                        deadline: deadline,
                        timeoutValue: timeout,
                        operationWithProgress: { publish in
                            do {
                                try await operations.waitForRefreshInterval(
                                    for: provider.rawValue,
                                    minimumInterval: forceRefresh ? Self.serveForcedRefreshMinimumInterval : .zero)
                            } catch {
                                return timeout
                            }
                            return await fetch(provider, publish)
                        })
                    return (index, output)
                }
            }
            var results = [UsageCommandOutput?](repeating: nil, count: providers.count)
            for await (index, output) in group {
                results[index] = output
            }
            var output = UsageCommandOutput()
            for case let result? in results {
                output.merge(result)
            }
            return output
        }
    }

    /// Provider-level error row for a fetch that exceeded its per-provider budget.
    static func serveProviderTimeoutOutput(provider: UsageProvider) -> UsageCommandOutput {
        var output = UsageCommandOutput()
        output.exitCode = .failure
        output.payload.append(Self.makeProviderErrorPayload(
            provider: provider,
            account: nil,
            source: "auto",
            status: nil,
            error: CLIServeTimeoutError(errorDescription: "\(provider.rawValue) usage timed out"),
            kind: .provider))
        return output
    }

    private static func serveCost(
        selection: ProviderSelection,
        config: CodexBarConfig,
        context: ServeCostCollectionContext) async -> CLILocalHTTPResponse
    {
        let providers = Self.costProviders(from: selection)
        guard !providers.isEmpty else {
            return Self.serveError(
                status: .badRequest,
                message: "cost is only supported for \(Self.costSupportedProviderNames())")
        }

        let payload = await Self.collectCostPayloads(
            providers: providers,
            config: config,
            context: context,
            refreshPricingInBackground: Self.serveCostRefreshesPricingInBackground)
        return Self.serveJSON(payload)
    }

    static func collectCostPayloads(
        providers: [UsageProvider],
        config: CodexBarConfig,
        context: ServeCostCollectionContext,
        refreshPricingInBackground: Bool) async -> [CostPayload]
    {
        let fetcher = CostUsageFetcher(totalsIn: context.calendar)
        let piSessionProcessContexts = await Self.piSessionProcessContextsForCost(
            providers: providers,
            includePiSessions: true)
        return await Self.collectConfiguredCostPayloads(
            providers: providers,
            config: config,
            context: context)
        { provider, cursorCookieHeaderOverride in
            do {
                let providerConfig = config.providerConfig(for: provider.instanceID)
                let snapshot = try await fetcher.loadTokenSnapshot(
                    provider: provider,
                    antigravityAdditionalProfileHomes: providerConfig?.antigravityAdditionalProfileHomes ?? [],
                    now: context.snapshotDate,
                    forceRefresh: false,
                    historyDays: context.period.days(
                        now: context.snapshotDate, calendar: context.calendar),
                    cursorCookieHeaderOverride: cursorCookieHeaderOverride,
                    refreshPricingInBackground: refreshPricingInBackground,
                    includePiSessions: Self.costIncludePiSessions(
                        provider: provider,
                        selectedProviders: providers,
                        groupBy: .none,
                        format: .json,
                        includePiSessions: true),
                    piSessionProcessContexts: piSessionProcessContexts).reporting(context.period)
                return Self.makeCostPayload(
                    provider: provider,
                    snapshot: snapshot,
                    error: nil,
                    calendar: context.calendar)
            } catch {
                return Self.makeCostPayload(provider: provider, snapshot: nil, error: error)
            }
        }
    }

    static func collectConfiguredCostPayloads(
        providers: [UsageProvider],
        config: CodexBarConfig,
        context: ServeCostCollectionContext,
        fetch: @Sendable @escaping (UsageProvider, String?) async -> CostPayload) async -> [CostPayload]
    {
        // Keep every dashboard transport aligned with the configured Cursor credential source.
        // Policy failures remain row-local so other providers still render.
        let cursorCookieSettings: ProviderSettingsSnapshot.CursorProviderSettings?
        let cursorCookieSettingsError: Error?
        do {
            cursorCookieSettings = try Self.cursorCookieSettings(config: config, providers: providers)
            cursorCookieSettingsError = nil
        } catch {
            cursorCookieSettings = nil
            cursorCookieSettingsError = error
        }

        return await Self.serveCollectCostPayloads(
            providers: providers,
            context: context)
        { provider in
            if let error = Self.cursorCostAvailabilityError(
                provider,
                settings: cursorCookieSettings,
                resolutionError: cursorCookieSettingsError)
            {
                return Self.makeCostPayload(provider: provider, snapshot: nil, error: error)
            }
            return await fetch(
                provider,
                Self.cursorCostHeaderOverride(provider, settings: cursorCookieSettings))
        }
    }

    static func serveCollectCostPayloads(
        providers: [UsageProvider],
        context: ServeCostCollectionContext,
        fetch: @Sendable @escaping (UsageProvider) async -> CostPayload) async -> [CostPayload]
    {
        // Preserve the established scan order. The injected fetch decides whether
        // pricing refresh is awaited; provider deadlines still bound each row.
        // Provider-specific by design: the same provider may be requested once as
        // an inclusive Claude/Codex row and once as native-only when Pi is emitted
        // separately. Keep those operations from coalescing under one config key.
        var payload: [CostPayload] = []
        for provider in providers {
            let deadline = Self.serveCostProviderDeadline(
                startedAt: context.now(),
                providerTimeout: context.providerTimeout,
                requestDeadline: context.requestDeadline)
            let timeout = Self.makeCostPayload(
                provider: provider,
                snapshot: nil,
                error: CLIServeTimeoutError(errorDescription: "\(provider.rawValue) cost refresh timed out"))
            let includesPi = Self.costIncludePiSessions(
                provider: provider,
                selectedProviders: providers,
                groupBy: .none,
                format: .json,
                includePiSessions: true)
            let mode = includesPi ? "inclusive" : "native"
            let operationFingerprint = context.configFingerprint
                + context.period.identity(now: context.snapshotDate, calendar: context.calendar)
                + "|piAccounting=\(provider.rawValue):\(mode)"
            let item = await context.providerOperations.value(
                for: provider.rawValue,
                fingerprint: operationFingerprint,
                deadline: deadline,
                timeoutValue: timeout)
            {
                await fetch(provider)
            }
            payload.append(item)
        }
        return payload
    }

    /// Gives a sequential cost scan its full provider budget from the point it
    /// actually starts, without allowing the overall HTTP request to overrun.
    static func serveCostProviderDeadline(
        startedAt: ContinuousClock.Instant,
        providerTimeout: TimeInterval?,
        requestDeadline: ContinuousClock.Instant?) -> ContinuousClock.Instant?
    {
        guard let providerTimeout else { return requestDeadline }
        let providerDeadline = startedAt.advanced(by: .seconds(max(0, providerTimeout)))
        guard let requestDeadline else { return providerDeadline }
        return min(providerDeadline, requestDeadline)
    }

    private static func parseServeProvider(_ rawProvider: String) throws -> ProviderSelection {
        guard let selection = ProviderSelection(argument: rawProvider) else {
            throw CLIArgumentError("Unknown provider '\(rawProvider)'.")
        }
        return selection
    }

    static func serveHealthResponse(version: String?) -> CLILocalHTTPResponse {
        self.serveJSON(ServeHealthPayload(status: "ok", version: version))
    }

    /// The data routes (`/accounts`, `/usage`, `/cost`, `/dashboard/v1/snapshot`) carry account
    /// data; keep every response on them out of shared HTTP caches. Idempotent:
    /// responses that already declare a Cache-Control policy (e.g. 401s) pass
    /// through unchanged.
    static func addingNoStore(_ response: CLILocalHTTPResponse) -> CLILocalHTTPResponse {
        guard !response.extraHeaders.contains(where: { $0.0.lowercased() == "cache-control" }) else {
            return response
        }
        return CLILocalHTTPResponse(
            status: response.status,
            body: response.body,
            contentType: response.contentType,
            extraHeaders: response.extraHeaders + [("Cache-Control", "no-store")],
            usageCacheKeys: response.usageCacheKeys)
    }

    /// 401 for the dashboard routes: advertises the bearer scheme and keeps the
    /// response out of caches, matching the snapshot responses it guards.
    static func serveUnauthorizedResponse() -> CLILocalHTTPResponse {
        self.serveJSON(
            ServeErrorPayload(error: "unauthorized"),
            status: .unauthorized,
            extraHeaders: [
                ("WWW-Authenticate", "Bearer"),
                ("Cache-Control", "no-store"),
            ])
    }

    static func serveJSON(
        _ payload: some Encodable,
        status: CLIHTTPStatus = .ok,
        extraHeaders: [(String, String)] = [],
        usageCacheKeys: [String?]? = nil) -> CLILocalHTTPResponse
    {
        let json = Self.encodeJSON(payload, pretty: false) ?? "{}"
        return CLILocalHTTPResponse(
            status: status,
            body: Data(json.utf8),
            extraHeaders: extraHeaders,
            usageCacheKeys: usageCacheKeys)
    }

    static func serveError(status: CLIHTTPStatus, message: String) -> CLILocalHTTPResponse {
        self.serveJSON(ServeErrorPayload(error: message), status: status)
    }
}
