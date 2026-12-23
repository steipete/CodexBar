import AppKit
import CodexBarCore
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system = ""
    case english = "en"
    case chineseSimplified = "zh-Hans"
    case chineseTraditional = "zh-Hant"
    case japanese = "ja"
    case spanish = "es"
    case portugueseBrazilian = "pt-BR"
    case korean = "ko"
    case german = "de"
    case french = "fr"
    case arabic = "ar"
    case italian = "it"
    case vietnamese = "vi"
    case dutch = "nl"
    case turkish = "tr"
    case ukrainian = "uk"
    case russian = "ru"
    case indonesian = "id"
    case polish = "pl"
    case persian = "fa"
    case thai = "th"
    case galician = "gl"
    case catalan = "ca"
    case swedish = "sv"
    case czech = "cs"

    var id: String {
        self.rawValue
    }

    var label: String {
        L(self.labelKey, language: self == .system ? "en" : self.rawValue)
    }

    private var labelKey: String {
        switch self {
        case .system: "language_system"
        case .english: "language_english"
        case .chineseSimplified: "language_chinese_simplified"
        case .chineseTraditional: "language_chinese_traditional"
        case .japanese: "language_japanese"
        case .spanish: "language_spanish"
        case .portugueseBrazilian: "language_portuguese_brazilian"
        case .korean: "language_korean"
        case .german: "language_german"
        case .french: "language_french"
        case .arabic: "language_arabic"
        case .italian: "language_italian"
        case .vietnamese: "language_vietnamese"
        case .dutch: "language_dutch"
        case .turkish: "language_turkish"
        case .ukrainian: "language_ukrainian"
        case .russian: "language_russian"
        case .indonesian: "language_indonesian"
        case .polish: "language_polish"
        case .persian: "language_persian"
        case .thai: "language_thai"
        case .galician: "language_galician"
        case .catalan: "language_catalan"
        case .swedish: "language_swedish"
        case .czech: "language_czech"
        }
    }
}

enum PreferredCurrencyOption {
    static let codes = ["auto"] + CurrencyExchange.supportedCurrencies

    static func label(for code: String) -> String {
        code == "auto" ? L("currency_auto") : CurrencyExchange.pickerLabel(for: code) ?? code
    }
}

@MainActor
struct GeneralPane: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        Form {
            ProxySettingsSection(proxy: self.$settings.networkProxy)
            Section(L("section_system")) {
                SettingsMenuPicker(
                    selection: self.$settings.appLanguage,
                    options: AppLanguage.allCases.map(\.rawValue),
                    label: {
                        SettingsRowLabel(L("language_title"), subtitle: L("language_subtitle"))
                    },
                    optionLabel: { rawValue in
                        Text(verbatim: AppLanguage(rawValue: rawValue)?.label ?? rawValue)
                    })

                SettingsMenuPicker(
                    selection: self.$settings.preferredCurrencyCode,
                    options: PreferredCurrencyOption.codes,
                    label: {
                        SettingsRowLabel(L("currency_title"), subtitle: L("currency_subtitle"))
                    },
                    optionLabel: { rawValue in
                        Text(verbatim: PreferredCurrencyOption.label(for: rawValue))
                    })
                    .onChange(of: self.settings.preferredCurrencyCode) { _, newValue in
                        guard CurrencyExchange.requiresLiveRates(preferredCurrencyCode: newValue) else { return }
                        Task {
                            await CurrencyExchange.shared.fetchLatestRatesIfNeeded(
                                preferredCurrencyCode: newValue)
                        }
                    }

                SettingsMenuPicker(
                    selection: self.$settings.terminalApp,
                    options: TerminalApp.pickerOptions(selected: self.settings.terminalApp),
                    label: {
                        SettingsRowLabel(L("terminal_app_title"), subtitle: L("terminal_app_subtitle"))
                    },
                    optionLabel: { option in
                        HStack(spacing: 6) {
                            if let icon = option.pickerIcon {
                                Image(nsImage: icon)
                            }
                            Text(option.label)
                        }
                    })

                Toggle(L("start_at_login_title"), isOn: self.$settings.launchAtLogin)
            }

            Section {
                SettingsMenuPicker(selection: self.$settings.refreshFrequency, optionTitle: \.label) {
                    Text(L("refresh_interval_title"))
                }

                Toggle(L("refresh_on_open_title"), isOn: self.$settings.refreshAllProvidersOnMenuOpen)

                SettingsMenuPicker(
                    selection: self.$settings.backgroundWorkLowPowerModePreference,
                    optionTitle: \.label)
                {
                    SettingsRowLabel(
                        L("Low Power Mode"),
                        subtitle: L(
                            "When on, runs automatic provider, local usage, and storage refreshes no more " +
                                "often than every 30 minutes. Manual refresh remains available. Automatic " +
                                "follows the system Low Power Mode setting."))
                }

                Toggle(
                    L("check_provider_status_title"),
                    subtitle: L("check_provider_status_subtitle"),
                    isOn: self.$settings.statusChecksEnabled)
            } header: {
                Text(L("section_refreshing"))
            } footer: {
                if self.settings.refreshFrequency == .manual {
                    SettingsSectionFooter(L("manual_refresh_hint"))
                }
            }

            PreferencesTransferSection(settings: self.settings)

            Section {
                LabeledContent(L("open_menu_shortcut_title")) {
                    GlobalShortcutRecorder(name: .openMenu)
                }
                LabeledContent {
                    GlobalShortcutRecorder(name: .cycleProvider)
                } label: {
                    SettingsRowLabel(
                        L("cycle_provider_shortcut_title"),
                        subtitle: L("cycle_provider_shortcut_subtitle"))
                }
            } header: {
                Text(L("section_keyboard_shortcut"))
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text(String(format: L("version_format"), AppVersion.displayString))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("quit_app")) { NSApp.terminate(nil) }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.top, 8)
            }
        }
        .settingsFormStyle()
        .background(FocusResigningBackground())
    }
}
