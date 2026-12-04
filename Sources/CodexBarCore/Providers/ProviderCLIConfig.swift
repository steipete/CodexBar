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
    public typealias BrowserlessSetupHint = @Sendable (
        _ sourceMode: ProviderSourceMode,
        _ environment: [String: String]?,
        _ settings: ProviderSettingsSnapshot?) -> String?

    public let name: String
    public let loginCommand: String?
    public let aliases: [String]
    public let binaryLocator: (@Sendable ([String: String]) -> String?)?
    public let versionDetector: (@Sendable (BrowserDetection) -> String?)?
    public let supportsCostCommand: Bool
    public let prefersBinaryLocatorForWhich: Bool
    public let ttyStatusCommand: String?
    public let ttyLaunch: ProviderTTYLaunchConfig?
    private let browserSupportExemption: BrowserSupportExemption
    private let browserlessSetupHint: BrowserlessSetupHint?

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
        browserSupportExemption: @escaping BrowserSupportExemption = { _, _, _ in false },
        browserlessSetupHint: BrowserlessSetupHint? = nil)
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
        self.browserSupportExemption = browserSupportExemption
        self.browserlessSetupHint = browserlessSetupHint
    }

    public func isBrowserSupportExempt(
        sourceMode: ProviderSourceMode,
        environment: [String: String]?,
        settings: ProviderSettingsSnapshot?) -> Bool
    {
        self.browserSupportExemption(sourceMode, environment, settings)
    }

    /// Actionable setup guidance for a non-macOS build that refused a browser-backed source. Providers with a
    /// non-browser credential path name it here so the error tells the reader how to proceed, not just why. Same
    /// inputs as the exemption, because the useful answer depends on what is already configured.
    public func setupHintWithoutBrowserSupport(
        sourceMode: ProviderSourceMode,
        environment: [String: String]?,
        settings: ProviderSettingsSnapshot?) -> String?
    {
        self.browserlessSetupHint?(sourceMode, environment, settings)
    }
}
