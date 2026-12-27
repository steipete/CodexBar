import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(JavaScriptCore)
@preconcurrency import JavaScriptCore
#endif

public struct ProviderPluginApprovalBinding: Codable, Equatable, Sendable {
    public let instanceID: ProviderInstanceID
    public let origins: [String]
    public let authMode: String
    public let authHeader: String?
    public let secretNames: [String]
    public let capabilities: [String]
    public let cookieDomains: [String]
    public let dashboardURL: String?

    public init(manifest: ProviderPluginManifest, settings: [String: String]) throws {
        var origins: Set<String> = []
        var authenticatedHTTPOrigins: Set<String> = []
        for endpoint in manifest.endpoints {
            switch endpoint {
            case let .fixed(origin):
                origins.insert(origin)
            case let .setting(key, policy):
                guard let rawValue = settings[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawValue.isEmpty
                else {
                    throw ProviderPluginError.endpointNotConfigured(plugin: manifest.id.rawValue, setting: key)
                }
                guard let url = URL(string: rawValue) else {
                    throw ProviderPluginError.invalidManifest(
                        "endpoint setting '\(key)' must contain a valid URL before approval")
                }
                let origin = try ProviderPluginOrigin.normalizedOrigin(of: url, policy: policy)
                origins.insert(origin)
                if policy == .httpsOrPrivateNetworkHTTP, origin.hasPrefix("http://") {
                    authenticatedHTTPOrigins.insert(origin)
                }
            }
        }
        if manifest.auth != nil,
           origins.contains(where: { $0.hasPrefix("http://") && !authenticatedHTTPOrigins.contains($0) })
        {
            throw ProviderPluginError.networkPolicy(
                "authenticated HTTP requires the private-network endpoint policy and typed approval")
        }

        self.instanceID = manifest.id
        self.origins = origins.sorted()
        self.authMode = manifest.auth?.type.rawValue ?? "none"
        self.authHeader = manifest.auth?.header
        self.secretNames = manifest.settings.filter { $0.kind == .secure }.map(\.key).sorted()
        self.capabilities = manifest.capabilities.map(\.rawValue).sorted()
        self.cookieDomains = manifest.cookieDomains.sorted()
        self.dashboardURL = try manifest.dashboardURL(settings: settings)?.absoluteString
    }

    public var typedConfirmationOrigins: [String] {
        let dashboardOrigin = self.dashboardURL.flatMap(URL.init(string:)).flatMap {
            try? ProviderPluginOrigin.normalizedOrigin(of: $0, policy: .httpsOrPrivateNetworkHTTP)
        }
        return Set(self.origins + [dashboardOrigin].compactMap(\.self))
            .filter(Self.requiresTypedConfirmation).sorted()
    }

    private static func requiresTypedConfirmation(_ origin: String) -> Bool {
        guard let host = URL(string: origin)?.host?.lowercased() else { return true }
        let normalizedHost = host.hasSuffix(".") ? String(host.dropLast()) : host
        return normalizedHost == "localhost" || normalizedHost.hasSuffix(".local")
            || self.isIPv4Literal(normalizedHost) || normalizedHost.contains(":")
    }

    private static func isIPv4Literal(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy(\.isNumber) && Int(part).map { (0...255).contains($0) } == true
        }
    }
}

public final class ProviderPluginApprovalStore: @unchecked Sendable {
    private struct Payload: Codable {
        var approvals: [String: ProviderPluginApprovalBinding]
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CodexBar/plugin-approvals.json")
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var cached: (data: Data, payload: Payload)?

    public init(fileURL: URL = ProviderPluginApprovalStore.defaultURL) {
        self.fileURL = fileURL
    }

    public func isApproved(_ binding: ProviderPluginApprovalBinding) -> Bool {
        self.lock.withLock { self.load()[binding.instanceID.rawValue] == binding }
    }

    public func record(_ binding: ProviderPluginApprovalBinding) throws {
        try self.lock.withLock {
            var approvals = self.load()
            approvals[binding.instanceID.rawValue] = binding
            try self.save(approvals)
        }
    }

    public func remove(instanceID: ProviderInstanceID) throws {
        try self.lock.withLock {
            var approvals = self.load()
            approvals[instanceID.rawValue] = nil
            try self.save(approvals)
        }
    }

    #if DEBUG
    private var decodeCount = 0
    var decodeCountForTesting: Int {
        self.lock.withLock { self.decodeCount }
    }
    #endif

    private func load() -> [String: ProviderPluginApprovalBinding] {
        // Revocations can come from another process. Always read the file and compare exact bytes.
        guard let data = try? Data(contentsOf: self.fileURL) else {
            self.cached = nil
            return [:]
        }
        if let cached, cached.data == data { return cached.payload.approvals }
        self.cached = nil
        #if DEBUG
        self.decodeCount += 1
        #endif
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return [:] }
        if data.count <= 1024 * 1024 { self.cached = (data, payload) }
        return payload.approvals
    }

    private func save(_ approvals: [String: ProviderPluginApprovalBinding]) throws {
        let directory = self.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Payload(approvals: approvals))
        try data.write(to: self.fileURL, options: .atomic)
    }
}

public struct UserProviderPlugin: @unchecked Sendable {
    public static let maximumSourceBytes = 1024 * 1024

    public let fileURL: URL
    public let sourceHash: String
    public let transpiledCacheURL: URL?
    public let transpileCacheHit: Bool
    public let runtime: ProviderPluginRuntime
    /// Override names that another plugin of the same discovery reads too. For example, `acme` with `USAGE_API_KEY`
    /// and `acme-usage` with `API_KEY` both read `CODEXBAR_PLUGIN_ACME_USAGE_API_KEY`, so neither receives its value.
    var sharedEnvironmentKeys: Set<String> = []

    public var manifest: ProviderPluginManifest {
        self.runtime.manifest
    }

    public func approvalBinding(settings: [String: String]) throws -> ProviderPluginApprovalBinding {
        try ProviderPluginApprovalBinding(manifest: self.manifest, settings: settings)
    }

    public func approvedDashboardURL(
        settings: [String: String], approvalStore: ProviderPluginApprovalStore) -> URL?
    {
        guard let binding = try? self.approvalBinding(settings: settings),
              approvalStore.isApproved(binding), let raw = binding.dashboardURL else { return nil }
        return URL(string: raw)
    }

    public func fetchUsage(
        settings: [String: String],
        secrets: [String: String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        approvalStore: ProviderPluginApprovalStore,
        now: Date = Date(),
        sourceMode: ProviderSourceMode = .auto,
        cookieSource: ProviderCookieSource = .auto,
        cookieResolver: ProviderPluginRuntime.CookieResolver? = nil,
        instanceCookieResolver: ProviderPluginRuntime.InstanceCookieResolver? = nil,
        browserDetection: BrowserDetection? = nil) async throws -> UsageSnapshot
    {
        let binding = try self.approvalBinding(settings: settings)
        guard approvalStore.isApproved(binding) else {
            throw UserProviderPluginError.approvalRequired(binding)
        }
        let resolvedSecrets = try self.applyingEnvironmentOverrides(secrets: secrets, environment: environment)
        return try await ProviderFetchDelayedRetry.run {
            let cookies = sourceMode.usesWeb && cookieSource == .auto
                ? browserDetection.map { UserProviderPluginCookieBroker.resolvers(browserDetection: $0) }
                : nil
            return try await self.runtime.fetchUsage(
                settings: settings,
                secrets: resolvedSecrets,
                now: now,
                sourceMode: sourceMode,
                cookieSource: cookieSource,
                cookieInvalidator: cookies?.invalidate,
                cookieSessionResolver: cookies?.session,
                cookieSessionInvalidator: cookies?.invalidateSession,
                cookieResolver: cookieResolver,
                instanceCookieResolver: instanceCookieResolver ?? cookies?.header)
        }
    }

    public static func environmentKey(instanceID: ProviderInstanceID, settingKey: String) -> String {
        let id = instanceID.rawValue.uppercased().replacingOccurrences(of: "-", with: "_")
        let key = settingKey.uppercased().map { character in
            character.isASCII && (character.isLetter || character.isNumber) ? character : "_"
        }
        return "CODEXBAR_PLUGIN_\(id)_\(String(key))"
    }

    var environmentKeys: Set<String> {
        Set(self.manifest.settings.filter { $0.kind == .secure }.map { setting in
            Self.environmentKey(instanceID: self.manifest.id, settingKey: setting.key)
        })
    }

    private func applyingEnvironmentOverrides(
        secrets: [String: String],
        environment: [String: String]) throws -> [String: String]
    {
        var resolved = secrets
        for setting in self.manifest.settings where setting.kind == .secure {
            let key = Self.environmentKey(instanceID: self.manifest.id, settingKey: setting.key)
            guard let value = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
            else { continue }
            if !self.sharedEnvironmentKeys.contains(key) {
                resolved[setting.key] = value
            } else if secrets[setting.key]?.isEmpty ?? true {
                throw ProviderPluginError.secretAccess(
                    "more than one plugin reads \(key); save the secret '\(setting.key)' for each plugin instead")
            }
        }
        return resolved
    }
}

public enum UserProviderPluginError: LocalizedError, Sendable, Equatable {
    case approvalRequired(ProviderPluginApprovalBinding)

    public var errorDescription: String? {
        switch self {
        case let .approvalRequired(binding):
            "Provider plugin '\(binding.instanceID.rawValue)' needs approval before network access"
        }
    }
}

public struct UserProviderPluginLoadResult: Sendable {
    public let fileURL: URL
    public let plugin: UserProviderPlugin?
    public let error: String?

    public var instanceID: ProviderInstanceID? {
        self.plugin?.manifest.id
    }
}

public final class UserProviderPluginLoader: @unchecked Sendable {
    public static let sucraseVersion = "3.35.1"

    public static var defaultProvidersDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/codexbar/providers", isDirectory: true)
    }

    public static var defaultCacheDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/CodexBar/plugins", isDirectory: true)
    }

    private let providersDirectory: URL
    private let cacheDirectory: URL
    private let transport: any ProviderHTTPTransport
    private let resourceBundle: Bundle?
    private let storageDirectory: URL?

    public convenience init(
        providersDirectory: URL = UserProviderPluginLoader.defaultProvidersDirectory,
        cacheDirectory: URL = UserProviderPluginLoader.defaultCacheDirectory,
        transport: (any ProviderHTTPTransport)? = nil,
        storageDirectory: URL? = nil)
    {
        self.init(
            providersDirectory: providersDirectory,
            cacheDirectory: cacheDirectory,
            transport: transport,
            resourceBundle: CodexBarCoreResources.bundle,
            storageDirectory: storageDirectory)
    }

    init(
        providersDirectory: URL,
        cacheDirectory: URL,
        transport: (any ProviderHTTPTransport)?,
        resourceBundle: Bundle?,
        storageDirectory: URL? = nil)
    {
        self.providersDirectory = providersDirectory
        self.cacheDirectory = cacheDirectory
        self.transport = transport ?? UserProviderPluginHTTPClient(
            maximumResponseBytes: UserProviderPlugin.maximumSourceBytes)
        self.resourceBundle = resourceBundle
        self.storageDirectory = storageDirectory
    }

    public func discover() -> [UserProviderPluginLoadResult] {
        let urls: [URL]
        do {
            try FileManager.default.createDirectory(at: self.providersDirectory, withIntermediateDirectories: true)
            urls = try FileManager.default.contentsOfDirectory(
                at: self.providersDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles])
                .filter { ["js", "ts"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        } catch {
            return [UserProviderPluginLoadResult(
                fileURL: self.providersDirectory,
                plugin: nil,
                error: "Could not scan plugins directory: \(error.localizedDescription)")]
        }

        // Provider-specific by design: hetzner was a valid user-plugin ID before this provider shipped.
        let upgradePreservedIDs: Set<ProviderInstanceID> = [UsageProvider.hetzner.instanceID]
        var seen = Set(UsageProvider.allCases.map(\.instanceID)).subtracting(upgradePreservedIDs)
        let results = urls.map { url in
            do {
                let plugin = try self.load(fileURL: url)
                guard seen.insert(plugin.manifest.id).inserted else {
                    throw ProviderPluginError.invalidManifest(
                        "provider id '\(plugin.manifest.id.rawValue)' collides with another provider")
                }
                return UserProviderPluginLoadResult(fileURL: url, plugin: plugin, error: nil)
            } catch {
                return UserProviderPluginLoadResult(fileURL: url, plugin: nil, error: error.localizedDescription)
            }
        }
        let readers = results.compactMap(\.plugin).flatMap(\.environmentKeys)
            .reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return results.map { result in
            guard var plugin = result.plugin else { return result }
            plugin.sharedEnvironmentKeys = plugin.environmentKeys.filter { readers[$0, default: 0] > 1 }
            return UserProviderPluginLoadResult(fileURL: result.fileURL, plugin: plugin, error: nil)
        }
    }

    public func load(fileURL: URL) throws -> UserProviderPlugin {
        guard ["js", "ts"].contains(fileURL.pathExtension.lowercased()) else {
            throw ProviderPluginError.load("plugin must use a .js or .ts extension")
        }
        let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw ProviderPluginError.load("plugin path is not a regular file")
        }
        guard let size = values.fileSize, size <= UserProviderPlugin.maximumSourceBytes else {
            throw ProviderPluginError.load("plugin exceeds the 1 MiB source limit")
        }
        let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        guard data.count <= UserProviderPlugin.maximumSourceBytes else {
            throw ProviderPluginError.load("plugin exceeds the 1 MiB source limit")
        }
        guard let source = String(data: data, encoding: .utf8) else {
            throw ProviderPluginError.load("plugin source is not valid UTF-8")
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let output: (source: String, cacheURL: URL?, cacheHit: Bool) = if fileURL.pathExtension.lowercased() == "ts" {
            try self.transpile(source: source, hash: hash, sourceFileURL: fileURL)
        } else {
            (source, nil, false)
        }
        let runtime = try ProviderPluginRuntime(
            source: output.source,
            resourceBundle: self.resourceBundle,
            transport: self.transport,
            responseSizeLimit: UserProviderPlugin.maximumSourceBytes,
            enforcesUserResponsePolicy: true,
            allowsDynamicID: true,
            storageDirectory: self.storageDirectory)
        return UserProviderPlugin(
            fileURL: fileURL,
            sourceHash: hash,
            transpiledCacheURL: output.cacheURL,
            transpileCacheHit: output.cacheHit,
            runtime: runtime)
    }

    public func install(fileURL: URL) throws -> UserProviderPlugin {
        let validated = try self.load(fileURL: fileURL)
        guard validated.manifest.id.firstPartyProvider == nil,
              UserProviderPluginRegistry.plugin(for: validated.manifest.id) == nil
        else {
            throw ProviderPluginError.invalidManifest(
                "provider id '\(validated.manifest.id.rawValue)' collides with another provider")
        }
        try FileManager.default.createDirectory(at: self.providersDirectory, withIntermediateDirectories: true)
        let destination = self.providersDirectory.appendingPathComponent(fileURL.lastPathComponent)
        guard destination.standardizedFileURL != fileURL.standardizedFileURL else { return validated }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw ProviderPluginError.load("a plugin named '\(destination.lastPathComponent)' is already installed")
        }
        try FileManager.default.copyItem(at: fileURL, to: destination)
        return try self.load(fileURL: destination)
    }

    private func transpile(
        source: String,
        hash: String,
        sourceFileURL: URL) throws -> (String, URL?, Bool)
    {
        try FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
        let sourceName = sourceFileURL.deletingPathExtension().lastPathComponent
        let cacheURL = self.cacheDirectory
            .appendingPathComponent("\(sourceName)-\(hash)-sucrase-\(Self.sucraseVersion).js")
        if let cached = try? String(contentsOf: cacheURL, encoding: .utf8) {
            return (cached, cacheURL, true)
        }
        guard let resourceBundle = self.resourceBundle else {
            throw ProviderPluginError.load(CodexBarCoreResources.missingBundleMessage)
        }
        guard let resourceURL = resourceBundle.url(
            forResource: "sucrase-\(Self.sucraseVersion).min",
            withExtension: "js")
        else {
            throw ProviderPluginError.load("bundled Sucrase \(Self.sucraseVersion) resource was not found")
        }
        let sucraseSource = try String(contentsOf: resourceURL, encoding: .utf8)
        let output = switch ProviderPluginRuntime.resolveEngineKind(.automatic) {
        case .automatic:
            preconditionFailure("automatic plugin engine selection must be resolved")
        case .javaScriptCore:
            try Self.transpileTypeScriptWithJavaScriptCore(source: source, sucraseSource: sucraseSource)
        case .quickJS:
            try QuickJSProviderPluginEngine.transpileTypeScript(source: source, sucraseSource: sucraseSource)
        }
        try Data(output.utf8).write(to: cacheURL, options: .atomic)
        // Runtimes own their source strings; no running fetch reopens these cache files.
        try? Self.removeCachedRevisions(sourceFileURL: sourceFileURL, directory: self.cacheDirectory, keeping: cacheURL)
        return (output, cacheURL, false)
    }

    static func removeCachedRevisions(sourceFileURL: URL, directory: URL, keeping current: URL? = nil) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let name = NSRegularExpression.escapedPattern(for: sourceFileURL.deletingPathExtension().lastPathComponent)
        let pattern = "^" + name + #"-[a-f0-9]{64}-sucrase-[0-9.]+\.js$"#
        let artifacts = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        for artifact in artifacts where artifact.lastPathComponent != current?.lastPathComponent &&
            artifact.lastPathComponent.range(of: pattern, options: .regularExpression) != nil
        {
            if try artifact.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                try FileManager.default.removeItem(at: artifact)
            }
        }
    }

    private static func transpileTypeScriptWithJavaScriptCore(
        source: String,
        sucraseSource: String) throws -> String
    {
        #if canImport(JavaScriptCore)
        guard let context = JSContext() else {
            throw ProviderPluginError.load("JavaScriptCore could not create a TypeScript transpiler context")
        }
        context.exception = nil
        _ = context.evaluateScript(sucraseSource)
        if let exception = context.exception {
            throw ProviderPluginError.load("Sucrase failed to initialize: \(exception.toString() ?? "unknown error")")
        }
        context.setObject(source, forKeyedSubscript: "__codexbarTypeScriptSource" as NSString)
        context.exception = nil
        let result = context.evaluateScript(
            "sucrase.transform(__codexbarTypeScriptSource, {transforms:['typescript']}).code")
        if let exception = context.exception {
            throw ProviderPluginError
                .load("TypeScript transpilation failed: \(exception.toString() ?? "unknown error")")
        }
        guard let output = result?.toString(), !output.isEmpty else {
            throw ProviderPluginError.load("TypeScript transpilation returned no output")
        }
        return output
        #else
        throw ProviderPluginError.load("JavaScriptCore is unavailable on this platform")
        #endif
    }
}

public enum UserProviderPluginRegistry {
    final class Store: @unchecked Sendable {
        fileprivate var results: [UserProviderPluginLoadResult] = []
        fileprivate var byID: [ProviderInstanceID: UserProviderPlugin] = [:]
    }

    private static let lock = NSLock()
    #if DEBUG
    @TaskLocal static var store = Store()
    #else
    private static let store = Store()
    #endif

    @discardableResult
    public static func refresh(loader: UserProviderPluginLoader = UserProviderPluginLoader())
        -> [UserProviderPluginLoadResult]
    {
        let results = loader.discover()
        self.lock.withLock {
            self.store.results = results
            self.store.byID = Dictionary(uniqueKeysWithValues: results.compactMap { result in
                result.plugin.map { ($0.manifest.id, $0) }
            })
        }
        return results
    }

    public static var allResults: [UserProviderPluginLoadResult] {
        self.lock.withLock { self.store.results }
    }

    public static var all: [UserProviderPlugin] {
        self.lock.withLock { self.store.results.compactMap(\.plugin) }
    }

    public static func plugin(for instanceID: ProviderInstanceID) -> UserProviderPlugin? {
        self.lock.withLock { self.store.byID[instanceID] }
    }
}

public enum UserProviderPluginManager {
    public static func delete(
        _ plugin: UserProviderPlugin,
        approvalStore: ProviderPluginApprovalStore,
        config: inout CodexBarConfig,
        historyDirectory: URL? = nil) throws
    {
        try plugin.runtime.removePersistentStorage()
        if FileManager.default.fileExists(atPath: plugin.fileURL.path) {
            try FileManager.default.removeItem(at: plugin.fileURL)
        }
        let directory = plugin.transpiledCacheURL?.deletingLastPathComponent()
            ?? UserProviderPluginLoader.defaultCacheDirectory
        try UserProviderPluginLoader.removeCachedRevisions(sourceFileURL: plugin.fileURL, directory: directory)
        try approvalStore.remove(instanceID: plugin.manifest.id)
        config.removeProviderConfig(for: plugin.manifest.id)
        if let historyDirectory {
            let historyURL = historyDirectory.appendingPathComponent("\(plugin.manifest.id.rawValue).json")
            if FileManager.default.fileExists(atPath: historyURL.path) {
                try FileManager.default.removeItem(at: historyURL)
            }
        }
    }
}

final class UserProviderPluginHTTPClient: ProviderHTTPTransport, Sendable {
    private typealias Continuation = CheckedContinuation<(Data, URLResponse), Error>

    private final class RequestState: @unchecked Sendable {
        let maximumResponseBytes: Int
        var data = Data()
        var response: URLResponse?
        var task: URLSessionDataTask?
        var continuation: Continuation?
        var finished = false

        init(maximumResponseBytes: Int) {
            self.maximumResponseBytes = maximumResponseBytes
        }
    }

    private final class Requests: @unchecked Sendable {
        let lock = NSLock()
        var states: [ObjectIdentifier: RequestState] = [:]
    }

    private static let requests = Requests()
    /// The delegate owns no plugin/client state. Only active tasks retain their request state.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration, delegate: Delegate(), delegateQueue: nil)
    }()

    static var activeRequestCount: Int {
        self.requests.lock.withLock { self.requests.states.count }
    }

    private let maximumResponseBytes: Int

    init(maximumResponseBytes: Int) {
        self.maximumResponseBytes = maximumResponseBytes
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let session = try ProviderNetworkProxy.session(for: request, copying: Self.session)
        defer { if session !== Self.session { session.finishTasksAndInvalidate() } }
        let state = RequestState(maximumResponseBytes: self.maximumResponseBytes)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let pending = Self.requests.lock.withLock {
                    guard !state.finished else { return false }
                    state.continuation = continuation
                    return true
                }
                guard pending else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                DispatchQueue.global().async {
                    guard Self.requests.lock.withLock({ !state.finished }) else { return }
                    let task = session.dataTask(with: request)
                    let registered = Self.requests.lock.withLock {
                        guard !state.finished else { return false }
                        state.task = task
                        Self.requests.states[ObjectIdentifier(task)] = state
                        return true
                    }
                    if registered { task.resume() } else { task.cancel() }
                }
            }
        } onCancel: {
            Self.finish(state, error: CancellationError(), cancelTask: true)
        }
    }

    private static func state(for task: URLSessionTask) -> RequestState? {
        self.requests.lock.withLock { self.requests.states[ObjectIdentifier(task)] }
    }

    private static func finish(_ state: RequestState, error: Error?, cancelTask: Bool = false) {
        let completion = self.requests.lock.withLock { () -> (
            Continuation?, Result<(Data, URLResponse), Error>, URLSessionDataTask?)? in
            guard !state.finished else { return nil }
            state.finished = true
            let task = state.task
            if let task { self.requests.states.removeValue(forKey: ObjectIdentifier(task)) }
            let result: Result<(Data, URLResponse), Error> = if let error {
                .failure(error)
            } else if let response = state.response {
                .success((state.data, response))
            } else {
                .failure(URLError(.badServerResponse))
            }
            defer {
                state.task = nil
                state.continuation = nil
                state.data = Data()
                state.response = nil
            }
            return (state.continuation, result, task)
        }
        guard let (continuation, result, task) = completion else { return }
        continuation?.resume(with: result)
        // URLSession cancellation can block; release state and the caller before requesting it.
        if cancelTask, let task { DispatchQueue.global().async { task.cancel() } }
    }

    final class Delegate: NSObject, URLSessionDataDelegate, Sendable {
        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest _: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void)
        {
            completionHandler(nil)
        }

        func urlSession(
            _: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void)
        {
            UserProviderPluginHTTPClient.requests.lock.withLock {
                UserProviderPluginHTTPClient.requests.states[ObjectIdentifier(dataTask)]?.response = response
            }
            completionHandler(.allow)
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let exceeded = UserProviderPluginHTTPClient.requests.lock.withLock { () -> RequestState? in
                guard let state = UserProviderPluginHTTPClient.requests.states[ObjectIdentifier(dataTask)] else {
                    return nil
                }
                guard state.data.count + data.count <= state.maximumResponseBytes else { return state }
                state.data.append(data)
                return nil
            }
            if let exceeded {
                UserProviderPluginHTTPClient.finish(
                    exceeded,
                    error: ProviderPluginError.http("response exceeded the 1048576-byte limit"),
                    cancelTask: true)
            }
        }

        func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let state = UserProviderPluginHTTPClient.state(for: task) else { return }
            let failure = error.map { error in
                task.originalRequest.map { ProviderNetworkProxy.connectionError(error, for: $0) } ?? error
            }
            UserProviderPluginHTTPClient.finish(state, error: failure)
        }

        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void)
        {
            #if canImport(Darwin)
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil)
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
            #else
            _ = challenge
            completionHandler(.performDefaultHandling, nil)
            #endif
        }
    }
}
