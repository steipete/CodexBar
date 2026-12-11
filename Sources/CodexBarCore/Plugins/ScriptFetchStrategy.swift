import Foundation

public enum ProviderPluginPrototype {
    public static let environmentKey = "CODEXBAR_JS_PROVIDERS"

    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[self.environmentKey] == "1"
    }
}

public final class ScriptFetchStrategy: ProviderFetchStrategy, @unchecked Sendable {
    public typealias CookieImport = @Sendable (ProviderFetchContext, String, Int) throws
        -> [(header: String, source: String)]?
    public typealias SecretResolver = @Sendable ([String: String]) -> String?
    public struct Values: Sendable {
        public let settings: [String: String]
        public let secrets: [String: String]

        public init(settings: [String: String] = [:], secrets: [String: String] = [:]) {
            self.settings = settings
            self.secrets = secrets
        }
    }

    public typealias ValuesResolver = @Sendable (ProviderFetchContext) -> Values?
    public typealias ContextValidator = @Sendable (ProviderFetchContext) throws -> Void
    public typealias EnabledResolver = @Sendable ([String: String]) -> Bool
    public typealias CookieSettingsResolver = @Sendable (ProviderFetchContext)
        -> ProviderSettingsSnapshot.CookieProviderSettings

    public let id: String
    public let kind: ProviderFetchKind

    private let cookieImport: CookieImport?
    private let cookieSettings: CookieSettingsResolver?
    private let provider: UsageProvider
    private let bundledPlugin: String
    private let sourceLabel: String
    private let secretKey: String?
    let resolveValues: ValuesResolver
    private let validateContext: ContextValidator
    private let isEnabled: EnabledResolver
    private let transport: any ProviderHTTPTransport
    let timeout: TimeInterval
    private let legacyCookieCacheDomain: String?
    private let lock = NSLock()
    private(set) var runtime: ProviderPluginRuntime?
    private var runtimeInUse = false

    public init(
        id: String,
        provider: UsageProvider,
        bundledPlugin: String,
        secretKey: String,
        sourceLabel: String = "js",
        kind: ProviderFetchKind = .apiToken,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        timeout: TimeInterval = ProviderPluginRuntime.defaultTimeout,
        validateContext: @escaping ContextValidator = { _ in },
        resolveSecret: @escaping SecretResolver,
        isEnabled: @escaping EnabledResolver = { ProviderPluginPrototype.isEnabled(environment: $0) })
    {
        self.id = id
        self.provider = provider
        self.bundledPlugin = bundledPlugin
        self.sourceLabel = sourceLabel
        self.kind = kind
        self.secretKey = secretKey
        self.cookieImport = nil
        self.cookieSettings = nil
        self.transport = transport
        self.timeout = timeout
        self.legacyCookieCacheDomain = nil
        self.validateContext = validateContext
        self.resolveValues = { context in
            guard let secret = resolveSecret(context.env) else { return nil }
            return Values(secrets: [secretKey: secret])
        }
        self.isEnabled = isEnabled
    }

    public init(
        id: String,
        provider: UsageProvider,
        bundledPlugin: String,
        secretKey: String? = nil,
        sourceLabel: String = "js",
        kind: ProviderFetchKind = .apiToken,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        timeout: TimeInterval = ProviderPluginRuntime.defaultTimeout,
        legacyCookieCacheDomain: String? = nil,
        validateContext: @escaping ContextValidator = { _ in },
        cookieImport: CookieImport? = nil,
        cookieSettings: CookieSettingsResolver? = nil,
        resolveValues: @escaping ValuesResolver,
        isEnabled: @escaping EnabledResolver = { ProviderPluginPrototype.isEnabled(environment: $0) })
    {
        self.id = id
        self.provider = provider
        self.bundledPlugin = bundledPlugin
        self.sourceLabel = sourceLabel
        self.kind = kind
        self.secretKey = secretKey
        self.transport = transport
        self.timeout = timeout
        self.legacyCookieCacheDomain = legacyCookieCacheDomain
        self.validateContext = validateContext
        self.cookieImport = cookieImport
        self.cookieSettings = cookieSettings
        self.resolveValues = resolveValues
        self.isEnabled = isEnabled
    }

    public func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        guard self.isEnabled(context.env), let values = self.resolveValues(context) else { return false }
        guard let secretKey else { return true }
        return values.secrets[secretKey]?.isEmpty == false
    }

    public func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard self.isEnabled(context.env) else {
            throw ProviderPluginError.load("JavaScript provider prototype is disabled")
        }
        try self.validateContext(context)
        guard let values = self.resolveValues(context) else {
            throw ProviderPluginError.secretAccess("required provider secret is unavailable")
        }
        if let secretKey, values.secrets[secretKey]?.isEmpty != false {
            throw ProviderPluginError.secretAccess("required provider secret is unavailable")
        }
        let runtime = try self.acquireRuntime()
        defer { self.releaseRuntime(runtime) }
        guard runtime.manifest.id == self.provider.instanceID else {
            throw ProviderPluginError.invalidManifest(
                "bundled plugin id '\(runtime.manifest.id.rawValue)' does not match '\(self.provider.rawValue)'")
        }
        let importer: ProviderPluginCookieBroker.BatchImporter? = if let importCookies = self.cookieImport {
            { domain, batch in try importCookies(context, domain, batch) }
        } else {
            nil
        }
        let cookies = ProviderPluginCookieBroker(
            provider: self.provider,
            domains: runtime.manifest.cookieDomains,
            context: context,
            importer: importer,
            policy: runtime.manifest.cookiePolicy,
            legacyUnscopedCacheDomain: self.legacyCookieCacheDomain,
            settingsOverride: self.cookieSettings?(context))
        let result = try await runtime.fetchResult(
            cookies: cookies, settings: values.settings, secrets: values.secrets, sourceMode: context.sourceMode)
        try Task.checkCancellation()
        if runtime.manifest.cookiePolicy?.cache == .nonpersistent {
            CookieHeaderCache.markNonpersistentRefreshValidated(provider: self.provider)
        }
        let saved = result.persist.isEmpty ? ProviderSettingsSaveOutcome.unchanged
            : await context.settingsWriter?(self.provider, result.persist) ?? .failed
        try Task.checkCancellation()
        return self.makeResult(
            usage: result.usage, sourceLabel: result.sourceLabel ?? self.sourceLabel, diagnostic: saved.diagnostic)
    }

    public func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }

    /// Prepare the idle cached runtime with a controlled clock/engine for strategy deadline tests.
    func prepareRuntime(
        contextOptions: ProviderPluginContextOptions,
        engine: ProviderPluginEngineKind) throws
    {
        self.lock.lock()
        defer { self.lock.unlock() }
        precondition(!self.runtimeInUse)
        self.runtime = try ProviderPluginRuntime(
            bundledPlugin: self.bundledPlugin,
            transport: self.transport,
            timeout: self.timeout,
            contextOptions: contextOptions,
            engine: engine)
    }

    private func acquireRuntime() throws -> ProviderPluginRuntime {
        self.lock.lock()
        defer { self.lock.unlock() }
        if let runtime = self.runtime, !self.runtimeInUse {
            self.runtimeInUse = true
            return runtime
        }
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: self.bundledPlugin,
            transport: self.transport,
            timeout: self.timeout)
        // Overlapping accounts need independent workers and fetch deadlines.
        if !self.runtimeInUse {
            self.runtime = runtime
            self.runtimeInUse = true
        }
        return runtime
    }

    private func releaseRuntime(_ runtime: ProviderPluginRuntime) {
        self.lock.withLock {
            if self.runtime === runtime { self.runtimeInUse = false }
        }
    }
}
