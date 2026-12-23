import Foundation

#if os(macOS)
/// Manages automatic session keepalive for Augment to prevent cookie expiration.
///
/// This actor monitors cookie expiration and proactively refreshes the session
/// before cookies expire, ensuring uninterrupted access to Augment APIs.
@MainActor
public final class AugmentSessionKeepalive {
    // MARK: - Configuration

    /// How often to check if session needs refresh (default: 1 minute for faster recovery)
    private let checkInterval: TimeInterval = 60

    /// Refresh session this many seconds before cookie expiration (default: 5 minutes)
    private let refreshBufferSeconds: TimeInterval = 300

    /// Minimum time between refresh attempts (default: 1 minute for faster recovery)
    private let minRefreshInterval: TimeInterval = 60

    /// Maximum time to wait for session refresh (default: 30 seconds)
    private let refreshTimeout: TimeInterval = 30

    /// Longest time a healthy session goes without re-reading the browser cookies (default: 30 minutes)
    private let sessionCheckInterval: TimeInterval = 1800

    // MARK: - State

    private(set) var timerTask: Task<Void, Never>?
    private var refreshTasks: [UUID: Task<Void, Never>] = [:]
    private var lifecycle = UUID()
    private var stopped = false
    private let dependencies: AugmentKeepaliveDependencies
    private var lastRefreshAttempt: Date?
    private var lastSuccessfulRefresh: Date?
    /// The last browser read stays valid until then; nil reads again on the next tick.
    private var nextSessionCheck: Date?
    var isRefreshing: Bool {
        !self.refreshTasks.isEmpty
    }

    private let logger: ((String) -> Void)?
    private let onSessionRecovered: (() async -> Void)?
    private let onLoginRequired: (() -> Void)?

    /// Track consecutive failures to stop retrying after too many failures
    private(set) var consecutiveFailures = 0
    private let maxConsecutiveFailures = 3

    // MARK: - Initialization

    public convenience init(
        logger: ((String) -> Void)? = nil,
        onSessionRecovered: (() async -> Void)? = nil,
        onLoginRequired: (() -> Void)? = nil)
    {
        self.init(
            dependencies: .live,
            logger: logger,
            onSessionRecovered: onSessionRecovered,
            onLoginRequired: onLoginRequired)
    }

    init(
        dependencies: AugmentKeepaliveDependencies,
        logger: ((String) -> Void)? = nil,
        onSessionRecovered: (() async -> Void)? = nil,
        onLoginRequired: (() -> Void)? = nil)
    {
        self.dependencies = dependencies
        self.logger = logger
        self.onSessionRecovered = onSessionRecovered
        self.onLoginRequired = onLoginRequired
    }

    deinit {
        self.timerTask?.cancel()
        self.refreshTasks.values.forEach { $0.cancel() }
    }

    // MARK: - Public API

    /// Start the automatic session keepalive timer
    public func start() {
        guard self.timerTask == nil else {
            self.log("Keepalive already running")
            return
        }
        self.stopped = false
        let lifecycle = self.lifecycle

        self.log("🚀 Starting Augment session keepalive")
        self.log(
            "   - Check interval: \(Int(self.checkInterval))s "
                + "(\(Self.durationDescription(seconds: self.checkInterval)))")
        self.log(
            "   - Refresh buffer: \(Int(self.refreshBufferSeconds))s "
                + "(\(Self.durationDescription(seconds: self.refreshBufferSeconds)) before expiry)")
        self.log(
            "   - Min refresh interval: \(Int(self.minRefreshInterval))s "
                + "(\(Self.durationDescription(seconds: self.minRefreshInterval)))")

        let sleep = self.dependencies.sleep
        let interval = self.checkInterval
        self.timerTask = Task(priority: .utility) { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await sleep(.seconds(interval)) } catch { return }
                guard self?.canRun(lifecycle) == true else { return }
                await self?.checkAndRefreshIfNeeded(lifecycle: lifecycle)
            }
        }

        self.log("✅ Keepalive timer started successfully")
    }

    /// Stop the timer and invalidate all work from this lifecycle.
    public func stop() {
        self.log("Stopping Augment session keepalive")
        self.stopped = true
        self.nextSessionCheck = nil
        self.lifecycle = UUID()
        self.timerTask?.cancel()
        self.timerTask = nil
        self.refreshTasks.values.forEach { $0.cancel() }
        self.refreshTasks.removeAll()
    }

    /// Manually trigger a session refresh (bypasses rate limiting)
    public func forceRefresh() async {
        self.log("Force refresh requested")
        await self.performRefresh(forced: true)
    }

    // MARK: - Private Implementation

    private func canRun(_ lifecycle: UUID) -> Bool {
        !self.stopped && self.lifecycle == lifecycle && !Task.isCancelled
    }

    private func requireActive(_ lifecycle: UUID) throws {
        guard self.canRun(lifecycle) else { throw CancellationError() }
    }

    private func checkAndRefreshIfNeeded(lifecycle: UUID) async {
        guard self.canRun(lifecycle) else { return }
        guard !self.isRefreshing else {
            self.log("Refresh already in progress, skipping check")
            return
        }

        if self.consecutiveFailures >= self.maxConsecutiveFailures {
            self.log("⏸️ Keepalive has given up after \(self.maxConsecutiveFailures) consecutive failures")
            self.log("   User must manually log in to Augment and click 'Refresh Session'")
            return
        }

        // Reading the session copies and decrypts browser cookie stores, so idle ticks must not repeat it.
        if let nextSessionCheck, Date() < nextSessionCheck { return }

        // Rate limit: don't refresh too frequently
        if let lastAttempt = self.lastRefreshAttempt {
            let timeSinceLastAttempt = Date().timeIntervalSince(lastAttempt)
            if timeSinceLastAttempt < self.minRefreshInterval {
                self.log(
                    "Skipping refresh (last attempt \(Int(timeSinceLastAttempt))s ago, " +
                        "min interval: \(Int(self.minRefreshInterval))s)")
                return
            }
        }

        if self.shouldRefreshSession() {
            await self.performRefresh(forced: false)
        }
    }

    private func shouldRefreshSession() -> Bool {
        self.nextSessionCheck = nil
        do {
            let session = try self.dependencies.importSession(self.logger)

            self.log("📊 Cookie Status Check:")
            self.log("   Total cookies: \(session.cookies.count)")
            self.log("   Source: \(session.sourceLabel)")

            // Log each cookie's expiration status
            for cookie in session.cookies {
                if let expiry = cookie.expiresDate {
                    let timeUntil = expiry.timeIntervalSinceNow
                    let status = timeUntil > 0 ? "expires in \(Int(timeUntil))s" : "EXPIRED \(Int(-timeUntil))s ago"
                    self.log("   - \(cookie.name): \(status)")
                } else {
                    self.log("   - \(cookie.name): session cookie (no expiry)")
                }
            }

            guard let earliest = session.cookies.lazy.compactMap(\.expiresDate).min() else {
                self.log("   All cookies are session cookies (no expiration dates)")
                guard let lastRefresh = self.lastSuccessfulRefresh else {
                    self.log("   ⚠️ Never refreshed - doing initial refresh")
                    return true
                }
                let elapsed = Date().timeIntervalSince(lastRefresh)
                if elapsed > self.sessionCheckInterval {
                    self.log("   ⚠️ Need periodic refresh (\(Int(elapsed))s since last refresh)")
                    return true
                }
                self.log("   ✅ Recently refreshed (\(Int(elapsed))s ago)")
                self.nextSessionCheck = lastRefresh.addingTimeInterval(self.sessionCheckInterval)
                return false
            }

            let timeUntilExpiration = earliest.timeIntervalSinceNow
            let expiringCookie = session.cookies.first { $0.expiresDate == earliest }
            let needsRefresh = timeUntilExpiration < self.refreshBufferSeconds
            self.log(needsRefresh ? "   ⚠️ REFRESH NEEDED:" : "   ✅ Session healthy:")
            self.log("      Earliest expiring cookie: \(expiringCookie?.name ?? "unknown")")
            self.log("      Time until expiration: \(Int(timeUntilExpiration))s")
            if needsRefresh {
                self.log("      Refresh threshold: \(Int(self.refreshBufferSeconds))s")
            } else {
                self.nextSessionCheck = min(
                    earliest.addingTimeInterval(-self.refreshBufferSeconds),
                    Date().addingTimeInterval(self.sessionCheckInterval))
            }
            return needsRefresh
        } catch {
            self.log("✗ Failed to check session: \(error.localizedDescription)")
            return false
        }
    }

    func performRefresh(forced: Bool) async {
        let lifecycle = self.lifecycle
        guard self.canRun(lifecycle) else { return }
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.refreshTasks.removeValue(forKey: id) }
            guard self.canRun(lifecycle) else { return }
            await self.performRefreshPass(forced: forced, lifecycle: lifecycle)
        }
        self.refreshTasks[id] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performRefreshPass(forced: Bool, lifecycle: UUID) async {
        guard self.canRun(lifecycle) else { return }
        self.lastRefreshAttempt = Date()
        self.nextSessionCheck = nil

        self.log(forced ? "Performing forced session refresh..." : "Performing automatic session refresh...")

        // If this is a forced refresh (user clicked "Refresh Session"), reset failure tracking
        if forced {
            self.consecutiveFailures = 0
            self.log("🔄 Manual refresh - resetting failure tracking")
        }

        do {
            // Step 1: Ping the session endpoint to trigger cookie refresh
            let refreshed = try await self.pingSessionEndpoint(lifecycle: lifecycle)
            guard self.canRun(lifecycle) else { return }

            if refreshed {
                // Step 2: Re-import cookies from browser
                try await self.dependencies.sleep(.seconds(1)) // Brief delay for browser to update cookies
                guard self.canRun(lifecycle) else { return }
                let newSession = try self.dependencies.importSession(self.logger)

                await self.dependencies.storeCookies(newSession.cookies)
                guard self.canRun(lifecycle) else { return }
                self.dependencies.cacheSession(newSession)

                self.log(
                    "✅ Session refresh successful - imported \(newSession.cookies.count) cookies " +
                        "from \(newSession.sourceLabel)")
                self.lastSuccessfulRefresh = Date()

                // Reset failure tracking on success
                self.consecutiveFailures = 0

                if let callback = self.onSessionRecovered {
                    self.log("🔄 Triggering usage refresh after session refresh")
                    await callback()
                }
            } else {
                self.log("⚠️ Session refresh returned no new cookies")
                self.recordFailure()
            }
        } catch AugmentSessionKeepaliveError.sessionExpired {
            guard self.canRun(lifecycle) else { return }
            self.log("🔐 Session expired - attempting automatic recovery...")
            self.recordFailure()
            if self.consecutiveFailures >= self.maxConsecutiveFailures {
                self.notifyUserLoginRequired(lifecycle: lifecycle)
            } else {
                await self.attemptSessionRecovery(lifecycle: lifecycle)
            }
        } catch {
            guard self.canRun(lifecycle), !(error is CancellationError) else { return }
            self.log("✗ Session refresh failed: \(error.localizedDescription)")
            self.recordFailure()
        }
    }

    private func recordFailure() {
        self.consecutiveFailures += 1
        if self.consecutiveFailures >= self.maxConsecutiveFailures {
            self.log("❌ Too many consecutive failures (\(self.consecutiveFailures)) - giving up")
            self.log("   User must manually log in to Augment and click 'Refresh Session'")
        }
    }

    /// Attempt to recover from an expired session by triggering browser re-authentication
    private func attemptSessionRecovery(lifecycle: UUID) async {
        guard self.canRun(lifecycle) else { return }
        self.log("🔄 Attempting automatic session recovery...")
        self.log("   Strategy: Open Augment dashboard to trigger browser re-auth")

        self.dependencies.openDashboard()
        self.log("   ✅ Opened Augment dashboard in browser")
        self.log("   ⏳ Waiting 5 seconds for browser to re-authenticate...")
        do { try await self.dependencies.sleep(.seconds(5)) } catch { return }
        guard self.canRun(lifecycle) else { return }

        do {
            let newSession = try self.dependencies.importSession(self.logger)
            self.log("   ✅ Session recovery successful - imported \(newSession.cookies.count) cookies")
            self.lastSuccessfulRefresh = Date()
            let isValid = try await self.pingSessionEndpoint(lifecycle: lifecycle)
            guard self.canRun(lifecycle) else { return }
            if isValid {
                self.log("   ✅ Session verified - recovery complete!")
                if let callback = self.onSessionRecovered {
                    self.log("   🔄 Triggering usage refresh after successful recovery")
                    await callback()
                }
                return
            }
            self.log("   ⚠️ Session imported but not yet valid - may need manual login")
        } catch {
            guard self.canRun(lifecycle), !(error is CancellationError) else { return }
            self.log("   ✗ Session recovery failed: \(error.localizedDescription)")
            self.log("   ℹ️ User needs to manually log in to Augment")
        }
        self.notifyUserLoginRequired(lifecycle: lifecycle)
    }

    private func notifyUserLoginRequired(lifecycle: UUID) {
        guard self.canRun(lifecycle) else { return }
        self.onLoginRequired?()
    }

    /// Ping Augment's session endpoint to trigger cookie refresh
    private func pingSessionEndpoint(lifecycle: UUID) async throws -> Bool {
        try self.requireActive(lifecycle)
        // Try to get current cookies first
        let currentSession = try? self.dependencies.importSession(self.logger)
        guard let cookieHeader = currentSession?.cookieHeader else {
            self.log("No cookies available for session ping")
            return false
        }

        self.log("🔄 Attempting session refresh...")

        // Try multiple endpoints - Augment might use different auth patterns
        let endpoints = [
            "https://app.augmentcode.com/api/auth/session", // NextAuth pattern
            "https://app.augmentcode.com/api/session", // Alternative
            "https://app.augmentcode.com/api/user", // User endpoint
        ]

        var receivedUnauthorized = false

        for (index, urlString) in endpoints.enumerated() {
            try self.requireActive(lifecycle)
            self.log("   Trying endpoint \(index + 1)/\(endpoints.count): \(urlString)")

            guard let sessionURL = URL(string: urlString) else { continue }
            var request = URLRequest(url: sessionURL)
            request.timeoutInterval = self.refreshTimeout
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("https://app.augmentcode.com", forHTTPHeaderField: "Origin")
            request.setValue("https://app.augmentcode.com", forHTTPHeaderField: "Referer")

            do {
                let (data, response) = try await self.dependencies.send(request)
                try self.requireActive(lifecycle)

                guard let httpResponse = response as? HTTPURLResponse else {
                    self.log("   ✗ Invalid response type")
                    continue
                }

                self.log("   Response: HTTP \(httpResponse.statusCode)")

                switch httpResponse.statusCode {
                case 200:
                    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        self.log("   ⚠️ 200 OK but response is not JSON")
                        continue
                    }
                    self.log("   JSON response keys: \(json.keys.joined(separator: ", "))")
                    if json["user"] != nil || json["email"] != nil || json["session"] != nil {
                        self.log("   ✅ Valid session data found!")
                        return true
                    }
                    self.log("   ⚠️ 200 OK but no session data in response")
                case 401:
                    self.log("   ✗ 401 Unauthorized - session expired")
                    receivedUnauthorized = true
                case 404:
                    self.log("   ✗ 404 Not Found - trying next endpoint")
                default:
                    self.log("   ✗ HTTP \(httpResponse.statusCode) - trying next endpoint")
                }
            } catch {
                guard self.canRun(lifecycle), !(error is CancellationError) else { throw CancellationError() }
                self.log("   ✗ Request failed: \(error.localizedDescription)")
            }
        }

        // Any 401 signals expiry if no endpoint validated the session.
        if receivedUnauthorized {
            self.log("⚠️ All endpoints returned 401 - session is expired")
            throw AugmentSessionKeepaliveError.sessionExpired
        }

        self.log("⚠️ All session endpoints failed or returned no valid data")
        return false
    }

    private static let log = CodexBarLog.logger(LogCategories.provider(.augment, scope: "keepalive"))

    private static func durationDescription(seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(seconds.rounded()))
        if totalSeconds >= 60, totalSeconds % 60 == 0 {
            let minutes = totalSeconds / 60
            return "\(minutes) minute\(minutes == 1 ? "" : "s")"
        }
        return "\(totalSeconds) second\(totalSeconds == 1 ? "" : "s")"
    }

    private func log(_ message: String) {
        let timestamp = Date().formatted(date: .omitted, time: .standard)
        let fullMessage = "[\(timestamp)] [AugmentKeepalive] \(message)"
        self.logger?(fullMessage)
        Self.log.debug(fullMessage)
    }
}

// MARK: - Errors

public enum AugmentSessionKeepaliveError: LocalizedError, Sendable {
    case invalidResponse
    case sessionExpired
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "Invalid response from session endpoint"
        case .sessionExpired:
            "Session has expired"
        case let .networkError(message):
            "Network error: \(message)"
        }
    }
}

#endif
