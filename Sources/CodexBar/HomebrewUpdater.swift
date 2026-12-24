import AppKit
import CFNetwork
import CodexBarCore
import Foundation
import Sparkle

enum HomebrewCask: String, Sendable {
    case official = "homebrew/cask"
    case tap = "steipete/tap"

    static func installed(prefix: URL?) throws -> Self {
        guard let prefix else { throw HomebrewUpdateError.brewNotFound }
        let receipt = prefix.appendingPathComponent("Caskroom/codexbar/.metadata/INSTALL_RECEIPT.json")
        guard let data = try? Data(contentsOf: receipt),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let source = json["source"] as? [String: Any],
              let tap = source["tap"] as? String,
              let cask = Self(rawValue: tap) else { throw HomebrewUpdateError.invalidCaskResponse }
        return cask
    }

    var qualifiedName: String {
        "\(self.rawValue)/codexbar"
    }

    var sourceURL: URL {
        let path = switch self {
        case .official: "Homebrew/homebrew-cask/master/Casks/c/codexbar.rb"
        case .tap: "steipete/homebrew-tap/main/Casks/codexbar.rb"
        }
        return URL(string: "https://raw.githubusercontent.com/\(path)")!
    }
}

enum HomebrewCaskVersion {
    static func parse(caskSource: String) -> String? {
        guard let match = caskSource.firstMatch(of: /(?m)^\h*version \h*"([^"\r\n]*)"/) else { return nil }
        let version = match.1.trimmingCharacters(in: .whitespaces)
        return version.isEmpty ? nil : version
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        SUStandardVersionComparator.default.compareVersion(
            self.comparableVersion(candidate), toVersion: self.comparableVersion(installed)) == .orderedDescending
    }

    private static func comparableVersion(_ version: String) -> String {
        // Sparkle ignores everything after a hyphen; CodexBar also ships semver-style prerelease tags.
        version.replacingOccurrences(of: "-(?=alpha|beta|rc|pre|dev)", with: "", options: .regularExpression)
    }
}

enum HomebrewUpdateError: LocalizedError, Equatable {
    case invalidCaskResponse
    case brewNotFound
    case versionUnchanged(String)
    case recoveryFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidCaskResponse:
            "Could not read the Homebrew install receipt or latest cask version."
        case .brewNotFound:
            "Could not find a unique Homebrew installation managing this app."
        case let .recoveryFailed(details):
            details
        case let .versionUnchanged(version):
            "Homebrew finished, but CodexBar is still version \(version). The requested update was not installed."
        }
    }
}

/// Keeps cask receipts and bundle installation owned by Homebrew.
@MainActor
@Observable
final class HomebrewUpdaterController: UpdaterProviding {
    enum CheckSource {
        case manual
        case automatic
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case installing
        case failed(String)
    }

    struct Dependencies {
        var installedVersion: () -> String
        var fetchCaskSource: @Sendable () async throws -> String
        var runUpgrade: @Sendable (_ targetVersion: String) async throws -> Void
        var relaunch: @MainActor () -> Void
        var cask: @Sendable () throws -> HomebrewCask
    }

    private static let checkInterval: Duration = .seconds(24 * 60 * 60)
    private static let log = CodexBarLog.logger(LogCategories.app)

    let isAvailable = false
    let updateStatus = UpdateStatus()
    var automaticallyDownloadsUpdates = false
    private(set) var phase: Phase = .idle

    var manualUpdateCommand: String? {
        try? "brew upgrade --cask \(self.dependencies.cask().qualifiedName)"
    }

    var unavailableReason: String? {
        L("Managed by Homebrew")
    }

    var automaticallyChecksForUpdates: Bool {
        didSet {
            guard oldValue != self.automaticallyChecksForUpdates else { return }
            if !self.automaticallyChecksForUpdates {
                self.notifier?.update(availableVersion: nil, notify: false)
            }
            self.rescheduleChecks()
        }
    }

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private let notifier: HomebrewUpdateNotifier?
    @ObservationIgnored private var scheduledChecks: Task<Void, Never>?
    @ObservationIgnored private var activeCheck: Task<Void, Never>?

    init(
        savedAutoCheck: Bool,
        dependencies: Dependencies = .live,
        notifier: HomebrewUpdateNotifier? = nil,
        startScheduledChecks: Bool = true)
    {
        self.automaticallyChecksForUpdates = savedAutoCheck
        self.dependencies = dependencies
        self.notifier = notifier
        if !savedAutoCheck {
            self.notifier?.update(availableVersion: nil, notify: false)
        }
        if startScheduledChecks {
            self.rescheduleChecks()
        }
    }

    deinit {
        self.scheduledChecks?.cancel()
        self.activeCheck?.cancel()
    }

    func checkForUpdates(_: Any?) {
        self.startCheck(source: .manual)
    }

    private func startCheck(source: CheckSource) {
        guard self.activeCheck == nil, self.phase != .installing else { return }
        self.activeCheck = Task { [weak self] in
            await self?.performCheck(source: source)
            self?.activeCheck = nil
        }
    }

    func installUpdate() {
        guard self.phase != .installing else { return }
        Task { [weak self] in
            await self?.performInstall()
        }
    }

    func performCheck(source: CheckSource = .manual) async {
        guard source == .manual || self.automaticallyChecksForUpdates,
              self.phase != .installing, self.phase != .checking else { return }
        self.phase = .checking
        do {
            let caskSource = try await self.dependencies.fetchCaskSource()
            guard let latest = HomebrewCaskVersion.parse(caskSource: caskSource) else {
                throw HomebrewUpdateError.invalidCaskResponse
            }
            let newer = HomebrewCaskVersion.isNewer(latest, than: self.dependencies.installedVersion())
            self.updateStatus.availableVersion = newer ? latest : nil
            self.phase = newer ? .available(latest) : .upToDate
            self.notifier?.update(
                availableVersion: self.updateStatus.availableVersion,
                notify: source == .automatic && self.automaticallyChecksForUpdates)
        } catch {
            Self.log.warning("Homebrew update check failed", metadata: ["error": error.localizedDescription])
            self.phase = .failed(error.localizedDescription)
        }
    }

    func performInstall() async {
        guard self.phase != .installing, self.phase != .checking,
              let targetVersion = self.updateStatus.availableVersion else { return }
        let startingVersion = self.dependencies.installedVersion()
        self.phase = .installing
        self.updateStatus.isInstalling = true
        self.notifier?.update(availableVersion: nil, notify: false)
        defer { self.updateStatus.isInstalling = false }
        do {
            try await self.dependencies.runUpgrade(targetVersion)
            let installedVersion = self.dependencies.installedVersion()
            guard HomebrewCaskVersion.isNewer(installedVersion, than: startingVersion),
                  !HomebrewCaskVersion.isNewer(targetVersion, than: installedVersion)
            else {
                throw HomebrewUpdateError.versionUnchanged(installedVersion)
            }
            self.updateStatus.availableVersion = nil
            self.phase = .upToDate
            self.dependencies.relaunch()
        } catch {
            Self.log.error("Homebrew upgrade failed", metadata: ["error": error.localizedDescription])
            self.phase = .failed(error.localizedDescription)
        }
    }

    private func rescheduleChecks() {
        self.scheduledChecks?.cancel()
        self.scheduledChecks = nil
        guard self.automaticallyChecksForUpdates else { return }
        self.scheduledChecks = Task { [weak self] in
            while !Task.isCancelled {
                self?.startCheck(source: .automatic)
                try? await Task.sleep(for: Self.checkInterval)
            }
        }
    }
}

extension HomebrewUpdaterController.Dependencies {
    static var live: Self {
        let bundleURL = Bundle.main.bundleURL
        let cask: @Sendable () throws -> HomebrewCask = {
            try HomebrewCask.installed(prefix: InstallOrigin.homebrewPrefix(appBundleURL: bundleURL))
        }
        return Self(
            installedVersion: { Self.bundleShortVersion(at: bundleURL) ?? AppVersion.shortVersion },
            fetchCaskSource: {
                let request = try URLRequest(
                    url: cask().sourceURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                let (data, response) = try await URLSession.shared.proxyData(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let source = String(data: data, encoding: .utf8)
                else {
                    throw HomebrewUpdateError.invalidCaskResponse
                }
                return source
            },
            runUpgrade: { targetVersion in
                _ = try await Self.upgrade(appBundleURL: bundleURL, targetVersion: targetVersion)
            },
            relaunch: { Self.relaunch(bundleURL: bundleURL) },
            cask: cask)
    }

    static func upgrade(
        appBundleURL: URL,
        targetVersion: String,
        caskroomURLs: [URL] = InstallOrigin.caskroomURLs) async throws -> SubprocessResult
    {
        guard let prefix = InstallOrigin.homebrewPrefix(appBundleURL: appBundleURL, caskroomURLs: caskroomURLs) else {
            throw HomebrewUpdateError.brewNotFound
        }
        let cask = try HomebrewCask.installed(prefix: prefix)
        let brew = prefix.appendingPathComponent("bin/brew").path
        guard FileManager.default.isExecutableFile(atPath: brew) else { throw HomebrewUpdateError.brewNotFound }
        let appProxy = try ProviderNetworkProxy.appProxyEnvironment()
        var environment = Self.brewEnvironment(brewPath: brew, appProxy: appProxy)
        var refreshFailure: String?
        do {
            _ = try await SubprocessRunner.runToCompletion(
                binary: brew, arguments: ["update"], environment: environment, label: "homebrew-update")
        } catch let error as SubprocessRunnerError {
            guard case .nonZeroExit = error else { throw error }
            refreshFailure = error.localizedDescription
        }
        // One explicit refresh per request; verification and upgrade must not repeat it.
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        do {
            let info = try await SubprocessRunner.run(
                binary: brew,
                arguments: ["info", "--json=v2", "--cask", cask.qualifiedName],
                environment: environment,
                timeout: 30,
                maxOutputBytes: 1024 * 1024,
                label: "homebrew-upgrade-availability")
            let command = try Self.upgradeCommand(json: info.stdout, cask: cask, targetVersion: targetVersion)
            return try await SubprocessRunner.runToCompletion(
                binary: brew,
                arguments: [command, "--cask", cask.qualifiedName],
                environment: environment,
                label: "homebrew-\(command)")
        } catch {
            guard let refreshFailure else { throw error }
            throw HomebrewUpdateError.recoveryFailed(refreshFailure + "\n\n" + error.localizedDescription)
        }
    }

    private static func upgradeCommand(json: String, cask: HomebrewCask, targetVersion: String) throws -> String {
        struct Response: Decodable {
            struct Cask: Decodable {
                let token: String
                let tap: String
                let version: String
                let installed: String?
                let disabled: Bool
            }

            let casks: [Cask]
        }
        let response = try JSONDecoder().decode(Response.self, from: Data(json.utf8))
        guard response.casks.count == 1,
              let candidate = response.casks.first,
              candidate.token == "codexbar", candidate.tap == cask.rawValue, !candidate.disabled,
              candidate.version.wholeMatch(of: /[0-9]+(?:\.[0-9]+)*(?:[-.][A-Za-z0-9]+)*/) != nil,
              !HomebrewCaskVersion.isNewer(targetVersion, than: candidate.version)
        else { throw HomebrewUpdateError.invalidCaskResponse }
        // A current receipt makes upgrade a no-op even when the app bundle is stale.
        return candidate.installed == candidate.version ? "reinstall" : "upgrade"
    }

    static func bundleShortVersion(at bundleURL: URL) -> String? {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        return NSDictionary(contentsOf: plistURL)?["CFBundleShortVersionString"] as? String
    }

    static func brewEnvironment(
        brewPath: String,
        base: [String: String] = ProcessInfo.processInfo.environment,
        appProxy: [String: String]? = nil,
        systemProxySettings: [String: Any]? = Self.currentSystemProxySettings()) -> [String: String]
    {
        var environment = base
        let brewDirectory = URL(fileURLWithPath: brewPath).deletingLastPathComponent().path
        environment["PATH"] = "\(brewDirectory):/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        environment["NONINTERACTIVE"] = "1"
        environment["HOMEBREW_NO_SUDO"] = "1"
        environment["HOMEBREW_NO_UPGRADE_QUIT_CASKS"] = "1"
        if let appProxy, !appProxy.isEmpty {
            for (key, value) in appProxy {
                environment[key] = value
            }
        } else if !Self.hasExplicitProxy(in: environment),
                  let systemProxy = Self.systemProxyEnvironment(from: systemProxySettings)
        {
            let preserveNoProxy = Self.hasExplicitNoProxy(in: environment)
            for (key, value) in systemProxy {
                if preserveNoProxy, key == "no_proxy" || key == "NO_PROXY" {
                    continue
                }
                environment[key] = value
            }
        }
        return environment
    }

    private static let proxyEnvironmentKeys = [
        "http_proxy",
        "https_proxy",
        "all_proxy",
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
    ]

    private static let noProxyEnvironmentKeys = ["no_proxy", "NO_PROXY"]

    private static func currentSystemProxySettings() -> [String: Any]? {
        CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]
    }

    private static func hasExplicitProxy(in environment: [String: String]) -> Bool {
        Self.proxyEnvironmentKeys.contains { key in
            guard let value = environment[key] else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func hasExplicitNoProxy(in environment: [String: String]) -> Bool {
        Self.noProxyEnvironmentKeys.contains { key in
            guard let value = environment[key] else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func systemProxyEnvironment(from settings: [String: Any]?) -> [String: String]? {
        guard let settings else { return nil }
        var proxy: [String: String] = [:]
        if Self.proxyEnabled(settings[kCFNetworkProxiesHTTPEnable as String]),
           let url = Self.proxyURLString(
               scheme: "http",
               host: settings[kCFNetworkProxiesHTTPProxy as String],
               port: settings[kCFNetworkProxiesHTTPPort as String])
        {
            proxy["http_proxy"] = url
            proxy["HTTP_PROXY"] = url
        }
        if Self.proxyEnabled(settings[kCFNetworkProxiesHTTPSEnable as String]),
           let url = Self.proxyURLString(
               scheme: "http",
               host: settings[kCFNetworkProxiesHTTPSProxy as String],
               port: settings[kCFNetworkProxiesHTTPSPort as String])
        {
            proxy["https_proxy"] = url
            proxy["HTTPS_PROXY"] = url
        }
        if Self.proxyEnabled(settings[kCFNetworkProxiesSOCKSEnable as String]),
           let url = Self.proxyURLString(
               scheme: "socks5h",
               host: settings[kCFNetworkProxiesSOCKSProxy as String],
               port: settings[kCFNetworkProxiesSOCKSPort as String])
        {
            proxy["all_proxy"] = url
            proxy["ALL_PROXY"] = url
        }
        guard !proxy.isEmpty else { return nil }
        if let exceptions = settings[kCFNetworkProxiesExceptionsList as String] as? [String] {
            let filtered = exceptions
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !($0.hasPrefix("<") && $0.hasSuffix(">")) }
            if !filtered.isEmpty {
                let noProxy = filtered.joined(separator: ",")
                proxy["no_proxy"] = noProxy
                proxy["NO_PROXY"] = noProxy
            }
        }
        return proxy
    }

    private static func proxyEnabled(_ value: Any?) -> Bool {
        (value as? NSNumber)?.boolValue == true
    }

    private static func proxyURLString(scheme: String, host: Any?, port: Any?) -> String? {
        guard let rawHost = host as? String,
              let portNumber = (port as? NSNumber)?.intValue,
              (1...65535).contains(portNumber)
        else { return nil }
        let trimmedHost = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty,
              !trimmedHost.contains("://"),
              trimmedHost.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        else { return nil }
        let unbracketed = trimmedHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !unbracketed.isEmpty else { return nil }
        let formattedHost = unbracketed.contains(":") ? "[\(unbracketed)]" : unbracketed
        return "\(scheme)://\(formattedHost):\(portNumber)"
    }

    @MainActor
    private static func relaunch(bundleURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // AppKit can defer termination while it saves settings and drains the HTTP server.
        // Wait in the child so a replacement cannot reach the instance guard too early.
        let waitForExit = #"""
        remaining=300
        while /bin/kill -0 "$1" 2>/dev/null; do
            [ "$remaining" -gt 0 ] || exit 1
            remaining=$((remaining - 1))
            /bin/sleep 0.1
        done
        exec /usr/bin/open -n "$0"
        """#
        process.arguments = ["-c", waitForExit, bundleURL.path, String(ProcessInfo.processInfo.processIdentifier)]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            CodexBarLog.logger(LogCategories.app).error(
                "Relaunch after Homebrew upgrade failed",
                metadata: ["error": error.localizedDescription])
        }
    }
}
