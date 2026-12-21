import AppKit
import CodexBarCore
import Observation
import ServiceManagement
#if canImport(WidgetKit)
import WidgetKit
#endif

enum RefreshFrequency: String, CaseIterable, Identifiable {
    case manual
    case oneMinute
    case twoMinutes
    case fiveMinutes
    case fifteenMinutes
    case thirtyMinutes
    case adaptive
    /// Adaptive plus consent-gated local agent activity. Kept after plain Adaptive so the
    /// privacy-preserving mode remains the first adaptive choice.
    case adaptiveAgentAware

    var id: String {
        self.rawValue
    }

    /// nil for `.manual` (no timer) and adaptive modes (delay is computed per tick by
    /// `AdaptiveRefreshPolicy`, not a fixed interval).
    var seconds: TimeInterval? {
        switch self {
        case .manual: nil
        case .oneMinute: 60
        case .twoMinutes: 120
        case .fiveMinutes: 300
        case .fifteenMinutes: 900
        case .thirtyMinutes: 1800
        case .adaptive, .adaptiveAgentAware: nil
        }
    }

    var label: String {
        switch self {
        case .manual: L("refresh_manual")
        case .oneMinute: L("refresh_1min")
        case .twoMinutes: L("refresh_2min")
        case .fiveMinutes: L("refresh_5min")
        case .fifteenMinutes: L("refresh_15min")
        case .thirtyMinutes: L("refresh_30min")
        case .adaptive: L("refresh_adaptive")
        case .adaptiveAgentAware: L("refresh_adaptive_agent_aware")
        }
    }

    var usesAdaptivePolicy: Bool {
        self == .adaptive || self == .adaptiveAgentAware
    }
}

enum AdaptiveActivityScanConsent: String, Sendable {
    case undecided
    case allowed
    case declined
}

enum MenuBarMetricPreference: String, CaseIterable, Identifiable {
    case automatic
    case primary
    case secondary
    case primaryAndSecondary
    case tertiary
    case extraUsage
    case average
    case monthlyPlan

    var id: String {
        self.rawValue
    }

    var label: String {
        switch self {
        case .automatic: L("metric_pref_automatic")
        case .primary: L("metric_pref_primary")
        case .secondary: L("metric_pref_secondary")
        case .primaryAndSecondary: "\(L("metric_pref_primary")) + \(L("metric_pref_secondary"))"
        case .tertiary: L("metric_pref_tertiary")
        case .extraUsage: L("metric_pref_extra_usage")
        case .average: L("metric_pref_average")
        case .monthlyPlan: L("metric_mistral_monthly_plan")
        }
    }
}

enum KiroMenuBarDisplayMode: String, CaseIterable, Identifiable {
    case automatic
    case hidden
    case creditsLeft
    case percentLeft
    case creditsAndPercent
    case usedAndTotal
    case overageCreditsWhenExhausted
    case overageCostWhenExhausted
    case overageCreditsAndCostWhenExhausted

    var id: String {
        self.rawValue
    }

    var label: String {
        switch self {
        case .automatic: L("Automatic")
        case .hidden: L("Hidden")
        case .creditsLeft: L("Credits left")
        case .percentLeft: L("Percent left")
        case .creditsAndPercent: L("Credits + percent")
        case .usedAndTotal: L("Used / total")
        case .overageCreditsWhenExhausted: L("Overage credits at zero")
        case .overageCostWhenExhausted: L("Overage cost at zero")
        case .overageCreditsAndCostWhenExhausted: L("Overage credits + cost at zero")
        }
    }
}

enum LowPowerModePreference: String, CaseIterable, Identifiable {
    case off
    case on
    case automatic

    var id: String {
        self.rawValue
    }

    var label: String {
        switch self {
        case .off: L("Off")
        case .on: L("On")
        case .automatic: L("Automatic")
        }
    }
}

enum MultiAccountMenuLayout: String, CaseIterable, Identifiable {
    case segmented
    case stacked

    var id: String {
        self.rawValue
    }

    var label: String {
        switch self {
        case .segmented: L("multi_account_layout_segmented")
        case .stacked: L("multi_account_layout_stacked")
        }
    }
}

enum WorkdayTickAppearance: String, CaseIterable, Identifiable {
    case hidden
    case subtle
    case highContrast

    var id: String {
        self.rawValue
    }

    var label: String {
        switch self {
        case .hidden: L("workday_tick_appearance_hidden")
        case .subtle: L("workday_tick_appearance_subtle")
        case .highContrast: L("workday_tick_appearance_high_contrast")
        }
    }
}

enum CostSummaryDisplayStyle: String, CaseIterable, Identifiable {
    case inlineSummary
    case costSubmenu
    case both

    var id: String {
        self.rawValue
    }

    var label: String {
        switch self {
        case .inlineSummary: L("cost_summary_style_inline")
        case .costSubmenu: L("cost_summary_style_submenu")
        case .both: L("cost_summary_style_both")
        }
    }

    var helpText: String {
        switch self {
        case .inlineSummary: L("cost_summary_style_inline_help")
        case .costSubmenu: L("cost_summary_style_submenu_help")
        case .both: L("cost_summary_style_both_help")
        }
    }

    var showsInlineSummary: Bool {
        self != .costSubmenu
    }

    var showsCostSubmenu: Bool {
        self != .inlineSummary
    }
}

struct CachedCodexAccountReconciliationSnapshot {
    let activeSource: CodexActiveSource
    let loadedAt: Date
    let snapshot: CodexAccountReconciliationSnapshot
}

struct CachedCodexAccountMenuProjection: Equatable {
    let activeSource: CodexActiveSource
    let loadedAt: Date
    let projection: CodexVisibleAccountProjection
}

enum CodexAccountMenuProjectionRevalidationResult: Equatable {
    case skipped
    case discarded
    case unchanged
    case updated
}

@MainActor
struct SettingsStoreKeychainAccessPolicy {
    let setDisabled: (Bool) -> Void
    let isExplicitlyDisabled: () -> Bool

    static var defaultPolicy: Self {
        guard SettingsStore.isRunningTests else { return .live }
        var disabled = false
        return Self(setDisabled: { disabled = $0 }, isExplicitlyDisabled: { disabled })
    }

    static var live: Self {
        Self(
            setDisabled: { KeychainAccessGate.isDisabled = $0 },
            isExplicitlyDisabled: { KeychainAccessGate.isExplicitlyDisabled })
    }
}

@MainActor
@Observable
final class SettingsStore {
    static let sharedDefaults = SettingsStore.resolveSharedDefaults()
    static let mergedOverviewProviderLimit = 6
    static let productionCodexAccountReconciliationSnapshotCacheInterval: TimeInterval = 2
    static let isRunningTests = TestProcessSafety.isRunning

    #if DEBUG
    static var codexAccountReconciliationSnapshotCacheIntervalOverrideForTesting: TimeInterval?
    #endif

    @ObservationIgnored let userDefaults: UserDefaults
    @ObservationIgnored lazy var httpServer = HTTPServerController(
        configURL: self.configStore.fileURL.deletingLastPathComponent().appendingPathComponent("http-server.json"))
    @ObservationIgnored let configStore: CodexBarConfigStore
    @ObservationIgnored let keychainAccessPolicy: SettingsStoreKeychainAccessPolicy
    @ObservationIgnored let legacyCredentialStores: CodexBarConfigMigrator.LegacyStores
    @ObservationIgnored var legacyCredentialRecoverySources: Set<String>
    @ObservationIgnored var config: CodexBarConfig
    @ObservationIgnored var configPersistTask: Task<Void, Never>?
    @ObservationIgnored var configPersistWriteTask: Task<Void, Never>?
    @ObservationIgnored var configFileWatcher: ConfigFileWatcher?
    @ObservationIgnored var configLoading = false
    @ObservationIgnored let configPersistenceCoordinator: SettingsConfigPersistenceCoordinator
    @ObservationIgnored var configNeedsReload = false

    @ObservationIgnored var cachedCodexAccountReconciliationSnapshot:
        CachedCodexAccountReconciliationSnapshot?
    @ObservationIgnored var cachedCodexAccountMenuProjection: CachedCodexAccountMenuProjection?
    @ObservationIgnored var codexAccountReconciliationGeneration: UInt = 0
    #if DEBUG
    @ObservationIgnored var _test_configPersistenceUsesDebounce = false
    @ObservationIgnored var _test_codexAccountSnapshotLoader:
        (@Sendable (CodexActiveSource) -> CodexAccountReconciliationSnapshot)?
    #endif
    @ObservationIgnored var mergedMenuLastSelectedWasOverviewStorage = false
    @ObservationIgnored var selectedMenuProviderRawStorage: String?
    @ObservationIgnored private nonisolated(unsafe) var lowPowerModeObserver: NSObjectProtocol?
    var defaultsState: SettingsDefaultsState
    var codexMenuBarPins: [CodexMenuBarPin]
    var providerSwitcherShortcuts = ProviderSwitcherShortcuts.defaults
    var configRevision: Int = 0
    var providerDetailSettingsRevision: Int = 0
    var backgroundWorkSettingsRevision: Int = 0
    var costUsageSettingsRevision: UInt64 = 0
    var providerOrder: [ProviderInstanceID] = []
    var providerOrderUndo: ProviderOrderUndo?
    @ObservationIgnored weak var providerOrderUndoManager: UndoManager?
    var providerEnablement: [ProviderInstanceID: Bool] = [:]
    @ObservationIgnored var providerEnablementRevisions: [ProviderInstanceID: UInt64] = [:]
    @ObservationIgnored var providerConfigRevisions: [ProviderInstanceID: UInt64] = [:]
    @ObservationIgnored var onProviderFetchIdentityChange: ((ProviderInstanceID) -> Void)?
    @ObservationIgnored var providerConfigFingerprints: [ProviderInstanceID: Data] = [:]

    static func resolveSharedDefaults(
        _ resolve: () -> UserDefaults? = { AppGroupSupport.sharedDefaults() }) -> UserDefaults?
    {
        guard !self.isRunningTests else { return nil }
        return resolve()
    }

    init(
        userDefaults: UserDefaults = .standard,
        configStore: CodexBarConfigStore = CodexBarConfigStore(),
        zaiTokenStore: any ZaiTokenStoring = KeychainZaiTokenStore(),
        syntheticTokenStore: any SyntheticTokenStoring = KeychainSyntheticTokenStore(),
        codexCookieStore: any CookieHeaderStoring = KeychainCookieHeaderStore(
            account: "codex-cookie",
            promptKind: .codexCookie),
        claudeCookieStore: any CookieHeaderStoring = KeychainCookieHeaderStore(
            account: "claude-cookie",
            promptKind: .claudeCookie),
        cursorCookieStore: any CookieHeaderStoring = KeychainCookieHeaderStore(
            account: "cursor-cookie",
            promptKind: .cursorCookie),
        opencodeCookieStore: any CookieHeaderStoring = KeychainCookieHeaderStore(
            account: "opencode-cookie",
            promptKind: .opencodeCookie),
        factoryCookieStore: any CookieHeaderStoring = KeychainCookieHeaderStore(
            account: "factory-cookie",
            promptKind: .factoryCookie),
        minimaxCookieStore: any MiniMaxCookieStoring = KeychainMiniMaxCookieStore(),
        minimaxAPITokenStore: any MiniMaxAPITokenStoring = KeychainMiniMaxAPITokenStore(),
        kimiTokenStore: any KimiTokenStoring = KeychainKimiTokenStore(),
        augmentCookieStore: any CookieHeaderStoring = KeychainCookieHeaderStore(
            account: "augment-cookie",
            promptKind: .augmentCookie),
        ampCookieStore: any CookieHeaderStoring = KeychainCookieHeaderStore(
            account: "amp-cookie",
            promptKind: .ampCookie),
        copilotTokenStore: any CopilotTokenStoring = KeychainCopilotTokenStore(),
        tokenAccountStore: any ProviderTokenAccountStoring = FileTokenAccountStore(),
        keychainAccessPolicy: SettingsStoreKeychainAccessPolicy = .defaultPolicy,
        performInitialProviderDetection: Bool = !SettingsStore.isRunningTests)
    {
        // Legacy credential migration must see the saved policy, including shared-defaults fallback.
        keychainAccessPolicy.setDisabled(Self.loadDebugDisableKeychainAccess(userDefaults: userDefaults))
        if !Self.isRunningTests {
            _ = UserProviderPluginRegistry.refresh()
        }
        // Capture this before app-group/config migrations can create prior-installation state.
        let hadExistingConfig = (try? configStore.load()) != nil
        let hadPreviousInstallationState = hadExistingConfig || Self.hadPreviousAppLaunch(userDefaults: userDefaults)
        // Migration tests inject every dependency directly; ordinary settings tests must not discover user state.
        if !Self.isRunningTests {
            let appGroupID = AppGroupSupport.currentGroupID()
            Self.scheduleAppGroupMigration()
            let appGroupMigration = AppGroupSupport.MigrationResult(status: .targetUnavailable)
            let sharedDefaultsAvailable = Self.sharedDefaults != nil
            CodexBarLog.logger(LogCategories.settings).info(
                "App group resolved",
                metadata: [
                    "groupID": appGroupID,
                    "sharedDefaultsAvailable": sharedDefaultsAvailable ? "1" : "0",
                    "migrationStatus": appGroupMigration.status.rawValue,
                    "migratedSnapshot": appGroupMigration.copiedSnapshot ? "1" : "0",
                    "migratedDefaults": "\(appGroupMigration.copiedDefaults)",
                ])
        }

        if userDefaults.object(forKey: "openAIWebAccessEnabled") == nil,
           let legacyOpenAIWebAccess = userDefaults.object(forKey: "openAIWebAccess") as? Bool
        {
            userDefaults.set(legacyOpenAIWebAccess, forKey: "openAIWebAccessEnabled")
        }
        let legacyStores = CodexBarConfigMigrator.LegacyStores(
            zaiTokenStore: zaiTokenStore,
            syntheticTokenStore: syntheticTokenStore,
            codexCookieStore: codexCookieStore,
            claudeCookieStore: claudeCookieStore,
            cursorCookieStore: cursorCookieStore,
            opencodeCookieStore: opencodeCookieStore,
            factoryCookieStore: factoryCookieStore,
            minimaxCookieStore: minimaxCookieStore,
            minimaxAPITokenStore: minimaxAPITokenStore,
            kimiTokenStore: kimiTokenStore,
            augmentCookieStore: augmentCookieStore,
            ampCookieStore: ampCookieStore,
            copilotTokenStore: copilotTokenStore,
            tokenAccountStore: tokenAccountStore)
        if !Self.isRunningTests {
            do {
                try AntigravityCredentialRetirement.run(
                    home: FileManager.default.homeDirectoryForCurrentUser,
                    legacyAccountsURL: FileTokenAccountStore.defaultURL())
            } catch {
                CodexBarLog.logger(LogCategories.configMigration).warning(
                    "Could not remove retired Antigravity credential files; cleanup will retry on next launch")
            }
        }
        let loaded: (config: CodexBarConfig, data: Data?)
        do {
            loaded = try ProviderInteractionContext.$current.withValue(.background) {
                try CodexBarConfigMigrator.loadOrMigrate(
                    configStore: configStore,
                    userDefaults: userDefaults,
                    keychainAccessDisabled: keychainAccessPolicy.isExplicitlyDisabled(),
                    stores: legacyStores)
            }
        } catch {
            loaded = (CodexBarConfig.makeDefault().normalized(), nil)
            self.configNeedsReload = true
            CodexBarLog.logger(LogCategories.configMigration).error(
                "Config load failed; preserving the file until it can be reloaded",
                metadata: ["error": "\(error)"])
        }
        let config = loaded.config
        _ = Self.initializeOpenAIWebAccessPreference(
            userDefaults: userDefaults, config: config, hadExistingConfig: hadExistingConfig)
        self.userDefaults = userDefaults
        self.codexMenuBarPins = CodexMenuBarPin.load(from: userDefaults)
        self.configStore = configStore
        self.keychainAccessPolicy = keychainAccessPolicy
        self.legacyCredentialStores = legacyStores
        self.legacyCredentialRecoverySources = Set(CodexBarConfigMigrator.legacySecretSources(stores: legacyStores)
            .compactMap { source in
                Self
                    .normalizedConfigField(config
                        .providerConfig(for: source.provider.instanceID)?[keyPath: source.field])
                    == nil ? source.store : nil
            })
        self.config = config
        self.configPersistenceCoordinator = SettingsConfigPersistenceCoordinator(data: loaded.data)
        self.configLoading = true
        let defaultsState = Self.loadDefaultsState(
            userDefaults: userDefaults,
            hadPreviousInstallationState: hadPreviousInstallationState)
        self.defaultsState = defaultsState
        self.providerSwitcherShortcuts = (try? ProviderSwitcherShortcuts.validated(
            userDefaults.dictionary(forKey: "switcherShortcuts") as? [String: String] ?? [:]))
            ?? ProviderSwitcherShortcuts.defaults
        self.mergedMenuLastSelectedWasOverviewStorage = defaultsState.mergedMenuLastSelectedWasOverview
        self.selectedMenuProviderRawStorage = defaultsState.selectedMenuProviderRaw
        self.updateProviderState(config: config)
        self.configLoading = false
        CodexBarLog.setFileLoggingEnabled(self.debugFileLoggingEnabled)
        userDefaults.removeObject(forKey: "showCodexUsage")
        userDefaults.removeObject(forKey: "showClaudeUsage")
        LaunchAtLoginManager.setEnabled(self.launchAtLogin)
        if performInitialProviderDetection {
            self.runInitialProviderDetectionIfNeeded()
        }
        self.ensureAlibabaProviderAutoEnabledIfNeeded()
        self.applyTokenCostDefaultIfNeeded()
        if self.claudeUsageDataSource != .cli {
            if Self.isRunningTests {
                self.claudeWebExtrasEnabled = false
            } else {
                self.defaultsState.claudeWebExtrasEnabledRaw = false
            }
        }
        // Provider-specific by design: the legacy OpenAI web denial also governs Codex's CLI cookie source.
        if !self.openAIWebAccessEnabled, self.providerConfig(for: .codex)?.cookieSource == nil {
            self.codexCookieSource = .off
        }
        self.keychainAccessPolicy.setDisabled(self.debugDisableKeychainAccess)
        self.startConfigFileWatcher()
        self.observeSystemPowerStateChanges()
    }

    deinit {
        self.configFileWatcher?.stop()
        if let lowPowerModeObserver {
            NotificationCenter.default.removeObserver(lowPowerModeObserver)
        }
    }

    /// Automatic Low Power Mode reads `ProcessInfo.isLowPowerModeEnabled` live, but background
    /// timers only restart when `backgroundWorkSettingsRevision` changes. Without this, toggling
    /// the system's Low Power Mode mid-session would leave a running fixed-frequency timer stuck
    /// at its previously computed interval until an unrelated settings change restarted it.
    private func observeSystemPowerStateChanges() {
        self.lowPowerModeObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main)
        { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.backgroundWorkLowPowerModePreference == .automatic else { return }
                self.noteBackgroundWorkSettingsChanged()
            }
        }
    }
}

extension SettingsStore {
    private static func scheduleAppGroupMigration() {
        Task.detached(priority: .utility) {
            let result = AppGroupSupport.migrateLegacyDataIfNeeded()
            CodexBarLog.logger(LogCategories.settings).info(
                "App group migration completed",
                metadata: [
                    "migrationStatus": result.status.rawValue,
                    "migratedSnapshot": result.copiedSnapshot ? "1" : "0",
                    "migratedDefaults": "\(result.copiedDefaults)",
                ])
        }
    }

    static func initializeOpenAIWebAccessPreference(
        userDefaults: UserDefaults,
        config: CodexBarConfig,
        hadExistingConfig: Bool) -> Bool
    {
        if let stored = userDefaults.object(forKey: "openAIWebAccessEnabled") { return stored as? Bool ?? false }
        let enabled = self.inferredInitialOpenAIWebAccessEnabled(config: config, hadExistingConfig: hadExistingConfig)
        // Freeze the startup decision before a later launch can infer consent from a generated config.
        userDefaults.set(enabled, forKey: "openAIWebAccessEnabled")
        return enabled
    }

    private static func inferredInitialOpenAIWebAccessEnabled(
        config: CodexBarConfig,
        hadExistingConfig: Bool) -> Bool
    {
        // Provider-specific by design: the legacy OpenAI web-access flag was inferred from Codex's cookie config.
        guard let codex = config.providerConfig(for: .codex) else { return false }
        if let cookieSource = codex.cookieSource {
            return cookieSource.isEnabled
        }
        return codex.sanitizedCookieHeader != nil || hadExistingConfig
    }

    // swiftlint:disable:next function_body_length
    private static func loadDefaultsState(
        userDefaults: UserDefaults,
        hadPreviousInstallationState: Bool) -> SettingsDefaultsState
    {
        func storedBool(_ key: String, fallback: Bool = false) -> Bool {
            userDefaults.object(forKey: key) as? Bool ?? fallback
        }

        let refreshFrequency = Self.loadRefreshFrequency(
            userDefaults: userDefaults,
            hadPreviousInstallationState: hadPreviousInstallationState)
        let adaptiveActivityScanConsent = Self.loadAdaptiveActivityScanConsent(userDefaults: userDefaults)
        let debugDisableKeychainAccess = Self.loadDebugDisableKeychainAccess(userDefaults: userDefaults)
        let debugLogLevelRaw = userDefaults.string(forKey: "debugLogLevel") ?? CodexBarLog.Level.verbose.rawValue
        if Self.isRunningTests, userDefaults.string(forKey: "debugLogLevel") == nil {
            userDefaults.set(debugLogLevelRaw, forKey: "debugLogLevel")
        }
        let statusChecksEnabled = storedBool("statusChecksEnabled", fallback: true)
        let sessionQuotaNotificationsEnabled = Self.loadBoolDefault(
            "sessionQuotaNotificationsEnabled", fallback: true, from: userDefaults)
        let predictivePaceWarningNotificationsEnabled = storedBool("predictivePaceWarningNotificationsEnabled")
        let limitResetNotificationsEnabled = storedBool("limitResetNotificationsEnabled")
        let upcomingResetNotificationsEnabled = storedBool("upcomingResetNotificationsEnabled")
        let quotaWarnings = Self.loadQuotaWarningDefaults(userDefaults: userDefaults)
        let multiAccountMenuLayoutRaw = Self.loadMultiAccountMenuLayoutRaw(userDefaults: userDefaults)
        let resolvedPreferences = Self.loadMenuBarMetricPreferences(userDefaults: userDefaults)
        let storedMenuBarLayout = Self.loadMenuBarLayout(userDefaults: userDefaults)
        let menuBarLayoutConditionals = Self.loadMenuBarLayoutConditionals(userDefaults: userDefaults)
        let menuBarLayoutOverridesRaw = Self.loadMenuBarLayoutOverrides(userDefaults: userDefaults)
        let rawVerticalAdjustment = userDefaults.object(forKey: "menuBarLayoutVerticalAdjustment") as? Int
        let menuBarLayoutVerticalAdjustment = max(-20, min(20, rawVerticalAdjustment ?? 0))
        let copilotIconSecondaryWindowIDRaw = userDefaults.string(forKey: "copilotIconSecondaryWindowID")
            ?? CopilotIconSecondaryWindowSelection.chat
        let costUsageEnabled = storedBool("tokenCostUsageEnabled")
        let costReportingPeriod = CostReportingPeriod.migrated(
            rawValue: userDefaults.string(forKey: CostReportingPeriod.defaultsKey),
            legacyDays: userDefaults.object(forKey: CostReportingPeriod.legacyDaysKey) as? Int)
        let storedBucketTimeZone = userDefaults.string(forKey: "tokenCostUsageBucketTimeZone") ?? ""
        let costUsageBucketTimeZoneIdentifier = CostUsageBucketTimeZone.isValidIdentifier(storedBucketTimeZone)
            ? storedBucketTimeZone
            : (costUsageEnabled ? CostUsageBucketTimeZone.pinIdentifier() : "")
        if costUsageEnabled, storedBucketTimeZone.isEmpty, !costUsageBucketTimeZoneIdentifier.isEmpty {
            userDefaults.set(costUsageBucketTimeZoneIdentifier, forKey: "tokenCostUsageBucketTimeZone")
        }
        let costSummaryDisplayStyleRaw = Self.loadCostSummaryDisplayStyleRaw(
            userDefaults: userDefaults,
            costUsageEnabled: costUsageEnabled)
        let sessionConfetti = storedBool("confettiOnSessionLimitResetsEnabled")
        let weeklyConfetti = storedBool("confettiOnWeeklyLimitResetsEnabled")
        let claudeOAuthKeychainReadStrategyRaw = Self.loadClaudeOAuthKeychainReadStrategyRaw(userDefaults: userDefaults)
        if Self.isRunningTests, userDefaults.object(forKey: "codexExternalOAuthSourcesAllowed") == nil {
            userDefaults.set(false, forKey: "codexExternalOAuthSourcesAllowed")
        }
        let backgroundWorkLowPowerModePreference = Self.loadLowPowerModePreference(userDefaults: userDefaults)
        let iCloudSyncDeviceID = userDefaults.string(forKey: "iCloudSyncDeviceID") ?? UUID().uuidString.lowercased()
        if userDefaults.string(forKey: "iCloudSyncDeviceID") == nil {
            userDefaults.set(iCloudSyncDeviceID, forKey: "iCloudSyncDeviceID")
        }
        if userDefaults.object(forKey: "agentSessionsRemoteEnabled") == nil {
            // Preserve existing remote monitoring, but keep first-time Agent Sessions local-only.
            userDefaults.set(userDefaults.bool(forKey: "agentSessionsEnabled"), forKey: "agentSessionsRemoteEnabled")
        }
        return SettingsDefaultsState(
            refreshFrequency: refreshFrequency,
            adaptiveActivityScanConsent: adaptiveActivityScanConsent,
            refreshAllProvidersOnMenuOpen: storedBool("refreshAllProvidersOnMenuOpen"),
            launchAtLogin: storedBool("launchAtLogin"),
            debugMenuEnabled: storedBool("debugMenuEnabled"),
            debugDisableKeychainAccess: debugDisableKeychainAccess,
            debugFileLoggingEnabled: storedBool("debugFileLoggingEnabled"),
            debugLogLevelRaw: debugLogLevelRaw,
            debugLoadingPatternRaw: userDefaults.string(forKey: "debugLoadingPattern"),
            debugKeepCLISessionsAlive: storedBool("debugKeepCLISessionsAlive"),
            statusChecksEnabled: statusChecksEnabled,
            stayAwakeEnabled: userDefaults.bool(forKey: "stayAwakeEnabled"),
            credentialExpiryNotificationsEnabled: userDefaults.bool(forKey: "credentialExpiryNotificationsEnabled"),
            sessionQuotaNotificationsEnabled: sessionQuotaNotificationsEnabled,
            quotaWarningNotificationsEnabled: quotaWarnings.notificationsEnabled,
            predictivePaceWarningNotificationsEnabled: predictivePaceWarningNotificationsEnabled,
            limitResetNotificationsEnabled: limitResetNotificationsEnabled,
            codexResetCreditExpiryNotificationsEnabled: userDefaults.bool(
                forKey: "codexResetCreditExpiryNotificationsEnabled"),
            upcomingResetNotificationsEnabled: upcomingResetNotificationsEnabled,
            quotaWarningThresholdsRaw: quotaWarnings.thresholdsRaw,
            quotaWarningSessionThresholdsRaw: quotaWarnings.sessionThresholdsRaw,
            quotaWarningWeeklyThresholdsRaw: quotaWarnings.weeklyThresholdsRaw,
            quotaWarningSessionEnabled: quotaWarnings.sessionEnabled,
            quotaWarningWeeklyEnabled: quotaWarnings.weeklyEnabled,
            quotaWarningSoundEnabled: quotaWarnings.soundEnabled,
            quotaWarningOnScreenAlertEnabled: quotaWarnings.onScreenAlertEnabled,
            quotaWarningMarkersVisible: Self.loadBoolDefault(
                "quotaWarningMarkersVisible",
                fallback: true,
                from: userDefaults),
            paceVisible: Self.loadBoolDefault("paceVisible", fallback: true, from: userDefaults),
            weeklyProgressWorkDays: userDefaults.object(forKey: "weeklyProgressWorkDays") as? Int,
            workdayTickAppearanceRaw: userDefaults.string(forKey: "workdayTickAppearance")
                ?? WorkdayTickAppearance.subtle.rawValue,
            usageBarsShowUsed: storedBool("usageBarsShowUsed"),
            resetTimesShowAbsolute: storedBool("resetTimesShowAbsolute"),
            resetTimesShowBoth: storedBool("resetTimesShowBoth"),
            providerChangelogLinksEnabled: storedBool("providerChangelogLinksEnabled"),
            highlightMenuCardsOnHover: Self.loadBoolDefault(
                "highlightMenuCardsOnHover",
                fallback: true,
                from: userDefaults),
            menuBarShowsBrandIconWithPercent: storedBool("menuBarShowsBrandIconWithPercent"),
            menuBarHidesCritters: storedBool("menuBarHidesCritters"),
            menuBarColorPace: storedBool("menuBarColorPace", fallback: true),
            menuBarPaceReservePositive: userDefaults.bool(forKey: "menuBarPaceReservePositive"),
            menuBarColorByProvider: userDefaults.bool(forKey: "menuBarColorByProvider"),
            menuBarHighContrastOnInactiveDisplays: storedBool("menuBarHighContrastOnInactiveDisplays"),
            menuBarDisplayModeRaw: userDefaults.string(forKey: "menuBarDisplayMode")
                ?? MenuBarDisplayMode.percent.rawValue,
            menuBarShowsResetTimeWhenExhausted: storedBool("menuBarShowsResetTimeWhenExhausted"),
            kiroMenuBarDisplayModeRaw: userDefaults.string(forKey: "kiroMenuBarDisplayMode")
                ?? KiroMenuBarDisplayMode.automatic.rawValue,
            historicalTrackingEnabled: storedBool("historicalTrackingEnabled"),
            multiAccountMenuLayoutRaw: multiAccountMenuLayoutRaw,
            accountWidgetsEnabled: userDefaults.bool(forKey: "accountWidgetsEnabled"),
            menuBarMetricPreferencesRaw: resolvedPreferences,
            storedMenuBarLayout: storedMenuBarLayout,
            menuBarLayoutConditionals: menuBarLayoutConditionals,
            menuBarLayoutOverridesRaw: menuBarLayoutOverridesRaw,
            menuBarLayoutMonospacedDigits: userDefaults.bool(forKey: "menuBarLayoutMonospacedDigits"),
            menuBarLayoutShowWindowLabels: storedBool("menuBarLayoutShowWindowLabels", fallback: true),
            menuBarLayoutCompactCountdown: userDefaults.bool(forKey: "menuBarLayoutCompactCountdown"),
            menuBarLayoutSizeRaw: userDefaults.string(forKey: "menuBarLayoutSize")
                ?? MenuBarLayoutSize.regular.rawValue,
            menuBarLayoutGapRaw: userDefaults.string(forKey: "menuBarLayoutGap")
                ?? MenuBarLayoutGap.regular.rawValue,
            menuBarLayoutVerticalAdjustment: menuBarLayoutVerticalAdjustment,
            copilotBudgetExtrasEnabled: storedBool("copilotBudgetExtrasEnabled"),
            copilotIconSecondaryWindowIDRaw: copilotIconSecondaryWindowIDRaw,
            copilotSeatCreditEntitlementRaw: userDefaults.object(
                forKey: "copilotSeatCreditEntitlement") as? String ?? "",
            costUsageEnabled: costUsageEnabled,
            codexLocalSessionCostLedgerEnabled: storedBool("codexLocalSessionCostLedgerEnabled"),
            openCodeLocalHistoryEnabled: storedBool("openCodeLocalHistoryEnabled"),
            costReportingPeriod: costReportingPeriod,
            costUsageBucketTimeZoneIdentifier: costUsageBucketTimeZoneIdentifier,
            openCodexUsageLogsEnabled: storedBool("openCodexUsageLogsEnabled"),
            hideNativeCodexCostWhenOpenCodexPresent: storedBool("hideNativeCodexCostWhenOpenCodexPresent"),
            spendDashboardHiddenSourceIDs: userDefaults.stringArray(forKey: "spendDashboardHiddenSourceIDs") ?? [],
            costComparisonPeriodsEnabled: storedBool("costComparisonPeriodsEnabled"),
            costSummaryDisplayStyleRaw: costSummaryDisplayStyleRaw,
            hidePersonalInfo: storedBool("hidePersonalInfo"),
            randomBlinkEnabled: storedBool("randomBlinkEnabled"),
            confettiOnSessionLimitResetsEnabled: sessionConfetti,
            confettiOnWeeklyLimitResetsEnabled: weeklyConfetti,
            menuBarShowsHighestUsage: storedBool("menuBarShowsHighestUsage"),
            unifiedIconSourceRaw: userDefaults.string(forKey: "unifiedIconSource"),
            claudeOAuthKeychainPromptModeRaw: userDefaults.string(forKey: "claudeOAuthKeychainPromptMode"),
            claudeOAuthKeychainReadStrategyRaw: claudeOAuthKeychainReadStrategyRaw,
            // Explicit consent for reading Claude Code's Keychain item (#2634). Default OFF; never enabled silently.
            claudeOAuthDirectKeychainReadAllowed: storedBool(ClaudeOAuthDirectKeychainReadConsent.userDefaultsKey),
            claudeWebExtrasEnabledRaw: storedBool("claudeWebExtrasEnabled"),
            showOptionalCreditsAndExtraUsage: Self.loadBoolDefault(
                "showOptionalCreditsAndExtraUsage",
                fallback: true,
                from: userDefaults),
            claudeDailyRoutinesUsageVisible: Self.loadBoolDefault(
                "claudeDailyRoutinesUsageVisible",
                fallback: true,
                from: userDefaults),
            // Model-scoped weekly rows are opt-in: a fresh install keeps widgets on the standard quota lanes.
            claudeModelScopedWeeklyUsageVisible: storedBool("claudeModelScopedWeeklyUsageVisible"),
            codexSparkUsageVisible: Self.loadBoolDefault("codexSparkUsageVisible", fallback: true, from: userDefaults),
            codexExternalOAuthSourcesAllowed: storedBool("codexExternalOAuthSourcesAllowed"),
            openAIWebAccessEnabled: storedBool("openAIWebAccessEnabled"),
            openAIWebBatterySaverEnabled: Self.loadBoolDefault(
                "openAIWebBatterySaverEnabled",
                fallback: false,
                from: userDefaults),
            backgroundWorkLowPowerModePreference: backgroundWorkLowPowerModePreference,
            providerStorageFootprintsEnabled: Self.loadBoolDefault(
                "providerStorageFootprintsEnabled",
                fallback: false,
                from: userDefaults),
            jetbrainsIDEBasePath: userDefaults.string(forKey: "jetbrainsIDEBasePath") ?? "",
            mergeIcons: storedBool("mergeIcons", fallback: true),
            mergedOverviewLayoutRaw: userDefaults.string(forKey: "mergedOverviewLayout")
                ?? MergedOverviewLayout.detailed.rawValue,
            mergedOverviewAllAccounts: userDefaults.bool(forKey: "mergedOverviewAllAccounts"),
            switcherShowsIcons: storedBool("switcherShowsIcons", fallback: true),
            mergedIconDisplayStyleRaw: userDefaults.string(forKey: "mergedIconDisplayStyle")
                ?? (userDefaults.bool(forKey: "mergeIconsStacked") ? "stacked" : "switcher"),
            mergeIconStackedTopProviderRaw: userDefaults.string(forKey: "mergeIconStackedTopProvider"),
            mergeIconStackedBottomProviderRaw: userDefaults.string(forKey: "mergeIconStackedBottomProvider"),
            mergedMenuLastSelectedWasOverview: storedBool("mergedMenuLastSelectedWasOverview"),
            mergedOverviewSelectedProvidersRaw: userDefaults.array(
                forKey: "mergedOverviewSelectedProviders") as? [String] ?? [],
            selectedMenuProviderRaw: userDefaults.string(forKey: "selectedMenuProvider"),
            providerDetectionCompleted: storedBool("providerDetectionCompleted"),
            providersSortedAlphabetically: storedBool("providersSortedAlphabetically"),
            providersSortedByWeeklyReset: userDefaults.bool(forKey: "providersSortedByWeeklyReset"),
            providersEnabledOnly: userDefaults.bool(forKey: "providersEnabledOnly"),
            appLanguageRaw: userDefaults.string(forKey: "appLanguage"),
            terminalAppRaw: userDefaults.string(forKey: "terminalApp"),
            agentSessionsEnabled: storedBool("agentSessionsEnabled"),
            agentSessionsRemoteEnabled: userDefaults.bool(forKey: "agentSessionsRemoteEnabled"),
            agentSessionLabelStyleRaw: userDefaults.string(forKey: "agentSessionLabelStyle")
                ?? AgentSessionLabelStyle.project.rawValue,
            agentSessionsManualHosts: userDefaults.string(forKey: "agentSessionsManualHosts") ?? "",
            agentSessionsHideUnreachableHosts: storedBool("agentSessionsHideUnreachableHosts"),
            preferredCurrencyCode: userDefaults.string(forKey: "preferredCurrencyCode") ?? "USD",
            iCloudSyncEnabled: storedBool("iCloudSyncEnabled"),
            iCloudSyncIncludeSecrets: storedBool("iCloudSyncIncludeSecrets", fallback: true),
            iCloudSyncSnapshotsEnabled: storedBool("iCloudSyncSnapshotsEnabled", fallback: true),
            iCloudSyncShowFleetAccounts: storedBool("iCloudSyncShowFleetAccounts", fallback: true),
            iCloudSyncDeviceID: iCloudSyncDeviceID)
    }

    private static func hadPreviousAppLaunch(userDefaults: UserDefaults) -> Bool {
        userDefaults.object(forKey: "providerDetectionCompleted") != nil ||
            userDefaults.object(forKey: AppGroupSupport.migrationVersionKey) != nil
    }

    private static func loadRefreshFrequency(
        userDefaults: UserDefaults,
        hadPreviousInstallationState: Bool) -> RefreshFrequency
    {
        let rawValue = userDefaults.object(forKey: "refreshFrequency")
        if let stored = rawValue as? String,
           let frequency = RefreshFrequency(rawValue: stored)
        {
            return frequency
        }

        // An invalid value is existing state. Missing state is Adaptive only when no prior-installation
        // state existed before migrations began; legacy unset users keep the old five-minute fallback.
        let frequency: RefreshFrequency = rawValue == nil && !hadPreviousInstallationState ? .adaptive : .fiveMinutes
        userDefaults.set(frequency.rawValue, forKey: "refreshFrequency")
        return frequency
    }

    private static func loadLowPowerModePreference(userDefaults: UserDefaults) -> LowPowerModePreference {
        if let stored = userDefaults.string(forKey: "backgroundWorkLowPowerModePreference"),
           let preference = LowPowerModePreference(rawValue: stored)
        {
            return preference
        }

        // Migrate the legacy on/off toggle, preserving prior behavior exactly (default off).
        let legacyEnabled = userDefaults.object(forKey: "backgroundWorkLowPowerModeEnabled") as? Bool ?? false
        let preference: LowPowerModePreference = legacyEnabled ? .on : .off
        userDefaults.set(preference.rawValue, forKey: "backgroundWorkLowPowerModePreference")
        return preference
    }

    private static func loadAdaptiveActivityScanConsent(
        userDefaults: UserDefaults) -> AdaptiveActivityScanConsent
    {
        if let rawValue = userDefaults.string(forKey: "adaptiveActivityScanConsent"),
           let consent = AdaptiveActivityScanConsent(rawValue: rawValue)
        {
            return consent
        }

        userDefaults.set(AdaptiveActivityScanConsent.undecided.rawValue, forKey: "adaptiveActivityScanConsent")
        return .undecided
    }

    private static func loadCostSummaryDisplayStyleRaw(
        userDefaults: UserDefaults,
        costUsageEnabled: Bool) -> String
    {
        if let storedCostSummaryDisplayStyle = userDefaults.string(forKey: "costSummaryDisplayStyle"),
           CostSummaryDisplayStyle(rawValue: storedCostSummaryDisplayStyle) != nil
        {
            return storedCostSummaryDisplayStyle
        }
        let migratedStyle = CostSummaryDisplayStyle.both.rawValue
        if costUsageEnabled || userDefaults.object(forKey: "costSummaryDisplayStyle") != nil {
            userDefaults.set(migratedStyle, forKey: "costSummaryDisplayStyle")
        }
        return migratedStyle
    }

    private static func loadClaudeOAuthKeychainReadStrategyRaw(userDefaults: UserDefaults) -> String? {
        let key = "claudeOAuthKeychainReadStrategy"
        guard let raw = userDefaults.string(forKey: key) else { return nil }
        guard ClaudeOAuthKeychainReadStrategy(rawValue: raw) == .securityCLIExperimental else { return raw }

        let migrated = ClaudeOAuthKeychainReadStrategy.securityFramework.rawValue
        userDefaults.set(migrated, forKey: key)
        let promptModeKey = "claudeOAuthKeychainPromptMode"
        if userDefaults.string(forKey: promptModeKey) == nil {
            userDefaults.set(ClaudeOAuthKeychainPromptMode.never.rawValue, forKey: promptModeKey)
        }
        return migrated
    }

    private static func loadMenuBarMetricPreferences(userDefaults: UserDefaults) -> [String: String] {
        let storedPreferences = userDefaults.dictionary(forKey: "menuBarMetricPreferences") as? [String: String] ?? [:]
        let preferences: [String: String] = if !storedPreferences.isEmpty {
            storedPreferences
        } else if let menuBarMetricRaw = userDefaults.string(forKey: "menuBarMetricPreference"),
                  let legacyPreference = MenuBarMetricPreference(rawValue: menuBarMetricRaw)
        {
            Dictionary(
                uniqueKeysWithValues: UsageProvider.allCases.map { ($0.rawValue, legacyPreference.rawValue) })
        } else {
            [:]
        }

        let migrationKey = "antigravityTwoPoolMetricPreferenceMigrated"
        guard !userDefaults.bool(forKey: migrationKey) else { return preferences }

        // Tagged builds through v0.35 used primary=Claude, secondary=Gemini Pro,
        // and tertiary=Gemini Flash. Remap those meanings once to the two-pool schema.
        // Provider-specific by design: this one-time migration rewrites Antigravity's historical persisted lanes.
        var migrated = preferences
        switch MenuBarMetricPreference(rawValue: migrated[UsageProvider.antigravity.rawValue] ?? "") {
        case .primary:
            migrated[UsageProvider.antigravity.rawValue] = MenuBarMetricPreference.secondary.rawValue
        case .secondary, .tertiary:
            migrated[UsageProvider.antigravity.rawValue] = MenuBarMetricPreference.primary.rawValue
        case .automatic, .primaryAndSecondary, .extraUsage, .average, .monthlyPlan, .none:
            break
        }
        userDefaults.set(migrated, forKey: "menuBarMetricPreferences")
        userDefaults.set(true, forKey: migrationKey)
        return migrated
    }

    private static func loadMenuBarLayout(userDefaults: UserDefaults) -> MenuBarLayout? {
        func layout(_ key: String) -> MenuBarLayout? {
            guard let data = userDefaults.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(MenuBarLayout.self, from: data)
        }

        return MenuBarLayoutPersistence.loadLayout(
            current: layout(MenuBarLayoutUserDefaultsKey.layoutCurrent),
            v7: layout(MenuBarLayoutUserDefaultsKey.layoutV7),
            v6: layout(MenuBarLayoutUserDefaultsKey.layoutV6),
            v5: layout(MenuBarLayoutUserDefaultsKey.layoutV5),
            v4: layout(MenuBarLayoutUserDefaultsKey.layoutV4),
            v3: layout(MenuBarLayoutUserDefaultsKey.layoutV3),
            released: layout(MenuBarLayoutUserDefaultsKey.layoutReleased),
            legacy: layout(MenuBarLayoutUserDefaultsKey.layout),
            into: userDefaults)
    }

    private static func loadMenuBarLayoutConditionals(userDefaults: UserDefaults) -> [MenuBarLayoutConditional] {
        func library(_ key: String) -> [MenuBarLayoutConditional]? {
            guard let data = userDefaults.data(forKey: key) else { return nil }
            // Ignore individual rules written by newer releases without losing the rest of the library.
            return (try? JSONDecoder().decode([LenientMenuBarLayoutConditional].self, from: data))?
                .compactMap(\.value)
        }

        // Seed only fresh installs. An intentionally empty library stays empty.
        return MenuBarLayoutPersistence.loadLibrary(
            current: library(MenuBarLayoutUserDefaultsKey.conditionalsCurrent),
            v7: library(MenuBarLayoutUserDefaultsKey.conditionalsV7),
            v6: library(MenuBarLayoutUserDefaultsKey.conditionalsV6),
            v5: library(MenuBarLayoutUserDefaultsKey.conditionalsV5),
            v4: library(MenuBarLayoutUserDefaultsKey.conditionalsV4),
            v3: library(MenuBarLayoutUserDefaultsKey.conditionalsV3),
            released: library(MenuBarLayoutUserDefaultsKey.conditionalsReleased),
            legacy: library(MenuBarLayoutUserDefaultsKey.conditionals),
            into: userDefaults)
            ?? MenuBarLayoutConditional.shippedLibrary()
    }

    private static func loadMenuBarLayoutOverrides(userDefaults: UserDefaults) -> [String: MenuBarLayout] {
        func overrides(_ key: String) -> [String: MenuBarLayout]? {
            guard let data = userDefaults.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode([String: MenuBarLayout].self, from: data)
        }

        return MenuBarLayoutPersistence.loadOverrides(
            current: overrides(MenuBarLayoutUserDefaultsKey.overridesCurrent),
            v7: overrides(MenuBarLayoutUserDefaultsKey.overridesV7),
            v6: overrides(MenuBarLayoutUserDefaultsKey.overridesV6),
            v5: overrides(MenuBarLayoutUserDefaultsKey.overridesV5),
            v4: overrides(MenuBarLayoutUserDefaultsKey.overridesV4),
            v3: overrides(MenuBarLayoutUserDefaultsKey.overridesV3),
            released: overrides(MenuBarLayoutUserDefaultsKey.overridesReleased),
            legacy: overrides(MenuBarLayoutUserDefaultsKey.overrides),
            into: userDefaults)
    }

    private static func loadMultiAccountMenuLayoutRaw(userDefaults: UserDefaults) -> String {
        if let layout = userDefaults.string(forKey: "multiAccountMenuLayout") {
            return layout
        }
        let legacyShowAll = userDefaults.object(forKey: "showAllTokenAccountsInMenu") as? Bool ?? false
        return legacyShowAll ? MultiAccountMenuLayout.stacked.rawValue : MultiAccountMenuLayout.segmented.rawValue
    }

    static func loadDebugDisableKeychainAccess(userDefaults: UserDefaults) -> Bool {
        self.loadDebugDisableKeychainAccess(
            userDefaults: userDefaults,
            sharedDefaults: self.sharedDefaults)
    }

    static func loadDebugDisableKeychainAccess(userDefaults: UserDefaults, sharedDefaults: UserDefaults?) -> Bool {
        if let stored = userDefaults.object(forKey: "debugDisableKeychainAccess") as? Bool {
            return stored
        }
        if let shared = sharedDefaults?.object(forKey: "debugDisableKeychainAccess") as? Bool {
            if Self.isRunningTests {
                userDefaults.set(shared, forKey: "debugDisableKeychainAccess")
            }
            return shared
        }
        return false
    }

    private struct LoadedQuotaWarningDefaults {
        var notificationsEnabled: Bool
        var thresholdsRaw: [Int]
        var sessionThresholdsRaw: [Int]
        var weeklyThresholdsRaw: [Int]
        var sessionEnabled: Bool
        var weeklyEnabled: Bool
        var soundEnabled: Bool
        var onScreenAlertEnabled: Bool
    }

    private static func loadBoolDefault(_ key: String, fallback: Bool, from defaults: UserDefaults) -> Bool {
        let stored = defaults.object(forKey: key) as? Bool
        if Self.isRunningTests, stored == nil {
            defaults.set(fallback, forKey: key)
        }
        return stored ?? fallback
    }

    private static func loadQuotaWarningDefaults(userDefaults: UserDefaults) -> LoadedQuotaWarningDefaults {
        let notificationsEnabled = userDefaults.object(forKey: "quotaWarningNotificationsEnabled") as? Bool ?? false
        func loadThresholds(_ key: String, fallback: [Int]) -> [Int] {
            let stored = userDefaults.array(forKey: key) as? [Int]
            let thresholds = QuotaWarningThresholds.sanitized(stored ?? fallback)
            if Self.isRunningTests, stored != thresholds {
                userDefaults.set(thresholds, forKey: key)
            }
            return thresholds
        }

        let thresholdsRaw = loadThresholds("quotaWarningThresholds", fallback: QuotaWarningThresholds.defaults)
        return LoadedQuotaWarningDefaults(
            notificationsEnabled: notificationsEnabled,
            thresholdsRaw: thresholdsRaw,
            sessionThresholdsRaw: loadThresholds("quotaWarningSessionThresholds", fallback: thresholdsRaw),
            weeklyThresholdsRaw: loadThresholds("quotaWarningWeeklyThresholds", fallback: thresholdsRaw),
            sessionEnabled: Self.loadBoolDefault("quotaWarningSessionEnabled", fallback: true, from: userDefaults),
            weeklyEnabled: Self.loadBoolDefault("quotaWarningWeeklyEnabled", fallback: true, from: userDefaults),
            soundEnabled: Self.loadBoolDefault("quotaWarningSoundEnabled", fallback: true, from: userDefaults),
            onScreenAlertEnabled: Self.loadBoolDefault(
                "quotaWarningOnScreenAlertEnabled",
                fallback: false,
                from: userDefaults))
    }
}

extension SettingsStore {
    var configSnapshot: CodexBarConfig {
        _ = self.configRevision
        return self.config
    }

    func updateProviderState(config: CodexBarConfig) {
        let order = config.orderedProviders()
        if let undo = self.providerOrderUndo, order != undo.after {
            self.clearProviderOrderUndo()
        }
        self.providerOrder = Self.effectiveProviderOrder(order)
        let metadata = ProviderDescriptorRegistry.metadata
        let defaults = UsageProvider.allCases.map { provider in
            (id: provider.instanceID, enabled: metadata[provider]?.defaultEnabled ?? false)
        } + UserProviderPluginRegistry.all.map { plugin in
            (id: plugin.manifest.id, enabled: true)
        }
        var enablement: [ProviderInstanceID: Bool] = [:]
        enablement.reserveCapacity(defaults.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for (instanceID, defaultEnabled) in defaults {
            let providerConfig = config.providerConfig(for: instanceID) ?? ProviderConfig(id: instanceID)
            let isEnabled = providerConfig.enabled ?? defaultEnabled
            if let previous = self.providerEnablement[instanceID], previous != isEnabled {
                self.providerEnablementRevisions[instanceID, default: 0] &+= 1
            }
            let fingerprint = (try? encoder.encode(providerConfig.fetchIdentityConfig)) ?? Data()
            if let previous = self.providerConfigFingerprints[instanceID], previous != fingerprint {
                self.providerConfigRevisions[instanceID, default: 0] &+= 1
                self.onProviderFetchIdentityChange?(instanceID)
            }
            self.providerConfigFingerprints[instanceID] = fingerprint
            enablement[instanceID] = isEnabled
        }
        self.providerEnablement = enablement
        // Every config path crosses this method, so the accent palette refreshes from a settings edit,
        // an external edit to the config file, and an inbound iCloud sync alike.
        if ProviderAccentPalette.apply(config: config) {
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
    }

    func providerEnablementRevision(for provider: UsageProvider) -> UInt64 {
        self.providerEnablementRevision(forInstanceID: provider.instanceID)
    }

    func providerConfigRevision(for provider: UsageProvider) -> UInt64 {
        self.providerConfigRevision(forInstanceID: provider.instanceID)
    }

    func providerEnablementRevision(forInstanceID instanceID: ProviderInstanceID) -> UInt64 {
        self.providerEnablementRevisions[instanceID, default: 0]
    }

    func providerConfigRevision(forInstanceID instanceID: ProviderInstanceID) -> UInt64 {
        self.providerConfigRevisions[instanceID, default: 0]
    }

    func orderedProviders() -> [ProviderInstanceID] {
        if self.providerOrder.isEmpty {
            self.updateProviderState(config: self.configSnapshot)
        }
        return self.providerOrder
    }

    func orderedFirstPartyProviders() -> [UsageProvider] {
        self.orderedProviders().compactMap(\.firstPartyProvider)
    }

    func isProviderEnabled(provider: UsageProvider, metadata: ProviderMetadata) -> Bool {
        self.providerEnablement[provider.instanceID] ?? metadata.defaultEnabled
    }

    func isProviderEnabledCached(
        provider: UsageProvider,
        metadataByProvider: [UsageProvider: ProviderMetadata]) -> Bool
    {
        let defaultEnabled = metadataByProvider[provider]?.defaultEnabled ?? false
        return self.providerEnablement[provider.instanceID] ?? defaultEnabled
    }

    func enabledProvidersOrdered(metadataByProvider _: [UsageProvider: ProviderMetadata]) -> [ProviderInstanceID] {
        self.orderedProviders().filter { self.providerEnablement[$0] ?? false }
    }

    func setProviderEnabled(provider: UsageProvider, metadata _: ProviderMetadata, enabled: Bool) {
        CodexBarLog.logger(LogCategories.settings).debug(
            "Provider toggle updated",
            metadata: ["provider": provider.rawValue, "enabled": "\(enabled)"])
        self.updateProviderConfig(provider: provider) { entry in
            entry.enabled = enabled
        }
        if !enabled, self.selectedMenuProvider == provider.instanceID {
            self.selectedMenuProvider = nil
        }
    }

    func isPluginEnabled(_ instanceID: ProviderInstanceID) -> Bool {
        self.providerEnablement[instanceID] ?? false
    }

    func setPluginEnabled(_ instanceID: ProviderInstanceID, enabled: Bool) {
        self.updatePluginConfig(instanceID: instanceID) { $0.enabled = enabled }
        if !enabled, self.selectedMenuProvider == instanceID {
            self.selectedMenuProvider = nil
        }
    }

    func pluginConfig(_ instanceID: ProviderInstanceID) -> ProviderConfig? {
        self.configSnapshot.providerConfig(for: instanceID)
    }

    func updatePluginConfig(instanceID: ProviderInstanceID, mutate: (inout ProviderConfig) -> Void) {
        self.updateConfig(reason: "plugin-\(instanceID.rawValue)", affectsBackgroundWork: true) { config in
            var entry = config.providerConfig(for: instanceID) ?? ProviderConfig(id: instanceID, enabled: true)
            mutate(&entry)
            config.setProviderConfig(entry)
        }
    }
}

extension SettingsStore {
    private static func effectiveProviderOrder(_ providers: [ProviderInstanceID]) -> [ProviderInstanceID] {
        var seen: Set<ProviderInstanceID> = []
        var ordered: [ProviderInstanceID] = []

        for instanceID in providers {
            guard instanceID.firstPartyProvider != nil || UserProviderPluginRegistry.plugin(for: instanceID) != nil,
                  seen.insert(instanceID).inserted else { continue }
            ordered.append(instanceID)
        }

        if ordered.isEmpty {
            ordered = UsageProvider.allCases.map(\.instanceID)
            seen = Set(ordered)
        }

        if !seen.contains(.factory), let zaiIndex = ordered.firstIndex(of: .zai) {
            ordered.insert(.factory, at: zaiIndex)
            seen.insert(.factory)
        }

        if !seen.contains(.minimax), let zaiIndex = ordered.firstIndex(of: .zai) {
            let insertIndex = ordered.index(after: zaiIndex)
            ordered.insert(.minimax, at: insertIndex)
            seen.insert(.minimax)
        }

        for provider in UsageProvider.allCases where !seen.contains(provider.instanceID) {
            ordered.append(provider.instanceID)
        }

        for plugin in UserProviderPluginRegistry.all where !seen.contains(plugin.manifest.id) {
            ordered.append(plugin.manifest.id)
            seen.insert(plugin.manifest.id)
        }

        return ordered
    }
}
