import CodexBarCore
import SwiftUI

@MainActor
struct MenuPane: View {
    @Bindable var settings: SettingsStore
    @Bindable var store: UsageStore

    var body: some View {
        Form {
            Section {
                SettingsMenuPicker(selection: self.$settings.usageBarsFillOption, optionTitle: \.label) {
                    Text(L("usage_bars_fill_title"))
                }

                Toggle(
                    L("show_quota_warning_markers_title"),
                    subtitle: L("show_quota_warning_markers_subtitle"),
                    isOn: self.$settings.quotaWarningMarkersVisible)

                Toggle(
                    L("show_pace_title"),
                    subtitle: L("show_pace_subtitle"),
                    isOn: self.$settings.paceVisible)

                SettingsMenuPicker(
                    selection: self.$settings.weeklyProgressWorkDays,
                    options: MenuSettingsMenuOptions.weeklyProgressWorkDays,
                    label: {
                        Text(L("weekly_progress_work_days_title"))
                    },
                    optionLabel: { workDays in
                        Text(MenuSettingsMenuOptions.weeklyProgressWorkDaysLabel(workDays))
                    })

                SettingsMenuPicker(selection: self.$settings.workdayTickAppearance, optionTitle: \.label) {
                    SettingsRowLabel(
                        L("workday_tick_appearance_title"),
                        subtitle: L("workday_tick_appearance_subtitle"))
                }
                .disabled(self.settings.weeklyProgressWorkDays == nil)

                SettingsMenuPicker(selection: self.$settings.menuResetTimeDisplayStyle, optionTitle: \.label) {
                    Text(L("reset_times_title"))
                }
            } header: {
                Text(L("section_usage"))
            }

            Section {
                Toggle(L("show_provider_changelog_links_title"), isOn: self.$settings.providerChangelogLinksEnabled)
                Toggle(L("highlight_menu_cards_on_hover_title"), isOn: self.$settings.highlightMenuCardsOnHover)

                SettingsMenuPicker(selection: self.$settings.mergedOverviewLayout, optionTitle: \.label) {
                    SettingsRowLabel(L("overview_layout_title"), subtitle: L("overview_layout_subtitle"))
                }
                .disabled(!self.settings.mergeIcons)

                Toggle(
                    L("show_credits_extra_usage_title"),
                    subtitle: L("show_credits_extra_usage_subtitle"),
                    isOn: self.$settings.showOptionalCreditsAndExtraUsage)

                SettingsMenuPicker(selection: self.$settings.multiAccountMenuLayout, optionTitle: \.label) {
                    Text(L("multi_account_layout_title"))
                }
            } header: {
                Text(L("section_content"))
            }

            Section(L("section_widgets")) {
                Toggle(
                    L("account_widgets_title"),
                    subtitle: L("account_widgets_description"),
                    isOn: self.$settings.accountWidgetsEnabled)
                    .onChange(of: self.settings.accountWidgetsEnabled) { _, enabled in
                        self.store.persistWidgetSnapshot(reason: "account-widgets-setting")
                        if enabled {
                            Task { await self.store.refresh() }
                        }
                    }
            }

            CostSummarySettingsSection(settings: self.settings, store: self.store)

            AgentSessionsSettingsSection(settings: self.settings)
        }
        .settingsFormStyle()
        .background(FocusResigningBackground())
    }
}

@MainActor
struct AgentSessionsSettingsSection: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        Section {
            Toggle(
                L("Stay Awake"),
                subtitle: L("Prevent idle system sleep while a local agent process is running, even when idle. " +
                    "Uses battery power; does not prevent lid-close or display sleep."),
                isOn: self.$settings.stayAwakeEnabled)

            Toggle(
                L("agent_sessions_title"),
                subtitle: L("agent_sessions_subtitle"),
                isOn: self.$settings.agentSessionsEnabled)

            SettingsMenuPicker(selection: self.$settings.agentSessionLabelStyle, optionTitle: \.label) {
                SettingsRowLabel(
                    L("agent_session_labels_title"),
                    subtitle: L("agent_session_labels_subtitle"))
            }
            .disabled(!self.settings.agentSessionsEnabled)

            Toggle(
                L("agent_sessions_remote_title"),
                subtitle: L("agent_sessions_remote_subtitle"),
                isOn: self.$settings.agentSessionsRemoteEnabled)
                .disabled(!self.settings.agentSessionsEnabled)

            Toggle(
                L("agent_sessions_hide_unreachable_title"),
                subtitle: L("agent_sessions_hide_unreachable_subtitle"),
                isOn: self.$settings.agentSessionsHideUnreachableHosts)
                .disabled(!self.settings.agentSessionsEnabled || !self.settings.agentSessionsRemoteEnabled)

            AgentSessionHostsEditor(settings: self.settings)
        } header: {
            Text(L("section_agent_sessions"))
        }
    }
}

@MainActor
struct AgentSessionHostsEditor: View {
    static let inputFormatHint = "user@host, user@host"

    @Bindable var settings: SettingsStore

    var body: some View {
        LabeledContent(L("agent_sessions_hosts_title")) {
            TextField(
                L("agent_sessions_hosts_title"),
                text: self.$settings.agentSessionsManualHosts,
                prompt: Text(verbatim: Self.inputFormatHint))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 220, idealWidth: 280)
                .accessibilityLabel(L("agent_sessions_hosts_title"))
        }
        .disabled(!self.settings.agentSessionsEnabled || !self.settings.agentSessionsRemoteEnabled)
        .help(L("agent_sessions_remote_subtitle"))
    }
}

/// Cost summary settings grouped-form section, including per-provider fetch status in the footer.
@MainActor
struct CostSummarySettingsSection: View {
    @Bindable var settings: SettingsStore
    @Bindable var store: UsageStore

    var body: some View {
        Section {
            SettingsMenuPicker(selection: self.$settings.costSummaryOption, optionTitle: \.label) {
                SettingsRowLabel(L("cost_summary_title"), subtitle: L("show_cost_summary_subtitle"))
            }

            if self.settings.costUsageEnabled {
                CostHistoryDaysEditor(settings: self.settings)

                Toggle(
                    L("cost_comparison_periods_title"),
                    subtitle: L("cost_comparison_periods_subtitle"),
                    isOn: self.$settings.costComparisonPeriodsEnabled)
            }
        } header: {
            Text(L("section_cost_summary"))
        } footer: {
            if self.settings.costUsageEnabled {
                SettingsSectionFooter {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("cost_auto_refresh_info"))
                        ForEach(Self.costStatusProviders, id: \.self) { provider in
                            self.costStatusLine(provider: provider)
                        }
                        Text(Self.costDataExplanation())
                    }
                }
            }
        }
    }

    static func costDataExplanation() -> String {
        L("cost_data_explanation")
    }

    static var costStatusProviders: [UsageProvider] {
        ProviderDescriptorRegistry.all.compactMap { descriptor -> (UsageProvider, Int)? in
            guard let order = descriptor.tokenCost.settingsStatusOrder else { return nil }
            return (descriptor.id, order)
        }
        .sorted { $0.1 < $1.1 }
        .map(\.0)
    }

    private func costStatusLine(provider: UsageProvider) -> Text {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        let name = descriptor.metadata.displayName
        guard descriptor.tokenCost.supportsTokenCost else {
            return Text(String(format: L("cost_status_unsupported"), name))
        }

        if self.store.isTokenRefreshInFlight(for: provider) {
            let elapsed: String = {
                guard let startedAt = self.store.tokenLastAttemptAt(for: provider) else { return "" }
                let seconds = max(0, Date().timeIntervalSince(startedAt))
                let formatter = DateComponentsFormatter()
                formatter.allowedUnits = seconds < 60 ? [.second] : [.minute, .second]
                formatter.unitsStyle = .abbreviated
                return formatter.string(from: seconds).map { " (\($0))" } ?? ""
            }()
            return Text(String(format: L("cost_status_fetching"), name, elapsed))
        }
        if let snapshot = self.store.tokenSnapshot(for: provider) {
            let updated = UsageFormatter.updatedString(from: snapshot.updatedAt)
            let cost = snapshot.last30DaysCostUSD
                .map { UsageFormatter.currencyString($0, currencyCode: snapshot.currencyCode) } ?? "—"
            let window = snapshot.historyLabel ?? (snapshot.historyDays == 1 ? "today" : "\(snapshot.historyDays)d")
            return Text(String(format: L("cost_status_snapshot"), name, updated, window, cost))
        }
        if let error = self.store.tokenError(for: provider), !error.isEmpty {
            let truncated = UsageFormatter.truncatedSingleLine(error, max: 120)
            return Text(String(format: L("cost_status_error"), name, truncated))
        }
        if let lastAttempt = self.store.tokenLastAttemptAt(for: provider) {
            let rel = RelativeDateTimeFormatter()
            rel.locale = Locale(identifier: "en_US")
            rel.unitsStyle = .abbreviated
            let when = rel.localizedString(for: lastAttempt, relativeTo: Date())
            return Text(String(format: L("cost_status_last_attempt"), name, when))
        }
        return Text(String(format: L("cost_status_no_data"), name))
    }
}

@MainActor
struct CostHistoryDaysEditor: View {
    @Bindable var settings: SettingsStore

    static func title(days: Int) -> String {
        String(format: L("cost_history_days_title"), days)
    }

    var body: some View {
        let presets = [1, 7, 30, 90, 365]
        Picker(L("cost_history_window_title"), selection: self.$settings.costReportingPeriod) {
            Text(L("Month to date")).tag(CostReportingPeriod.monthToDate)
            Text(L("All")).tag(CostReportingPeriod.allTime)
            ForEach(presets, id: \.self) { days in
                Text(Self.title(days: days)).tag(CostReportingPeriod.rolling(days: days))
            }
            if case let .rolling(days) = self.settings.costReportingPeriod, !presets.contains(days) {
                Text(Self.title(days: days)).tag(self.settings.costReportingPeriod)
            }
        }
        if case .rolling = self.settings.costReportingPeriod {
            HStack(spacing: 8) {
                TextField(L("Time range"), value: self.$settings.costUsageHistoryDays, format: .number)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                Stepper(value: self.$settings.costUsageHistoryDays, in: 1...365) {
                    Text(Self.title(days: self.settings.costUsageHistoryDays))
                }
            }
        }
    }
}
