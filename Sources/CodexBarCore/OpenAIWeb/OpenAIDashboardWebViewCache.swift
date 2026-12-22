#if os(macOS)
import AppKit
import Foundation
import WebKit

struct OpenAIDashboardWebViewLease {
    let webView: WKWebView
    let log: (String) -> Void
    let setPreserveLoadedPageOnRelease: (Bool) -> Void
    let release: () -> Void
}

@MainActor
final class OpenAIDashboardWebViewCache {
    static let shared = OpenAIDashboardWebViewCache()
    fileprivate static let log = CodexBarLog.logger(LogCategories.provider(.openai, scope: "webview"))

    @MainActor
    private final class Acquisition {
        let key: ObjectIdentifier
        var entry: Entry?
        var isInvalidated = false

        init(key: ObjectIdentifier) {
            self.key = key
        }

        func checkCancellation() throws {
            try Task.checkCancellation()
            if self.isInvalidated { throw CancellationError() }
            if let entry, Date() >= entry.deadline { throw URLError(.timedOut) }
        }
    }

    @MainActor
    private final class NavigationCancellationState {
        private weak var webView: WKWebView?
        private var delegate: NavigationDelegate?
        private var isCancelled = false

        func install(webView: WKWebView, delegate: NavigationDelegate) {
            self.webView = webView
            self.delegate = delegate
            if self.isCancelled {
                self.cancel()
            }
        }

        func cancel() {
            self.isCancelled = true
            guard let webView, let delegate else { return }
            delegate.cancel()
            if webView.codexNavigationDelegate === delegate {
                webView.stopLoading()
                webView.navigationDelegate = nil
                webView.codexNavigationDelegate = nil
            }
            self.delegate = nil
            self.webView = nil
        }
    }

    @MainActor
    private final class Entry {
        let webView: WKWebView
        let host: OffscreenWebViewHost
        var lastUsedAt: Date
        var isBusy: Bool
        var preservedPageExpiresAt: Date?
        var deadlineTask: Task<Void, Never>?
        var deadline = Date.distantFuture

        init(
            webView: WKWebView,
            host: OffscreenWebViewHost,
            lastUsedAt: Date,
            isBusy: Bool)
        {
            self.webView = webView
            self.host = host
            self.lastUsedAt = lastUsedAt
            self.isBusy = isBusy
        }

        func idleExpiry(timeout: TimeInterval) -> Date {
            min(self.lastUsedAt.addingTimeInterval(timeout), self.preservedPageExpiresAt ?? .distantFuture)
        }

        func consumePreservedPageReuseIfAvailable(now: Date) -> Bool {
            guard let preservedPageExpiresAt else { return false }
            self.preservedPageExpiresAt = nil
            return preservedPageExpiresAt > now
        }

        func finishDeadline() {
            if self.deadlineTask != nil, Date() >= self.deadline {
                WebKitContentProcess.terminate(self.webView)
            }
            self.deadlineTask?.cancel()
            self.deadlineTask = nil
        }

        func close() {
            guard !self.host.isClosed else { return }
            // Keep the deadline armed through eviction until a suspended caller unwinds.
            self.isBusy = false
            self.preservedPageExpiresAt = nil
            self.host.close()
            let store = self.webView.configuration.websiteDataStore
            Task { await OpenAIDashboardCacheMaintenance.shared.clearIfNeeded(store) }
        }
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    /// Explicit invalidation outlives dictionary removal, but only while an acquire is suspended.
    private var acquisitions: [ObjectIdentifier: Acquisition] = [:]
    /// Keep the WebView alive only long enough for immediate retries/menu reopens.
    /// Long-lived hidden ChatGPT tabs still consume noticeable energy on some setups.
    private let idleTimeout: TimeInterval
    private var idlePruneWorkItem: DispatchWorkItem?
    private var idlePruneGeneration = 0
    #if DEBUG
    var prepareForTesting: ((WKWebView, TimeInterval, Bool) async throws -> Void)?
    var didCreateWebViewForTesting: ((WKWebView, AnyObject) -> Void)?
    #endif
    /// Reuse the validated analytics page only for the immediate next handoff.
    private let preservedPageHandoffTimeout: TimeInterval = 5
    private let reusablePageResetScript = """
    (() => {
      try {
        delete window.__codexbarDidScrollToCredits;
        delete window.__codexbarUsageBreakdownJSON;
        delete window.__codexbarUsageBreakdownDebug;
        return true;
      } catch {
        return false;
      }
    })();
    """
    private let preferredLanguageScript = """
    (() => {
      const define = (target, name, value) => {
        try {
          Object.defineProperty(target, name, {
            get: () => value,
            configurable: true
          });
        } catch {}
      };
      define(Navigator.prototype, 'language', 'en-US');
      define(Navigator.prototype, 'languages', ['en-US', 'en']);
      define(navigator, 'language', 'en-US');
      define(navigator, 'languages', ['en-US', 'en']);
    })();
    """

    init(idleTimeout: TimeInterval = 60) {
        self.idleTimeout = idleTimeout
    }

    private func evictEntry(_ entry: Entry, key: ObjectIdentifier) {
        entry.close()
        // An invalidated acquire may finish after a replacement has taken the same key.
        guard self.entries[key] === entry else { return }
        self.entries.removeValue(forKey: key)
        Self.log.debug("OpenAI webview evicted after release")
        self.scheduleNextIdlePrune()
    }

    // MARK: - Testing support

    #if DEBUG
    /// Number of cached WebView entries (for testing).
    var entryCount: Int {
        self.entries.count
    }

    var activeAcquisitionCountForTesting: Int {
        self.acquisitions.count
    }

    static func cleanupRequestCountForTesting(_ host: AnyObject) -> Int? {
        (host as? OffscreenWebViewHost)?.cleanupRequestCountForTesting
    }

    func cachedWebViewForTesting(for websiteDataStore: WKWebsiteDataStore) -> WKWebView? {
        self.entries[ObjectIdentifier(websiteDataStore)]?.webView
    }

    /// Check if a WebView is cached for the given data store (for testing).
    func hasCachedEntry(for websiteDataStore: WKWebsiteDataStore) -> Bool {
        let key = ObjectIdentifier(websiteDataStore)
        return self.entries[key] != nil
    }

    /// Force prune with a custom "now" timestamp (for testing idle timeout).
    func pruneForTesting(now: Date) {
        self.prune(now: now)
    }

    var idleTimeoutForTesting: TimeInterval {
        self.idleTimeout
    }

    var preservedPageHandoffTimeoutForTesting: TimeInterval {
        self.preservedPageHandoffTimeout
    }

    func hasPreservedPageForTesting(for websiteDataStore: WKWebsiteDataStore) -> Bool {
        let key = ObjectIdentifier(websiteDataStore)
        return self.entries[key]?.preservedPageExpiresAt != nil
    }

    func markPreservedPageForTesting(
        websiteDataStore: WKWebsiteDataStore,
        expiresAt: Date = .init().addingTimeInterval(5))
    {
        let key = ObjectIdentifier(websiteDataStore)
        guard let entry = self.entries[key] else { return }
        entry.preservedPageExpiresAt = expiresAt
        self.scheduleNextIdlePrune()
    }

    func consumePreservedPageForTesting(websiteDataStore: WKWebsiteDataStore, now: Date = Date()) -> Bool {
        let key = ObjectIdentifier(websiteDataStore)
        guard let entry = self.entries[key] else { return false }
        return entry.consumePreservedPageReuseIfAvailable(now: now)
    }

    /// Seed a cached entry without navigating a real page (for test stability).
    @discardableResult
    func cacheEntryForTesting(
        websiteDataStore: WKWebsiteDataStore,
        lastUsedAt: Date = Date(),
        isBusy: Bool = false) -> WKWebView
    {
        let key = ObjectIdentifier(websiteDataStore)
        if let existing = self.entries.removeValue(forKey: key) {
            existing.host.close()
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = websiteDataStore
        let (webView, host) = self.makeWebView(configuration: configuration)
        let entry = Entry(webView: webView, host: host, lastUsedAt: lastUsedAt, isBusy: isBusy)
        self.entries[key] = entry
        if isBusy {
            host.show()
        } else {
            host.hide()
        }
        return webView
    }

    /// Clear all cached entries (for test isolation).
    func clearAllForTesting() {
        self.evictAll()
    }

    func resetReusablePageStateForTesting(_ webView: WKWebView) async -> Bool {
        await self.resetReusablePageState(webView)
    }
    #endif

    func acquire(
        websiteDataStore: WKWebsiteDataStore,
        usageURL: URL,
        logger: ((String) -> Void)?,
        navigationTimeout: TimeInterval = 15,
        allowTimeoutRetry: Bool = true,
        preserveLoadedPageOnRelease: Bool = false) async throws -> OpenAIDashboardWebViewLease
    {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = websiteDataStore
        try ProviderNetworkProxy.configureWebKit(configuration)
        let deadline = Date().addingTimeInterval(max(navigationTimeout, 0.01))
        let key = ObjectIdentifier(websiteDataStore)
        let acquisition = Acquisition(key: key)
        let acquisitionID = ObjectIdentifier(acquisition)
        self.acquisitions[acquisitionID] = acquisition
        defer { self.acquisitions.removeValue(forKey: acquisitionID) }

        let log: (String) -> Void = { message in
            logger?("[webview] \(message)")
        }
        self.prune(now: Date())
        let isTemporary = self.entries[key]?.isBusy == true
        if isTemporary { log("Cached WebView busy; using a temporary WebView.") }
        var canRetry = allowTimeoutRetry

        while true {
            try acquisition.checkCancellation()
            let now = Date()
            let remainingTimeout = try OpenAIDashboardFetcher.requiredRemainingTimeout(until: deadline, now: now)
            let entry: Entry
            let canReuseLoadedPage: Bool
            if !isTemporary, let cached = self.entries[key] {
                entry = cached
                canReuseLoadedPage = entry.consumePreservedPageReuseIfAvailable(now: now)
            } else {
                let (webView, host) = self.makeWebView(configuration: configuration)
                entry = Entry(webView: webView, host: host, lastUsedAt: now, isBusy: true)
                canReuseLoadedPage = false
                if !isTemporary { self.entries[key] = entry }
            }
            acquisition.entry = entry
            entry.isBusy = true
            entry.lastUsedAt = now
            entry.deadline = deadline
            entry.deadlineTask = Task { @MainActor [weak self, weak entry] in
                try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                guard !Task.isCancelled, let entry else { return }
                entry.deadlineTask = nil
                log("OpenAI WebView deadline reached; terminating the page.")
                WebKitContentProcess.terminate(entry.webView)
                if let self {
                    self.evictEntry(entry, key: key)
                } else {
                    entry.close()
                }
            }
            entry.host.show()

            do {
                try await self.prepareWebView(
                    entry.webView,
                    usageURL: usageURL,
                    timeout: remainingTimeout,
                    canReuseLoadedPage: canReuseLoadedPage)
                try acquisition.checkCancellation()
                if !isTemporary, self.entries[key] !== entry { throw CancellationError() }
            } catch {
                let stillOwnsEntry = isTemporary || self.entries[key] === entry
                entry.finishDeadline()
                self.evictEntry(entry, key: key)
                try acquisition.checkCancellation()
                guard stillOwnsEntry else { throw CancellationError() }
                guard canRetry, Self.isPrepareTimeout(error) else {
                    Self.log.warning("OpenAI webview prepare failed")
                    throw ProviderNetworkProxy.connectionError(error, for: URLRequest(url: usageURL))
                }
                canRetry = false
                log("OpenAI WebView timed out during prepare; retrying once with a fresh WebView.")
                continue
            }

            return self.makeLease(
                entry: entry,
                key: key,
                isTemporary: isTemporary,
                preserveLoadedPageOnRelease: preserveLoadedPageOnRelease,
                log: log)
        }
    }

    private func makeLease(
        entry: Entry,
        key: ObjectIdentifier,
        isTemporary: Bool,
        preserveLoadedPageOnRelease: Bool,
        log: @escaping (String) -> Void) -> OpenAIDashboardWebViewLease
    {
        // A nil disposition marks a released lease, including after the cache has evicted it.
        var preservePage: Bool? = preserveLoadedPageOnRelease
        return OpenAIDashboardWebViewLease(
            webView: entry.webView,
            log: log,
            setPreserveLoadedPageOnRelease: { preserve in
                if preservePage != nil { preservePage = preserve }
            },
            release: { [weak self] in
                guard let preserve = preservePage else { return }
                preservePage = nil
                entry.finishDeadline()
                guard !isTemporary, let self, self.entries[key] === entry else {
                    entry.close()
                    return
                }
                guard preserve else {
                    self.evictEntry(entry, key: key)
                    return
                }
                entry.isBusy = false
                entry.lastUsedAt = Date()
                entry.preservedPageExpiresAt = entry.lastUsedAt.addingTimeInterval(self.preservedPageHandoffTimeout)
                entry.host.hide()
                self.scheduleNextIdlePrune()
            })
    }

    private func invalidateAcquisitions(for key: ObjectIdentifier? = nil) {
        for acquisition in self.acquisitions.values where key == nil || acquisition.key == key {
            acquisition.isInvalidated = true
            acquisition.entry?.close()
        }
    }

    func evict(websiteDataStore: WKWebsiteDataStore) {
        let key = ObjectIdentifier(websiteDataStore)
        self.invalidateAcquisitions(for: key)
        guard let entry = self.entries.removeValue(forKey: key) else { return }
        entry.close()
        Self.log.debug("OpenAI webview evicted")
        self.scheduleNextIdlePrune()
    }

    func evictAll() {
        self.invalidateAcquisitions()
        self.cancelIdlePrune()
        let existing = self.entries
        self.entries.removeAll()
        for (_, entry) in existing {
            entry.close()
        }
        if !existing.isEmpty {
            Self.log.debug("OpenAI webview evicted all")
        }
    }

    func evictIdle() {
        let idle = self.entries.filter { !$0.value.isBusy }
        guard !idle.isEmpty else { return }
        self.evictIdleEntries(idle)
        Self.log.debug("OpenAI idle webviews evicted", metadata: ["count": "\(idle.count)"])
    }

    private func evictIdleEntries(_ idle: [ObjectIdentifier: Entry]) {
        for (key, entry) in idle where self.entries[key] === entry {
            self.entries.removeValue(forKey: key)
            entry.close()
        }
        self.scheduleNextIdlePrune()
    }

    /// One timer covers both idle eviction and the shorter validated-page handoff.
    private func scheduleNextIdlePrune() {
        self.cancelIdlePrune()

        guard let nextExpiry = self.entries.values.lazy
            .filter({ !$0.isBusy })
            .map({ $0.idleExpiry(timeout: self.idleTimeout + 0.01) })
            .min()
        else { return }

        let generation = self.idlePruneGeneration
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.idlePruneGeneration == generation else { return }
                self.idlePruneWorkItem = nil
                self.prune(now: Date())
            }
        }
        self.idlePruneWorkItem = workItem
        let delay = max(0, nextExpiry.timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func cancelIdlePrune() {
        self.idlePruneGeneration &+= 1
        self.idlePruneWorkItem?.cancel()
        self.idlePruneWorkItem = nil
    }

    private func prune(now: Date) {
        let expired = self.entries.filter { _, entry in
            !entry.isBusy && entry.idleExpiry(timeout: self.idleTimeout) <= now
        }
        if !expired.isEmpty {
            self.evictIdleEntries(expired)
        } else if self.idlePruneWorkItem == nil, !self.entries.isEmpty {
            self.scheduleNextIdlePrune()
        }
    }

    private func makeWebView(configuration config: WKWebViewConfiguration) -> (WKWebView, OffscreenWebViewHost) {
        let userContentController = WKUserContentController()
        userContentController.addUserScript(WKUserScript(
            source: self.preferredLanguageScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false))
        userContentController.addUserScript(WKUserScript(
            source: openAISubscriptionCaptureScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false))
        config.userContentController = userContentController
        if #available(macOS 14.0, *) {
            config.preferences.inactiveSchedulingPolicy = .suspend
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        let host = OffscreenWebViewHost(webView: webView)
        #if DEBUG
        self.didCreateWebViewForTesting?(webView, host)
        #endif
        return (webView, host)
    }

    private func prepareWebView(
        _ webView: WKWebView,
        usageURL: URL,
        timeout: TimeInterval,
        canReuseLoadedPage: Bool) async throws
    {
        #if DEBUG
        if let prepareForTesting {
            try await prepareForTesting(webView, timeout, canReuseLoadedPage)
            return
        }
        if usageURL.absoluteString == "about:blank" {
            _ = webView.loadHTMLString("", baseURL: nil)
            return
        }
        #endif

        if canReuseLoadedPage,
           let currentURL = webView.url?.absoluteString,
           OpenAIDashboardFetcher.isUsageRoute(currentURL)
        {
            if await self.resetReusablePageState(webView) {
                return
            }

            Self.log.debug("OpenAI preserved page reset failed; reloading usage URL")
        }

        try Task.checkCancellation()
        let cancellationState = NavigationCancellationState()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let delegate = NavigationDelegate { result in
                    cont.resume(with: result)
                }
                webView.navigationDelegate = delegate
                webView.codexNavigationDelegate = delegate
                cancellationState.install(webView: webView, delegate: delegate)
                delegate.armTimeout(seconds: timeout)
                _ = webView.load(OpenAIDashboardFetcher.usageURLRequest(url: usageURL))
                if Task.isCancelled {
                    cancellationState.cancel()
                }
            }
        } onCancel: {
            Task { @MainActor in
                cancellationState.cancel()
            }
        }
    }

    private static func isPrepareTimeout(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut
    }

    private func resetReusablePageState(_ webView: WKWebView) async -> Bool {
        do {
            let any = try await webView.evaluateJavaScript(self.reusablePageResetScript)
            return (any as? Bool) ?? true
        } catch {
            return false
        }
    }
}

@MainActor
private final class OffscreenWebViewHost {
    private let window: NSWindow
    private weak var webView: WKWebView?
    private(set) var isClosed = false
    #if DEBUG
    private(set) var cleanupRequestCountForTesting = 0
    #endif

    init(webView: WKWebView) {
        // WebKit throttles timers/RAF aggressively when a WKWebView is not considered "visible".
        // The Codex usage page uses streaming SSR + client hydration; if RAF is throttled, the
        // dashboard never becomes part of the visible DOM and `document.body.innerText` stays tiny.
        //
        // Keep a transparent (mouse-ignoring) window technically "on-screen" while scraping, but
        // place it almost entirely off-screen so we never ghost-render dashboard UI over the desktop.
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 700)
        let frame = OpenAIDashboardFetcher.offscreenHostWindowFrame(for: visibleFrame)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        // Keep it effectively invisible, but non-zero alpha so WebKit treats it as "visible" and doesn't
        // stall hydration (we've observed a head-only HTML shell for minutes at alpha=0).
        window.alphaValue = OpenAIDashboardFetcher.offscreenHostAlphaValue()
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isExcludedFromWindowsMenu = true
        window.contentView = webView

        self.window = window
        self.webView = webView
    }

    func show() {
        OpenAIDashboardWebViewCache.log.debug("OpenAI webview show")
        self.window.alphaValue = OpenAIDashboardFetcher.offscreenHostAlphaValue()
        self.window.orderFrontRegardless()
    }

    func hide() {
        // Set alpha to 0 so WebKit recognizes the page as inactive and applies
        // its scheduling policy (throttle/suspend), reducing CPU when idle.
        OpenAIDashboardWebViewCache.log.debug("OpenAI webview hide")
        self.window.alphaValue = 0.0
        self.window.orderOut(nil)
    }

    func close() {
        guard !self.isClosed else { return }
        self.isClosed = true
        #if DEBUG
        self.cleanupRequestCountForTesting += 1
        #endif
        OpenAIDashboardWebViewCache.log.debug("OpenAI webview close")
        WebKitTeardown.scheduleCleanup(
            owner: self,
            window: self.window,
            webView: self.webView,
            closeWindow: { [window] in
                window.orderOut(nil)
                window.close()
            })
    }
}

#endif
