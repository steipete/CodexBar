import AppKit
import CodexBarCore
import SwiftUI

@MainActor
struct DebugPane: View {
    @Bindable var settings: SettingsStore
    @Bindable var store: UsageStore
    @AppStorage("debugFileLoggingEnabled") private var debugFileLoggingEnabled = false
    @AppStorage(ProviderPluginRuntime.javaScriptCoreRollbackDefaultsKey)
    private var useJavaScriptCorePluginEngine = false
    // Provider-specific by design: debug probe, fetch, and error pickers historically start on Codex.
    @State private var currentLogProvider: UsageProvider = .codex
    @State private var currentFetchProvider: UsageProvider = .codex
    @State private var isLoadingLog = false
    @State private var logText: String = ""
    @State private var isConfirmingClearCostCache = false
    @State private var isClearingCostCache = false
    @State private var costCacheStatus: String?
    @State private var cookieCacheStatus: String?
    #if DEBUG
    @State private var currentErrorProvider: UsageProvider = .codex
    @State private var simulatedErrorText: String = """
    Simulated error for testing layout.
    Second line.
    Third line.
    Fourth line.
    """
    #endif

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 20) {
                SettingsSection(title: L("section_logging")) {
                    PreferenceToggleRow(
                        title: L("enable_file_logging"),
                        subtitle: String(format: L("enable_file_logging_subtitle"), CodexBarLog.fileLogURL.path),
                        binding: self.$debugFileLoggingEnabled)
                        .onChange(of: self.debugFileLoggingEnabled) { _, newValue in
                            if self.settings.debugFileLoggingEnabled != newValue {
                                self.settings.debugFileLoggingEnabled = newValue
                            }
                        }

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("verbosity_title"))
                                .font(.body)
                            Text(L("verbosity_subtitle"))
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Picker(L("Verbosity"), selection: self.$settings.debugLogLevel) {
                            ForEach(CodexBarLog.Level.allCases) { level in
                                Text(level.displayName).tag(level)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 160)
                    }

                    Button {
                        NSWorkspace.shared.open(CodexBarLog.fileLogURL)
                    } label: {
                        Label(L("open_log_file"), systemImage: "doc.text.magnifyingglass")
                    }
                    .controlSize(.small)
                }

                SettingsSection {
                    PreferenceToggleRow(
                        title: L("force_animation_next_refresh"),
                        subtitle: L("force_animation_next_refresh_subtitle"),
                        binding: self.$store.debugForceAnimation)
                }

                SettingsSection(title: L("Provider Plugins")) {
                    PreferenceToggleRow(
                        title: L("use_javascriptcore_plugin_engine"),
                        subtitle: L("use_javascriptcore_plugin_engine_subtitle"),
                        binding: self.$useJavaScriptCorePluginEngine)
                }

                SettingsSection(
                    title: L("section_loading_animations"),
                    caption: L("loading_animations_caption"))
                {
                    Picker(L("Animation pattern"), selection: self.$settings.debugLoadingPattern) {
                        Text(L("animation_random_default")).tag(nil as LoadingPattern?)
                        ForEach(LoadingPattern.allCases) { pattern in
                            Text(pattern.displayName).tag(Optional(pattern))
                        }
                    }
                    .pickerStyle(.radioGroup)

                    Button(L("replay_selected_animation")) {
                        self.replaySelectedAnimation()
                    }
                    .keyboardShortcut(.defaultAction)

                    Button {
                        NotificationCenter.default.post(name: .codexbarDebugBlinkNow, object: nil)
                    } label: {
                        Label(L("blink_now"), systemImage: "eyes")
                    }
                    .controlSize(.small)
                }

                SettingsSection(
                    title: L("section_probe_logs"),
                    caption: L("probe_logs_caption"))
                {
                    self.providerPicker(Self.probeLogProviders, selection: self.$currentLogProvider)
                        .pickerStyle(.segmented)
                        .frame(width: 460)

                    HStack(spacing: 12) {
                        Button { self.loadLog(self.currentLogProvider) } label: {
                            Label(L("fetch_log"), systemImage: "arrow.clockwise")
                        }
                        .disabled(self.isLoadingLog)

                        Button { copySettingsText(self.logText) } label: {
                            Label(L("copy"), systemImage: "doc.on.doc")
                        }
                        .disabled(self.logText.isEmpty)

                        Button { self.saveLog(self.currentLogProvider) } label: {
                            Label(L("save_to_file"), systemImage: "externaldrive.badge.plus")
                        }
                        .disabled(self.isLoadingLog && self.logText.isEmpty)

                        // Provider-specific by design: only Claude exposes the raw parser dump diagnostic.
                        if self.currentLogProvider == .claude {
                            Button { self.loadClaudeDump() } label: {
                                Label(L("load_parse_dump"), systemImage: "doc.text.magnifyingglass")
                            }
                            .disabled(self.isLoadingLog)
                        }
                    }

                    Button {
                        self.settings.runInitialProviderDetectionIfNeeded(force: true)
                        self.loadLog(self.currentLogProvider)
                    } label: {
                        Label(L("rerun_provider_autodetect"), systemImage: "dot.radiowaves.left.and.right")
                    }
                    .controlSize(.small)

                    ZStack(alignment: .topLeading) {
                        self.logPanel(self.displayedLog, minHeight: 160, maxHeight: 220)

                        if self.isLoadingLog {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                                .padding()
                        }
                    }
                }

                SettingsSection(
                    title: L("section_fetch_strategy"),
                    caption: L("fetch_strategy_caption"))
                {
                    self.providerPicker(Self.fetchStrategyProviders, selection: self.$currentFetchProvider)
                        .pickerStyle(.menu)
                        .frame(width: 240)

                    self.logPanel(
                        self.fetchAttemptsText(for: self.currentFetchProvider),
                        minHeight: 120,
                        maxHeight: 220)
                }

                if !self.settings.debugDisableKeychainAccess {
                    SettingsSection(
                        title: L("section_openai_cookies"),
                        caption: L("openai_cookies_caption"))
                    {
                        HStack(spacing: 12) {
                            Button {
                                copySettingsText(self.store.openAIDashboardCookieImportDebugLog ?? "")
                            } label: {
                                Label(L("copy"), systemImage: "doc.on.doc")
                            }
                            .disabled((self.store.openAIDashboardCookieImportDebugLog ?? "").isEmpty)
                        }

                        let log = self.store.openAIDashboardCookieImportDebugLog ?? ""
                        self.logPanel(log.isEmpty ? L("no_log_yet") : log, minHeight: 120, maxHeight: 180)
                    }
                }

                SettingsSection(
                    title: L("section_caches"),
                    caption: L("caches_caption"))
                {
                    HStack(spacing: 12) {
                        Button {
                            self.isConfirmingClearCostCache = true
                        } label: {
                            Label(L("clear_cost_cache"), systemImage: "trash")
                        }
                        .disabled(!self.canClearCostCache)
                        .alert(L("clear_cost_cache_confirmation"), isPresented: self.$isConfirmingClearCostCache) {
                            Button(L("clear_cost_cache"), role: .destructive) {
                                Task { await self.clearCostCache() }
                            }
                            .disabled(!self.canClearCostCache)
                            Button(L("cancel"), role: .cancel) {}
                        } message: {
                            Text(L("clear_cost_cache_warning"))
                        }

                        if let status = self.costCacheStatus {
                            Text(status)
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    HStack(spacing: 12) {
                        Button {
                            self.clearCookieCache()
                        } label: {
                            Label(L("clear_cookie_cache"), systemImage: "trash")
                        }

                        if let status = self.cookieCacheStatus {
                            Text(status)
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                SettingsSection(
                    title: L("section_notifications"),
                    caption: L("notifications_caption"))
                {
                    self.providerPicker(Self.notificationSimulationProviders, selection: self.$currentLogProvider)
                        .pickerStyle(.segmented)
                        .frame(width: 240)

                    HStack(spacing: 12) {
                        Button {
                            self.postSessionNotification(.depleted, provider: self.currentLogProvider)
                        } label: {
                            Label(L("post_depleted"), systemImage: "bell.badge")
                        }
                        .controlSize(.small)

                        Button {
                            self.postSessionNotification(.restored, provider: self.currentLogProvider)
                        } label: {
                            Label(L("post_restored"), systemImage: "bell")
                        }
                        .controlSize(.small)
                    }
                }

                SettingsSection(
                    title: L("section_cli_sessions"),
                    caption: L("cli_sessions_caption"))
                {
                    PreferenceToggleRow(
                        title: L("keep_cli_sessions_alive"),
                        subtitle: L("keep_cli_sessions_alive_subtitle"),
                        binding: self.$settings.debugKeepCLISessionsAlive)

                    Button {
                        Task {
                            await CLIProbeSessionResetter.resetAll()
                        }
                    } label: {
                        Label(L("reset_cli_sessions"), systemImage: "arrow.counterclockwise")
                    }
                    .controlSize(.small)
                }

                #if DEBUG
                SettingsSection(
                    title: L("section_error_simulation"),
                    caption: L("error_simulation_caption"))
                {
                    self.providerPicker(Self.errorSimulationProviders, selection: self.$currentErrorProvider)
                        .pickerStyle(.segmented)
                        .frame(width: 360)

                    TextField(L("Simulated error text"), text: self.$simulatedErrorText, axis: .vertical)
                        .lineLimit(4)

                    HStack(spacing: 12) {
                        Button {
                            self.store._setErrorForTesting(
                                self.simulatedErrorText,
                                provider: self.currentErrorProvider)
                        } label: {
                            Label(L("set_menu_error"), systemImage: "exclamationmark.triangle")
                        }
                        .controlSize(.small)

                        Button {
                            self.store._setErrorForTesting(nil, provider: self.currentErrorProvider)
                        } label: {
                            Label(L("clear_menu_error"), systemImage: "xmark.circle")
                        }
                        .controlSize(.small)
                    }

                    // Provider-specific by design: only Codex/Claude expose scanner-owned token errors here.
                    let supportsTokenError = self.currentErrorProvider == .codex || self.currentErrorProvider == .claude
                    HStack(spacing: 12) {
                        Button {
                            self.store._setTokenErrorForTesting(
                                self.simulatedErrorText,
                                provider: self.currentErrorProvider)
                        } label: {
                            Label(L("set_cost_error"), systemImage: "banknote")
                        }
                        .controlSize(.small)
                        .disabled(!supportsTokenError)

                        Button {
                            self.store._setTokenErrorForTesting(nil, provider: self.currentErrorProvider)
                        } label: {
                            Label(L("clear_cost_error"), systemImage: "xmark.circle")
                        }
                        .controlSize(.small)
                        .disabled(!supportsTokenError)
                    }
                }
                #endif

                SettingsSection(
                    title: L("section_cli_paths"),
                    caption: L("cli_paths_caption"))
                {
                    // Provider-specific by design: PathDebugInfo only records the Codex and Claude binaries.
                    self.binaryRow(title: L("codex_binary"), value: self.store.pathDebugInfo.codexBinary)
                    self.binaryRow(title: L("claude_binary"), value: self.store.pathDebugInfo.claudeBinary)

                    let path = self.store.pathDebugInfo.effectivePATH
                    self.pathRow(title: L("effective_path"), value: path.isEmpty ? L("unavailable") : path)
                    if let loginPATH = self.store.pathDebugInfo.loginShellPATH {
                        self.pathRow(title: L("login_shell_path"), value: loginPATH)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .task { await self.store.refreshPathDebugInfo() }
    }

    private func providerPicker(_ providers: [UsageProvider], selection: Binding<UsageProvider>) -> some View {
        Picker(L("Provider"), selection: selection) {
            ForEach(providers, id: \.self) { provider in
                Text(ProviderDescriptorRegistry.descriptor(for: provider).metadata.displayName)
                    .tag(provider)
            }
        }
    }

    private func pathRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout.weight(.semibold))
            self.logPanel(value, minHeight: 60, maxHeight: 110, padding: 6)
        }
    }

    private func logPanel(_ text: String, minHeight: CGFloat, maxHeight: CGFloat, padding: CGFloat = 8) -> some View {
        ScrollView {
            Text(text)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(padding)
        }
        .frame(minHeight: minHeight, maxHeight: maxHeight)
        .background(Color(NSColor.textBackgroundColor))
        .cornerRadius(6)
    }

    static let fetchStrategyProviders = Self.sortedByDisplayName(UsageProvider.allCases)
    static let probeLogProviders = Self.providers { $0.probeLogOrder }
    static let notificationSimulationProviders = Self.providers { $0.notificationSimulationOrder }
    #if DEBUG
    static let errorSimulationProviders = Self.providers { $0.errorSimulationOrder }
    #endif

    private static func providers(order: (ProviderDebugPaneCapabilities) -> Int?) -> [UsageProvider] {
        self.fetchStrategyProviders.filter {
            order(ProviderDescriptorRegistry.descriptor(for: $0).metadata.debugPane) != nil
        }
    }

    /// Sorts providers by user-visible display name (locale-aware, case-insensitive) for the provider pickers.
    private static func sortedByDisplayName(_ providers: [UsageProvider]) -> [UsageProvider] {
        func name(_ provider: UsageProvider) -> String {
            ProviderDescriptorRegistry.descriptor(for: provider).metadata.displayName
        }
        return providers.sorted { lhs, rhs in
            let comparison = name(lhs).localizedStandardCompare(name(rhs))
            return comparison == .orderedSame ? lhs.rawValue < rhs.rawValue : comparison == .orderedAscending
        }
    }

    private func replaySelectedAnimation() {
        NotificationCenter.default.post(
            name: .codexbarDebugReplayAllAnimations,
            object: nil,
            userInfo: self.settings.debugLoadingPattern.map { ["pattern": $0.rawValue] })
        self.store.replayLoadingAnimation(duration: 4)
    }

    private var displayedLog: String {
        if self.logText.isEmpty {
            return self.isLoadingLog ? L("loading") : L("no_log_yet_fetch")
        }
        return self.logText
    }

    private func loadLog(_ provider: UsageProvider) {
        self.isLoadingLog = true
        Task { await self.fetchLog(provider) }
    }

    private func fetchLog(_ provider: UsageProvider) async {
        self.logText = await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await ProviderRefreshContext.$current.withValue(.regular) {
                await self.store.debugLog(for: provider)
            }
        }
        self.isLoadingLog = false
    }

    private func saveLog(_ provider: UsageProvider) {
        Task {
            if self.logText.isEmpty {
                self.isLoadingLog = true
                await self.fetchLog(provider)
            }
            _ = await ProviderInteractionContext.$current.withValue(.userInitiated) {
                await ProviderRefreshContext.$current.withValue(.regular) {
                    await self.store.dumpLog(toFileFor: provider)
                }
            }
        }
    }

    private func binaryRow(title: String, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout.weight(.semibold))
            Text(value ?? L("not_found"))
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(value == nil ? .secondary : .primary)
        }
    }

    private func loadClaudeDump() {
        self.isLoadingLog = true
        Task {
            self.logText = await self.store.debugClaudeDump()
            self.isLoadingLog = false
        }
    }

    private func postSessionNotification(_ transition: SessionQuotaTransition, provider: UsageProvider) {
        SessionQuotaNotifier().post(transition: transition, provider: provider, badge: 1)
    }

    private var canClearCostCache: Bool {
        !self.isClearingCostCache
            && self.store.tokenRefreshInFlight.isEmpty
            && self.store.spendDashboardTokenRefreshInFlight.isEmpty
            && self.store.codexCostCatchUpActivity?.phase != .indexing
            && self.store.spendDashboardCodexCostCatchUpActivity?.phase != .indexing
    }

    private func clearCostCache() async {
        guard self.canClearCostCache else { return }
        self.isClearingCostCache = true
        self.costCacheStatus = nil
        defer { self.isClearingCostCache = false }

        if let error = await self.store.clearCostUsageCache() {
            self.costCacheStatus = "Failed: \(error)"
            return
        }

        self.costCacheStatus = L("cleared")
    }

    private func clearCookieCache() {
        let summary = CookieHeaderCache.clearAllDetailed()
        if summary.failedCount > 0 {
            self.cookieCacheStatus = "Cookie cache cleanup failed for \(summary.failedCount) "
                + "operation\(summary.failedCount == 1 ? "" : "s")."
        } else if summary.clearedCount > 0 {
            self.cookieCacheStatus = "Cleared \(summary.clearedCount) "
                + "provider\(summary.clearedCount == 1 ? "" : "s")."
        } else {
            self.cookieCacheStatus = "No cached cookies found."
        }
    }

    private func fetchAttemptsText(for provider: UsageProvider) -> String {
        let attempts = self.store.fetchAttempts(for: provider)
        guard !attempts.isEmpty else { return L("no_fetch_attempts") }
        return attempts.map { attempt in
            let kind = ProviderDiagnosticFetchAttempt.kindLabel(attempt.kind)
            var line = "\(attempt.strategyID) (\(kind))"
            line += attempt.wasAvailable ? " available" : " unavailable"
            if let error = attempt.errorDescription, !error.isEmpty {
                line += " error=\(error)"
            }
            return line
        }.joined(separator: "\n")
    }
}
