import CodexBarCore
import Foundation
import ServiceManagement

extension SettingsStore {
    static let mergedOverviewSelectionEditedActiveProvidersKey = "mergedOverviewSelectionEditedActiveProviders"

    func setDefault<Value>(_ path: WritableKeyPath<SettingsDefaultsState, Value>, _ value: Value, key: String) {
        self.defaultsState[keyPath: path] = value
        self.userDefaults.set(value, forKey: key)
    }

    private func setOptionalDefault<Value>(
        _ path: WritableKeyPath<SettingsDefaultsState, Value?>,
        _ value: Value?,
        key: String)
    {
        self.defaultsState[keyPath: path] = value
        if let value {
            self.userDefaults.set(value, forKey: key)
        } else {
            self.userDefaults.removeObject(forKey: key)
        }
    }

    private func setCostDefault<Value: Equatable>(
        _ path: WritableKeyPath<SettingsDefaultsState, Value>,
        _ value: Value,
        key: String)
    {
        let changed = self.defaultsState[keyPath: path] != value
        self.setDefault(path, value, key: key)
        if changed { self.costUsageSettingsRevision &+= 1 }
    }

    private func setBackgroundFlag(
        _ path: WritableKeyPath<SettingsDefaultsState, Bool>,
        _ enabled: Bool,
        key: String,
        log: String? = nil)
    {
        self.setDefault(path, enabled, key: key)
        if let log {
            CodexBarLog.logger(LogCategories.settings).info(log, metadata: ["enabled": enabled ? "1" : "0"])
        }
        self.noteBackgroundWorkSettingsChanged()
    }

    func noteBackgroundWorkSettingsChanged() {
        self.backgroundWorkSettingsRevision &+= 1
    }

    var refreshFrequency: RefreshFrequency {
        get { self.defaultsState.refreshFrequency }
        set {
            let previousValue = self.defaultsState.refreshFrequency
            if newValue == .adaptiveAgentAware,
               previousValue != .adaptiveAgentAware,
               self.defaultsState.adaptiveActivityScanConsent == .declined
            {
                self.defaultsState.adaptiveActivityScanConsent = .undecided
                self.userDefaults.set(
                    AdaptiveActivityScanConsent.undecided.rawValue,
                    forKey: "adaptiveActivityScanConsent")
            }
            self.defaultsState.refreshFrequency = newValue
            self.userDefaults.set(newValue.rawValue, forKey: "refreshFrequency")
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var adaptiveActivityScanConsent: AdaptiveActivityScanConsent {
        get { self.defaultsState.adaptiveActivityScanConsent }
        set {
            self.defaultsState.adaptiveActivityScanConsent = newValue
            self.userDefaults.set(newValue.rawValue, forKey: "adaptiveActivityScanConsent")
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var adaptiveActivityScanningEnabled: Bool {
        self.refreshFrequency == .adaptiveAgentAware && self.adaptiveActivityScanConsent == .allowed
    }

    var shouldRequestAdaptiveActivityScanConsent: Bool {
        self.refreshFrequency == .adaptiveAgentAware && self.adaptiveActivityScanConsent == .undecided
    }

    var launchAtLogin: Bool {
        get { self.defaultsState.launchAtLogin }
        set {
            self.setDefault(\.launchAtLogin, newValue, key: "launchAtLogin")
            LaunchAtLoginManager.setEnabled(newValue)
        }
    }

    var debugDisableKeychainAccess: Bool {
        get { self.defaultsState.debugDisableKeychainAccess }
        set {
            self.setDefault(\.debugDisableKeychainAccess, newValue, key: "debugDisableKeychainAccess")
            Self.sharedDefaults?.set(newValue, forKey: "debugDisableKeychainAccess")
            self.keychainAccessPolicy.setDisabled(newValue)
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var debugFileLoggingEnabled: Bool {
        get { self.defaultsState.debugFileLoggingEnabled }
        set {
            self.setDefault(\.debugFileLoggingEnabled, newValue, key: "debugFileLoggingEnabled")
            CodexBarLog.setFileLoggingEnabled(newValue)
        }
    }

    var debugLogLevel: CodexBarLog.Level {
        get { CodexBarLog.parseLevel(self.defaultsState.debugLogLevelRaw) ?? .verbose }
        set {
            self.setDefault(\.debugLogLevelRaw, newValue.rawValue, key: "debugLogLevel")
            CodexBarLog.setLogLevel(newValue)
        }
    }

    var debugKeepCLISessionsAlive: Bool {
        get { self.defaultsState.debugKeepCLISessionsAlive }
        set { self.setBackgroundFlag(\.debugKeepCLISessionsAlive, newValue, key: "debugKeepCLISessionsAlive") }
    }

    var isVerboseLoggingEnabled: Bool {
        self.debugLogLevel.rank <= CodexBarLog.Level.verbose.rank
    }

    var statusChecksEnabled: Bool {
        get { self.defaultsState.statusChecksEnabled }
        set { self.setBackgroundFlag(\.statusChecksEnabled, newValue, key: "statusChecksEnabled") }
    }

    var sessionQuotaNotificationsEnabled: Bool {
        get { self.defaultsState.sessionQuotaNotificationsEnabled }
        set {
            self.setBackgroundFlag(
                \.sessionQuotaNotificationsEnabled, newValue, key: "sessionQuotaNotificationsEnabled")
        }
    }

    var quotaWarningNotificationsEnabled: Bool {
        get { self.defaultsState.quotaWarningNotificationsEnabled }
        set {
            self.setBackgroundFlag(
                \.quotaWarningNotificationsEnabled, newValue, key: "quotaWarningNotificationsEnabled")
        }
    }

    var predictivePaceWarningNotificationsEnabled: Bool {
        get { self.defaultsState.predictivePaceWarningNotificationsEnabled }
        set {
            guard self.defaultsState.predictivePaceWarningNotificationsEnabled != newValue else { return }
            self.setBackgroundFlag(
                \.predictivePaceWarningNotificationsEnabled,
                newValue,
                key: "predictivePaceWarningNotificationsEnabled")
        }
    }

    var quotaWarningThresholds: [Int] {
        get { self.defaultsState.quotaWarningThresholdsRaw }
        set {
            let sanitized = QuotaWarningThresholds.sanitized(newValue)
            guard self.quotaWarningThresholds != sanitized
                || self.quotaWarningThresholds(.session) != sanitized
                || self.quotaWarningThresholds(.weekly) != sanitized else { return }
            self.defaultsState.quotaWarningThresholdsRaw = sanitized
            self.defaultsState.quotaWarningSessionThresholdsRaw = sanitized
            self.defaultsState.quotaWarningWeeklyThresholdsRaw = sanitized
            self.userDefaults.set(sanitized, forKey: "quotaWarningThresholds")
            self.userDefaults.set(sanitized, forKey: "quotaWarningSessionThresholds")
            self.userDefaults.set(sanitized, forKey: "quotaWarningWeeklyThresholds")
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    func quotaWarningThresholds(_ window: QuotaWarningWindow) -> [Int] {
        window == .session ? self.defaultsState.quotaWarningSessionThresholdsRaw
            : self.defaultsState.quotaWarningWeeklyThresholdsRaw
    }

    func setQuotaWarningThresholds(_ window: QuotaWarningWindow, thresholds: [Int]) {
        let sanitized = QuotaWarningThresholds.sanitized(thresholds)
        guard self.quotaWarningThresholds(window) != sanitized else { return }
        switch window {
        case .session:
            self.setDefault(\.quotaWarningSessionThresholdsRaw, sanitized, key: "quotaWarningSessionThresholds")
        case .weekly:
            self.setDefault(\.quotaWarningWeeklyThresholdsRaw, sanitized, key: "quotaWarningWeeklyThresholds")
        }
        self.noteBackgroundWorkSettingsChanged()
    }

    func quotaWarningWindowEnabled(_ window: QuotaWarningWindow) -> Bool {
        window == .session ? self.defaultsState.quotaWarningSessionEnabled : self.defaultsState
            .quotaWarningWeeklyEnabled
    }

    func setQuotaWarningWindowEnabled(_ window: QuotaWarningWindow, enabled: Bool) {
        switch window {
        case .session:
            self.setDefault(\.quotaWarningSessionEnabled, enabled, key: "quotaWarningSessionEnabled")
        case .weekly:
            self.setDefault(\.quotaWarningWeeklyEnabled, enabled, key: "quotaWarningWeeklyEnabled")
        }
        self.noteBackgroundWorkSettingsChanged()
    }

    var quotaWarningSoundEnabled: Bool {
        get { self.defaultsState.quotaWarningSoundEnabled }
        set { self.setBackgroundFlag(\.quotaWarningSoundEnabled, newValue, key: "quotaWarningSoundEnabled") }
    }

    var quotaWarningOnScreenAlertEnabled: Bool {
        get { self.defaultsState.quotaWarningOnScreenAlertEnabled }
        set { self.setDefault(\.quotaWarningOnScreenAlertEnabled, newValue, key: "quotaWarningOnScreenAlertEnabled") }
    }

    var quotaWarningMarkersVisible: Bool {
        get { self.defaultsState.quotaWarningMarkersVisible }
        set { self.setDefault(\.quotaWarningMarkersVisible, newValue, key: "quotaWarningMarkersVisible") }
    }

    var paceVisible: Bool {
        get { self.defaultsState.paceVisible }
        set { self.setDefault(\.paceVisible, newValue, key: "paceVisible") }
    }

    var weeklyProgressWorkDays: Int? {
        get { self.defaultsState.weeklyProgressWorkDays }
        set { self.setOptionalDefault(\.weeklyProgressWorkDays, newValue, key: "weeklyProgressWorkDays") }
    }

    var workdayTickAppearance: WorkdayTickAppearance {
        get { WorkdayTickAppearance(rawValue: self.defaultsState.workdayTickAppearanceRaw) ?? .subtle }
        set { self.setDefault(\.workdayTickAppearanceRaw, newValue.rawValue, key: "workdayTickAppearance") }
    }

    var highlightMenuCardsOnHover: Bool {
        get { self.defaultsState.highlightMenuCardsOnHover }
        set { self.setDefault(\.highlightMenuCardsOnHover, newValue, key: "highlightMenuCardsOnHover") }
    }

    var menuBarDisplayMode: MenuBarDisplayMode {
        get { MenuBarDisplayMode(rawValue: self.defaultsState.menuBarDisplayModeRaw) ?? .percent }
        set { self.setDefault(\.menuBarDisplayModeRaw, newValue.rawValue, key: "menuBarDisplayMode") }
    }

    var kiroMenuBarDisplayMode: KiroMenuBarDisplayMode {
        get { KiroMenuBarDisplayMode(rawValue: self.defaultsState.kiroMenuBarDisplayModeRaw) ?? .automatic }
        set { self.setDefault(\.kiroMenuBarDisplayModeRaw, newValue.rawValue, key: "kiroMenuBarDisplayMode") }
    }

    var multiAccountMenuLayout: MultiAccountMenuLayout {
        get { MultiAccountMenuLayout(rawValue: self.defaultsState.multiAccountMenuLayoutRaw) ?? .segmented }
        set {
            self.setDefault(\.multiAccountMenuLayoutRaw, newValue.rawValue, key: "multiAccountMenuLayout")
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var historicalTrackingEnabled: Bool {
        get { self.defaultsState.historicalTrackingEnabled }
        set { self.setBackgroundFlag(\.historicalTrackingEnabled, newValue, key: "historicalTrackingEnabled") }
    }

    var menuBarMetricPreferencesRaw: [String: String] {
        get { self.defaultsState.menuBarMetricPreferencesRaw }
        set { self.setDefault(\.menuBarMetricPreferencesRaw, newValue, key: "menuBarMetricPreferences") }
    }

    var menuBarLayout: MenuBarLayout {
        get {
            self.defaultsState.storedMenuBarLayout ?? MenuBarLayout.migrated(
                displayMode: self.menuBarDisplayMode,
                metricPreference: .automatic,
                resetTimeDisplayStyle: self.resetTimeDisplayStyle)
        }
        set {
            self.defaultsState.storedMenuBarLayout = newValue
            self.persistMenuBarLayout(newValue)
        }
    }

    var menuBarLayoutConditionals: [MenuBarLayoutConditional] {
        get { self.defaultsState.menuBarLayoutConditionals }
        set {
            self.defaultsState.menuBarLayoutConditionals = newValue
            self.persistMenuBarLayoutConditionals()
        }
    }

    func removeMenuBarLayoutConditional(id: UUID) {
        self.menuBarLayoutConditionals.removeAll { $0.id == id }
        if let stored = self.defaultsState.storedMenuBarLayout,
           let stripped = stored.removingConditional(id: id)
        {
            self.menuBarLayout = stripped
        }
        for (key, layout) in self.defaultsState.menuBarLayoutOverridesRaw {
            guard let stripped = layout.removingConditional(id: id) else { continue }
            self.defaultsState.menuBarLayoutOverridesRaw[key] = stripped
        }
        self.persistMenuBarLayoutOverrides()
    }

    var menuBarLayoutOverrides: [UsageProvider: MenuBarLayout] {
        Dictionary(uniqueKeysWithValues: self.defaultsState.menuBarLayoutOverridesRaw.compactMap { key, value in
            UsageProvider(rawValue: key).map { ($0, value) }
        })
    }

    func menuBarLayout(for provider: UsageProvider) -> MenuBarLayout {
        self.menuBarLayoutResolution(for: provider).layout
    }

    func menuBarLayoutForGlobalEditing(representativeProvider: UsageProvider?) -> MenuBarLayout {
        if let stored = self.defaultsState.storedMenuBarLayout {
            return stored
        }
        guard let representativeProvider else { return self.menuBarLayout }
        return self.menuBarLayoutResolution(for: representativeProvider).layout
    }

    func menuBarLayoutResolution(for provider: UsageProvider) -> MenuBarLayoutResolution {
        if let override = self.defaultsState.menuBarLayoutOverridesRaw[provider.rawValue] {
            return .stored(override)
        }
        if let stored = self.defaultsState.storedMenuBarLayout {
            return .stored(stored)
        }
        return .legacy(
            displayMode: self.menuBarDisplayMode,
            metricPreference: self.menuBarMetricPreference(for: provider),
            resetTimeDisplayStyle: self.resetTimeDisplayStyle,
            provider: provider)
    }

    func menuBarLayout(forPlugin instanceID: ProviderInstanceID) -> MenuBarLayout {
        // Preserve every saved plugin layout, including the percentage-only default saved in 0.82.0.
        self.defaultsState.menuBarLayoutOverridesRaw[instanceID.rawValue] ?? self.menuBarLayout
    }

    func setMenuBarLayout(_ layout: MenuBarLayout, forInstanceID instanceID: ProviderInstanceID) {
        self.defaultsState.menuBarLayoutOverridesRaw[instanceID.rawValue] = layout
        self.persistMenuBarLayoutOverrides()
    }

    func setMenuBarLayout(_ layout: MenuBarLayout, for provider: UsageProvider?) {
        if let provider {
            self.setMenuBarLayout(layout, forInstanceID: provider.instanceID)
        } else {
            self.menuBarLayout = layout
        }
    }

    func removeMenuBarLayoutOverride(for provider: UsageProvider) {
        self.removeMenuBarLayoutOverride(forInstanceID: provider.instanceID)
    }

    func removeMenuBarLayoutOverride(forInstanceID instanceID: ProviderInstanceID) {
        guard self.defaultsState.menuBarLayoutOverridesRaw.removeValue(forKey: instanceID.rawValue) != nil
        else { return }
        self.persistMenuBarLayoutOverrides()
    }

    var menuBarLayoutSize: MenuBarLayoutSize {
        get { MenuBarLayoutSize(rawValue: self.defaultsState.menuBarLayoutSizeRaw) ?? .regular }
        set { self.setDefault(\.menuBarLayoutSizeRaw, newValue.rawValue, key: "menuBarLayoutSize") }
    }

    var menuBarLayoutGap: MenuBarLayoutGap {
        get { MenuBarLayoutGap(rawValue: self.defaultsState.menuBarLayoutGapRaw) ?? .regular }
        set { self.setDefault(\.menuBarLayoutGapRaw, newValue.rawValue, key: "menuBarLayoutGap") }
    }

    /// User-tunable vertical nudge for the menu bar title, clamped to -20...20.
    /// Positive moves content up, negative moves it down; 0 keeps the optical default.
    var menuBarLayoutVerticalAdjustment: Int {
        get { self.defaultsState.menuBarLayoutVerticalAdjustment }
        set {
            let clamped = max(-20, min(20, newValue))
            self.setDefault(\.menuBarLayoutVerticalAdjustment, clamped, key: "menuBarLayoutVerticalAdjustment")
        }
    }

    private func persistMenuBarLayout(_ layout: MenuBarLayout) {
        guard let blobs = try? MenuBarLayoutPersistence.encoded(layout) else { return }
        self.userDefaults.set(blobs.current, forKey: MenuBarLayoutUserDefaultsKey.layoutCurrent)
        self.userDefaults.set(blobs.v7, forKey: MenuBarLayoutUserDefaultsKey.layoutV7)
        self.userDefaults.set(blobs.v6, forKey: MenuBarLayoutUserDefaultsKey.layoutV6)
        self.userDefaults.set(blobs.v5, forKey: MenuBarLayoutUserDefaultsKey.layoutV5)
        self.userDefaults.set(blobs.v4, forKey: MenuBarLayoutUserDefaultsKey.layoutV4)
        self.userDefaults.set(blobs.v3, forKey: MenuBarLayoutUserDefaultsKey.layoutV3)
        self.userDefaults.set(blobs.released, forKey: MenuBarLayoutUserDefaultsKey.layoutReleased)
        self.userDefaults.set(blobs.legacy, forKey: MenuBarLayoutUserDefaultsKey.layout)
    }

    private func persistMenuBarLayoutConditionals() {
        guard let blobs = try? MenuBarLayoutPersistence
            .encodedLibrary(self.defaultsState.menuBarLayoutConditionals)
        else { return }
        self.userDefaults.set(blobs.current, forKey: MenuBarLayoutUserDefaultsKey.conditionalsCurrent)
        self.userDefaults.set(blobs.v7, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV7)
        self.userDefaults.set(blobs.v6, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV6)
        self.userDefaults.set(blobs.v5, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV5)
        self.userDefaults.set(blobs.v4, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV4)
        self.userDefaults.set(blobs.v3, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV3)
        self.userDefaults.set(blobs.released, forKey: MenuBarLayoutUserDefaultsKey.conditionalsReleased)
        self.userDefaults.set(blobs.legacy, forKey: MenuBarLayoutUserDefaultsKey.conditionals)
    }

    private func persistMenuBarLayoutOverrides() {
        guard let blobs = try? MenuBarLayoutPersistence.encodedOverrides(self.defaultsState.menuBarLayoutOverridesRaw)
        else { return }
        self.userDefaults.set(blobs.current, forKey: MenuBarLayoutUserDefaultsKey.overridesCurrent)
        self.userDefaults.set(blobs.v7, forKey: MenuBarLayoutUserDefaultsKey.overridesV7)
        self.userDefaults.set(blobs.v6, forKey: MenuBarLayoutUserDefaultsKey.overridesV6)
        self.userDefaults.set(blobs.v5, forKey: MenuBarLayoutUserDefaultsKey.overridesV5)
        self.userDefaults.set(blobs.v4, forKey: MenuBarLayoutUserDefaultsKey.overridesV4)
        self.userDefaults.set(blobs.v3, forKey: MenuBarLayoutUserDefaultsKey.overridesV3)
        self.userDefaults.set(blobs.released, forKey: MenuBarLayoutUserDefaultsKey.overridesReleased)
        self.userDefaults.set(blobs.legacy, forKey: MenuBarLayoutUserDefaultsKey.overrides)
    }

    var copilotIconSecondaryWindowIDRaw: String {
        get { self.defaultsState.copilotIconSecondaryWindowIDRaw }
        set { self.setDefault(\.copilotIconSecondaryWindowIDRaw, newValue, key: "copilotIconSecondaryWindowID") }
    }

    var costUsageEnabled: Bool {
        get { self.defaultsState.costUsageEnabled }
        set {
            self.setCostDefault(\.costUsageEnabled, newValue, key: "tokenCostUsageEnabled")
            if newValue {
                self.pinCostUsageBucketTimeZoneIfNeeded()
            }
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var codexLocalSessionCostLedgerEnabled: Bool {
        get { self.defaultsState.codexLocalSessionCostLedgerEnabled }
        set {
            self.setBackgroundFlag(
                \.codexLocalSessionCostLedgerEnabled, newValue, key: "codexLocalSessionCostLedgerEnabled")
        }
    }

    /// Opt-in (default off, #3273): include the machine-local OpenCode database beside the
    /// ambient Codex token-cost history as "OpenCode local" recorded rows. Scoped or
    /// managed CODEX_HOME scans and the Spend Dashboard never include it.
    var openCodeLocalHistoryEnabled: Bool {
        get { self.defaultsState.openCodeLocalHistoryEnabled }
        set {
            self.setCostDefault(\.openCodeLocalHistoryEnabled, newValue, key: "openCodeLocalHistoryEnabled")
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var costUsageHistoryDays: Int {
        get { self.costReportingPeriod.days(now: Date(), calendar: self.costUsageBucketCalendar) }
        set { self.costReportingPeriod = .rolling(days: max(1, min(365, newValue))) }
    }

    var costReportingPeriod: CostReportingPeriod {
        get { self.defaultsState.costReportingPeriod }
        set {
            guard self.defaultsState.costReportingPeriod != newValue else { return }
            self.defaultsState.costReportingPeriod = newValue
            self.userDefaults.set(newValue.rawValue, forKey: CostReportingPeriod.defaultsKey)
            self.costUsageSettingsRevision &+= 1
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var costUsageBucketTimeZoneIdentifier: String {
        get { self.defaultsState.costUsageBucketTimeZoneIdentifier }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = CostUsageBucketTimeZone.isValidIdentifier(trimmed) ? trimmed : ""
            self.setCostDefault(\.costUsageBucketTimeZoneIdentifier, normalized, key: "tokenCostUsageBucketTimeZone")
        }
    }

    var costUsageBucketCalendar: Calendar {
        CostUsageBucketTimeZone.calendar(identifier: self.costUsageBucketTimeZoneIdentifier)
    }

    var openCodexUsageLogsEnabled: Bool {
        get { self.defaultsState.openCodexUsageLogsEnabled }
        set {
            self.setCostDefault(\.openCodexUsageLogsEnabled, newValue, key: "openCodexUsageLogsEnabled")
        }
    }

    var hideNativeCodexCostWhenOpenCodexPresent: Bool {
        get { self.defaultsState.hideNativeCodexCostWhenOpenCodexPresent }
        set {
            self.setCostDefault(
                \.hideNativeCodexCostWhenOpenCodexPresent,
                newValue,
                key: "hideNativeCodexCostWhenOpenCodexPresent")
        }
    }

    var spendDashboardHiddenSourceIDs: [String] {
        get { self.defaultsState.spendDashboardHiddenSourceIDs }
        set {
            let normalized = Array(Set(newValue.filter { !$0.isEmpty })).sorted()
            self.setCostDefault(\.spendDashboardHiddenSourceIDs, normalized, key: "spendDashboardHiddenSourceIDs")
        }
    }

    func pinCostUsageBucketTimeZoneIfNeeded() {
        guard self.costUsageBucketTimeZoneIdentifier.isEmpty else { return }
        self.costUsageBucketTimeZoneIdentifier = CostUsageBucketTimeZone.pinIdentifier()
    }

    var costSummaryDisplayStyleRaw: String {
        get { self.defaultsState.costSummaryDisplayStyleRaw }
        set { self.setDefault(\.costSummaryDisplayStyleRaw, newValue, key: "costSummaryDisplayStyle") }
    }

    var costSummaryDisplayStyle: CostSummaryDisplayStyle {
        get { CostSummaryDisplayStyle(rawValue: self.costSummaryDisplayStyleRaw) ?? .both }
        set { self.costSummaryDisplayStyleRaw = newValue.rawValue }
    }

    var menuBarShowsHighestUsage: Bool {
        get { self.unifiedIconSource == .highestUsage }
        set { self.unifiedIconSource = newValue ? .highestUsage : .currentSelection }
    }

    var unifiedIconSource: UnifiedIconSource {
        get {
            self.defaultsState.unifiedIconSourceRaw.flatMap(UnifiedIconSource.init(rawValue:))
                ?? (self.defaultsState.menuBarShowsHighestUsage ? .highestUsage : .currentSelection)
        }
        set {
            self.setDefault(\.unifiedIconSourceRaw, newValue.rawValue, key: "unifiedIconSource")
            self.setDefault(\.menuBarShowsHighestUsage, newValue == .highestUsage, key: "menuBarShowsHighestUsage")
        }
    }

    var claudeOAuthKeychainPromptMode: ClaudeOAuthKeychainPromptMode {
        get {
            let raw = self.defaultsState.claudeOAuthKeychainPromptModeRaw
            return ClaudeOAuthKeychainPromptMode(rawValue: raw ?? "") ?? .onlyOnUserAction
        }
        set {
            self.setOptionalDefault(
                \.claudeOAuthKeychainPromptModeRaw,
                newValue.rawValue,
                key: "claudeOAuthKeychainPromptMode")
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var claudeOAuthKeychainReadStrategy: ClaudeOAuthKeychainReadStrategy {
        get {
            guard let raw = self.defaultsState.claudeOAuthKeychainReadStrategyRaw else {
                return .securityFramework
            }
            let strategy = ClaudeOAuthKeychainReadStrategy(rawValue: raw) ?? .securityFramework
            return strategy == .securityCLIExperimental ? .securityFramework : strategy
        }
        set {
            self.setOptionalDefault(
                \.claudeOAuthKeychainReadStrategyRaw,
                newValue.rawValue,
                key: "claudeOAuthKeychainReadStrategy")
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    /// Explicit opt-in for reading Claude Code's own Keychain item (#2634). Feeds
    /// `ClaudeOAuthDirectKeychainReadConsent`, the single consent source behind
    /// `ClaudeOAuthCredentialsStore.keychainAccessAllowed`.
    var claudeOAuthDirectKeychainReadAllowed: Bool {
        get { self.defaultsState.claudeOAuthDirectKeychainReadAllowed }
        set {
            let wasAllowed = self.defaultsState.claudeOAuthDirectKeychainReadAllowed
            self.setDefault(
                \.claudeOAuthDirectKeychainReadAllowed,
                newValue,
                key: ClaudeOAuthDirectKeychainReadConsent.userDefaultsKey)
            CodexBarLog.logger(LogCategories.settings).info(
                "Claude direct Keychain read consent updated",
                metadata: ["allowed": newValue ? "1" : "0"])
            if wasAllowed, !newValue {
                // Revoking consent must also revoke what consent obtained: credentials copied from Claude
                // Code's Keychain while consent was on live in CodexBar's memory and Keychain caches, and
                // those caches are consulted before the direct-read gate. Advance the global revocation epoch
                // before dropping the active cache so previously used profile caches also fail closed on lookup
                // (CodexBar-owned state only — Claude Code's item is untouched).
                ClaudeOAuthCredentialsStore.revokeDirectKeychainReadConsent()
            }
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var claudeOAuthPromptFreeCredentialsEnabled: Bool {
        get { self.claudeOAuthKeychainPromptMode == .never }
        set {
            self.claudeOAuthKeychainReadStrategy = .securityFramework
            if newValue {
                self.claudeOAuthKeychainPromptMode = .never
            } else if self.claudeOAuthKeychainPromptMode == .never {
                self.claudeOAuthKeychainPromptMode = .onlyOnUserAction
            }
        }
    }

    var copilotBudgetExtrasEnabled: Bool {
        get { self.defaultsState.copilotBudgetExtrasEnabled }
        set {
            self.setBackgroundFlag(
                \.copilotBudgetExtrasEnabled,
                newValue,
                key: "copilotBudgetExtrasEnabled",
                log: "Copilot budget extras updated")
        }
    }

    var copilotSeatCreditEntitlementRaw: String {
        get { self.defaultsState.copilotSeatCreditEntitlementRaw }
        set {
            self.setDefault(\.copilotSeatCreditEntitlementRaw, newValue, key: "copilotSeatCreditEntitlement")
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var claudeWebExtrasEnabled: Bool {
        get { self.defaultsState.claudeWebExtrasEnabledRaw }
        set {
            self.setBackgroundFlag(
                \.claudeWebExtrasEnabledRaw,
                newValue,
                key: "claudeWebExtrasEnabled",
                log: "Claude web extras updated")
        }
    }

    var showOptionalCreditsAndExtraUsage: Bool {
        get { self.defaultsState.showOptionalCreditsAndExtraUsage }
        set {
            self.setDefault(\.showOptionalCreditsAndExtraUsage, newValue, key: "showOptionalCreditsAndExtraUsage")
            // This flag also controls ProviderFetchContext.includeOptionalUsage, so it is not display-only.
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    var claudeDailyRoutinesUsageVisible: Bool {
        get { self.defaultsState.claudeDailyRoutinesUsageVisible }
        set { self.setDefault(\.claudeDailyRoutinesUsageVisible, newValue, key: "claudeDailyRoutinesUsageVisible") }
    }

    var codexSparkUsageVisible: Bool {
        get { self.defaultsState.codexSparkUsageVisible }
        set { self.setDefault(\.codexSparkUsageVisible, newValue, key: "codexSparkUsageVisible") }
    }

    var codexExternalOAuthSourcesAllowed: Bool {
        get { self.defaultsState.codexExternalOAuthSourcesAllowed }
        set {
            self.setBackgroundFlag(
                \.codexExternalOAuthSourcesAllowed, newValue, key: "codexExternalOAuthSourcesAllowed")
        }
    }

    var openAIWebAccessEnabled: Bool {
        get { self.defaultsState.openAIWebAccessEnabled }
        set {
            self.setBackgroundFlag(
                \.openAIWebAccessEnabled,
                newValue,
                key: "openAIWebAccessEnabled",
                log: "OpenAI web access updated")
        }
    }

    var openAIWebBatterySaverEnabled: Bool {
        get { self.defaultsState.openAIWebBatterySaverEnabled }
        set {
            self.setBackgroundFlag(
                \.openAIWebBatterySaverEnabled,
                newValue,
                key: "openAIWebBatterySaverEnabled",
                log: "OpenAI web battery saver updated")
        }
    }

    var backgroundWorkLowPowerModePreference: LowPowerModePreference {
        get { self.defaultsState.backgroundWorkLowPowerModePreference }
        set {
            self.defaultsState.backgroundWorkLowPowerModePreference = newValue
            self.userDefaults.set(newValue.rawValue, forKey: "backgroundWorkLowPowerModePreference")
            CodexBarLog.logger(LogCategories.settings).info(
                "Background work low power mode preference updated",
                metadata: ["preference": newValue.rawValue])
            self.noteBackgroundWorkSettingsChanged()
        }
    }

    /// Resolves `backgroundWorkLowPowerModePreference` against the live system Low Power Mode state
    /// when the preference is `.automatic`.
    var backgroundWorkLowPowerModeEnabled: Bool {
        switch self.backgroundWorkLowPowerModePreference {
        case .off: false
        case .on: true
        case .automatic: ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    var effectiveOpenAIWebBatterySaverEnabled: Bool {
        self.openAIWebBatterySaverEnabled || self.backgroundWorkLowPowerModeEnabled
    }

    var providerStorageFootprintsEnabled: Bool {
        get { self.defaultsState.providerStorageFootprintsEnabled }
        set {
            self.setBackgroundFlag(
                \.providerStorageFootprintsEnabled,
                newValue,
                key: "providerStorageFootprintsEnabled",
                log: "Provider storage footprints updated")
        }
    }

    var jetbrainsIDEBasePath: String {
        get { self.defaultsState.jetbrainsIDEBasePath }
        set { self.setDefault(\.jetbrainsIDEBasePath, newValue, key: "jetbrainsIDEBasePath") }
    }

    var mergedOverviewLayout: MergedOverviewLayout {
        get { MergedOverviewLayout(rawValue: self.defaultsState.mergedOverviewLayoutRaw) ?? .detailed }
        set { self.setDefault(\.mergedOverviewLayoutRaw, newValue.rawValue, key: "mergedOverviewLayout") }
    }

    var mergeIconStackedTopProviderRaw: String? {
        get { self.defaultsState.mergeIconStackedTopProviderRaw }
        set { self.setOptionalDefault(\.mergeIconStackedTopProviderRaw, newValue, key: "mergeIconStackedTopProvider") }
    }

    var mergeIconStackedBottomProviderRaw: String? {
        get { self.defaultsState.mergeIconStackedBottomProviderRaw }
        set { self.setOptionalDefault(
            \.mergeIconStackedBottomProviderRaw,
            newValue,
            key: "mergeIconStackedBottomProvider") }
    }

    var mergedOverviewSelectedProviders: [ProviderInstanceID] {
        get {
            Self.normalizeProviders(
                self.defaultsState.mergedOverviewSelectedProvidersRaw.compactMap(ProviderInstanceID.init(rawValue:)),
                maxCount: Self.mergedOverviewProviderLimit)
        }
        set {
            let normalized = Self.normalizeProviders(newValue, maxCount: Self.mergedOverviewProviderLimit)
            self.setDefault(
                \.mergedOverviewSelectedProvidersRaw,
                normalized.map(\.rawValue),
                key: "mergedOverviewSelectedProviders")
        }
    }

    private func mergedOverviewSelectionApplies(to activeProviders: [ProviderInstanceID]) -> Bool {
        guard let edited = self.userDefaults.array(
            forKey: Self.mergedOverviewSelectionEditedActiveProvidersKey) as? [String] else { return false }
        return Set(edited) == Set(activeProviders.map(\.rawValue))
    }

    private func clearMergedOverviewSelectionPreference() {
        self.defaultsState.mergedOverviewSelectedProvidersRaw = []
        self.userDefaults.removeObject(forKey: "mergedOverviewSelectedProviders")
        self.userDefaults.removeObject(forKey: Self.mergedOverviewSelectionEditedActiveProvidersKey)
    }

    private func savedOverviewSelection(
        among active: [ProviderInstanceID], limit: Int) -> [ProviderInstanceID]?
    {
        guard self.userDefaults.object(forKey: "mergedOverviewSelectedProviders") != nil,
              active.count > limit || self.mergedOverviewSelectionApplies(to: active)
        else { return nil }

        let selected = Set(self.mergedOverviewSelectedProviders)
        return Array(active.filter(selected.contains).prefix(limit))
    }

    func resolvedMergedOverviewProviders(
        activeProviders: [ProviderInstanceID],
        maxVisibleProviders: Int = SettingsStore.mergedOverviewProviderLimit) -> [ProviderInstanceID]
    {
        guard maxVisibleProviders > 0 else { return [] }
        let active = Self.normalizeProviders(activeProviders)
        return self.savedOverviewSelection(among: active, limit: maxVisibleProviders)
            ?? Array(active.prefix(maxVisibleProviders))
    }

    @discardableResult
    func reconcileMergedOverviewSelectedProviders(
        activeProviders: [ProviderInstanceID],
        maxVisibleProviders: Int = SettingsStore.mergedOverviewProviderLimit) -> [ProviderInstanceID]
    {
        guard maxVisibleProviders > 0, !activeProviders.isEmpty else {
            self.clearMergedOverviewSelectionPreference()
            return []
        }
        let active = Self.normalizeProviders(activeProviders)
        guard let saved = self.savedOverviewSelection(among: active, limit: maxVisibleProviders) else {
            return Array(active.prefix(maxVisibleProviders))
        }
        if saved != self.mergedOverviewSelectedProviders {
            self.mergedOverviewSelectedProviders = saved
        }
        return saved
    }

    @discardableResult
    func setMergedOverviewProviderSelection(
        provider: ProviderInstanceID,
        isSelected: Bool,
        activeProviders: [ProviderInstanceID],
        maxVisibleProviders: Int = SettingsStore.mergedOverviewProviderLimit) -> [ProviderInstanceID]
    {
        guard maxVisibleProviders > 0 else {
            self.clearMergedOverviewSelectionPreference()
            return []
        }

        let normalizedActive = Self.normalizeProviders(activeProviders)
        let currentSelection = self.savedOverviewSelection(among: normalizedActive, limit: maxVisibleProviders)
            ?? Array(normalizedActive.prefix(maxVisibleProviders))
        guard normalizedActive.contains(provider) else { return currentSelection }
        var updatedSet = Set(currentSelection)

        if isSelected {
            guard updatedSet.contains(provider) || currentSelection.count < maxVisibleProviders else {
                return currentSelection
            }
            updatedSet.insert(provider)
        } else {
            updatedSet.remove(provider)
        }

        let updatedSelection = normalizedActive.filter(updatedSet.contains)
        self.mergedOverviewSelectedProviders = updatedSelection
        self.userDefaults.set(
            Set(normalizedActive.map(\.rawValue)).sorted(),
            forKey: Self.mergedOverviewSelectionEditedActiveProvidersKey)
        return updatedSelection
    }

    var appLanguage: String {
        get { self.defaultsState.appLanguageRaw ?? "" }
        set {
            let stored = newValue.isEmpty ? nil : newValue
            self.setOptionalDefault(\.appLanguageRaw, stored, key: "appLanguage")
            if self.userDefaults !== UserDefaults.standard {
                if let stored {
                    UserDefaults.standard.set(stored, forKey: "appLanguage")
                } else {
                    UserDefaults.standard.removeObject(forKey: "appLanguage")
                }
            }
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            resetCodexBarLocalizationCache()
        }
    }

    var debugLoadingPattern: LoadingPattern? {
        get { self.defaultsState.debugLoadingPatternRaw.flatMap(LoadingPattern.init(rawValue:)) }
        set { self.setOptionalDefault(\.debugLoadingPatternRaw, newValue?.rawValue, key: "debugLoadingPattern") }
    }

    var terminalApp: TerminalApp {
        get { TerminalApp(rawValue: self.defaultsState.terminalAppRaw ?? "") ?? .terminal }
        set { self.setOptionalDefault(\.terminalAppRaw, newValue.rawValue, key: "terminalApp") }
    }

    var agentSessionLabelStyle: AgentSessionLabelStyle {
        get { AgentSessionLabelStyle(rawValue: self.defaultsState.agentSessionLabelStyleRaw) ?? .project }
        set { self.setDefault(\.agentSessionLabelStyleRaw, newValue.rawValue, key: "agentSessionLabelStyle") }
    }

    var agentSessionsManualHosts: String {
        get { self.defaultsState.agentSessionsManualHosts }
        set { self.setDefault(\.agentSessionsManualHosts, newValue, key: "agentSessionsManualHosts") }
    }

    var preferredCurrencyCode: String {
        get { self.defaultsState.preferredCurrencyCode }
        set { self.setDefault(\.preferredCurrencyCode, newValue, key: "preferredCurrencyCode") }
    }
}

extension SettingsStore {
    private static func normalizeProviders(
        _ providers: [ProviderInstanceID],
        maxCount: Int? = nil) -> [ProviderInstanceID]
    {
        var seen: Set<ProviderInstanceID> = []
        var normalized: [ProviderInstanceID] = []
        for provider in providers where seen.insert(provider).inserted {
            normalized.append(provider)
            if let maxCount, normalized.count >= maxCount {
                break
            }
        }
        return normalized
    }
}
