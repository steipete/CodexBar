import Foundation

public struct ProviderTTYLaunchConfig: Sendable {
    public let executableOverrideEnvironmentKey: String?
    public let bundledWatchdogHelperName: String?
    public let probeWorkingDirectory: (@Sendable () -> URL)?

    public init(
        executableOverrideEnvironmentKey: String? = nil,
        bundledWatchdogHelperName: String? = nil,
        probeWorkingDirectory: (@Sendable () -> URL)? = nil)
    {
        self.executableOverrideEnvironmentKey = executableOverrideEnvironmentKey
        self.bundledWatchdogHelperName = bundledWatchdogHelperName
        self.probeWorkingDirectory = probeWorkingDirectory
    }
}

public struct ProviderCLIConfig: Sendable {
    public typealias BrowserSupportExemption = @Sendable (
        _ sourceMode: ProviderSourceMode,
        _ environment: [String: String]?,
        _ settings: ProviderSettingsSnapshot?) -> Bool

    public let name: String
    public let loginCommand: String?
    public let aliases: [String]
    public let binaryLocator: (@Sendable ([String: String]) -> String?)?
    public let versionDetector: (@Sendable (BrowserDetection) -> String?)?
    public let supportsCostCommand: Bool
    public let prefersBinaryLocatorForWhich: Bool
    public let ttyStatusCommand: String?
    public let ttyLaunch: ProviderTTYLaunchConfig?
    public let allowsBrowserCookieImport: @Sendable () -> Bool
    private let browserSupportExemption: BrowserSupportExemption

    public init(
        name: String,
        loginCommand: String? = nil,
        aliases: [String] = [],
        binaryLocator: (@Sendable ([String: String]) -> String?)? = nil,
        versionDetector: (@Sendable (BrowserDetection) -> String?)?,
        supportsCostCommand: Bool = false,
        prefersBinaryLocatorForWhich: Bool = false,
        ttyStatusCommand: String? = nil,
        ttyLaunch: ProviderTTYLaunchConfig? = nil,
        allowsBrowserCookieImport: @escaping @Sendable () -> Bool = { true },
        browserSupportExemption: @escaping BrowserSupportExemption = { _, _, _ in false })
    {
        self.name = name
        self.loginCommand = loginCommand
        self.aliases = aliases
        self.binaryLocator = binaryLocator
        self.versionDetector = versionDetector
        self.supportsCostCommand = supportsCostCommand
        self.prefersBinaryLocatorForWhich = prefersBinaryLocatorForWhich
        self.ttyStatusCommand = ttyStatusCommand
        self.ttyLaunch = ttyLaunch
        self.allowsBrowserCookieImport = allowsBrowserCookieImport
        self.browserSupportExemption = browserSupportExemption
    }

    public func isBrowserSupportExempt(
        sourceMode: ProviderSourceMode,
        environment: [String: String]?,
        settings: ProviderSettingsSnapshot?) -> Bool
    {
        self.browserSupportExemption(sourceMode, environment, settings)
    }
}
