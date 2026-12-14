import SwiftUI

@MainActor
struct NotificationsPane: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle(
                    L("credential_expiry_notifications_title"),
                    subtitle: L("credential_expiry_notifications_subtitle"),
                    isOn: self.$settings.credentialExpiryNotificationsEnabled)

                Toggle(
                    L("quota_depleted_title"),
                    subtitle: L("session_quota_notifications_subtitle"),
                    isOn: self.$settings.sessionQuotaNotificationsEnabled)

                Toggle(
                    L("threshold_warnings_title"),
                    subtitle: L("quota_warning_notifications_subtitle"),
                    isOn: self.$settings.quotaWarningNotificationsEnabled)

                Toggle(
                    L("predictive_pace_warnings_title"),
                    subtitle: L("predictive_pace_warnings_subtitle"),
                    isOn: self.$settings.predictivePaceWarningNotificationsEnabled)

                Toggle(
                    L("limit_reset_notifications_title"),
                    subtitle: L("limit_reset_notifications_subtitle"),
                    isOn: self.$settings.limitResetNotificationsEnabled)

                Toggle(
                    L("codex_reset_credit_expiry_notifications_title"),
                    subtitle: L("codex_reset_credit_expiry_notifications_subtitle"),
                    isOn: self.$settings.codexResetCreditExpiryNotificationsEnabled)

                Toggle(
                    L("upcoming_reset_notifications_title"),
                    subtitle: L("upcoming_reset_notifications_subtitle"),
                    isOn: self.$settings.upcomingResetNotificationsEnabled)

                let warningSettingsVisibility = QuotaWarningSettingsVisibility(
                    thresholdWarningsEnabled: self.settings.quotaWarningNotificationsEnabled,
                    predictiveWarningsEnabled: self.settings.predictivePaceWarningNotificationsEnabled)
                if warningSettingsVisibility.showsDeliveryControls {
                    GlobalQuotaWarningSettingsView(
                        settings: self.settings,
                        showsThresholdControls: warningSettingsVisibility.showsThresholdControls)
                }
            } header: {
                Text(L("section_alerts"))
            }

            Section {
                SettingsMenuPicker(selection: self.$settings.confettiCelebrationOption, optionTitle: \.label) {
                    SettingsRowLabel(
                        L("confetti_on_reset_title"),
                        subtitle: L("confetti_on_reset_subtitle"))
                }
            } header: {
                Text(L("section_celebrations"))
            }
        }
        .settingsFormStyle()
        .background(FocusResigningBackground())
    }
}
