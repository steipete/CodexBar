import Foundation
import Testing
@testable import CodexBar

struct LocalizationLanguageCatalogTests {
    @Test
    func `Persian and Arabic account labels describe user accounts`() {
        CodexBarLocalizationOverride.$appLanguage.withValue("fa") {
            #expect(L("Accounts") == "حساب\u{200C}ها")
        }
        CodexBarLocalizationOverride.$appLanguage.withValue("ar") {
            #expect(L("Google accounts") == "حسابات Google")
        }
    }

    @Test
    func `account overview and turn performance copy is translated in every catalog`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resources = root.appendingPathComponent("Sources/CodexBar/Resources")
        let english = try #require(NSDictionary(contentsOf: resources
                .appendingPathComponent("en.lproj/Localizable.strings")) as? [String: String])
        let keys = [
            "cycle_provider_shortcut_title",
            "cycle_provider_shortcut_subtitle",
            "Skip cost refresh",
            "%@ accounts",
            "All accounts",
            "By model and reasoning effort",
            "CodexBar follows",
            "Color by provider",
            "Grok Build app session expired — open Grok Build to sign in again, "
                + "or sign in to cursor.com in your browser.",
            "Pace sign",
            "Ahead of pace is +",
            "Reserve is +",
            "Each account has its own limits. Viewing usage does not switch accounts.",
            "First-token samples: %@ / %@",
            "Local usage",
            "Local usage comes from the current Codex profile.",
            "Local usage is shared across accounts on this Mac.",
            "Model first token may be reasoning, before visible answer text.",
            "Observed turns; workload and tools affect these results.",
            "OpenDesign billing access was denied.",
            "OpenDesign request failed. Try again later.",
            "OpenDesign subscription usage is unavailable for this workspace.",
            "OpenDesign usage response format changed.",
            "Performance details",
            "Refresh all accounts",
            "Refreshes up to %@ accounts at a time.",
            "Show OpenDesign usage",
            "Show fewer accounts",
            "Sign in to OpenDesign, then refresh CodexBar.",
            "Speed range needs 4 completed turns.",
            "Unknown model",
            "Unknown reasoning effort",
            "merged_icon_source_current_selection",
            "merged_icon_source_frontmost_app",
            "merged_icon_source_highest_usage",
            "merged_icon_source_subtitle",
            "merged_icon_source_title",
            "menu_bar_layout_show_window_labels",
            "spend_performance_cache_help",
            "spend_performance_cached_input",
            "spend_performance_coverage",
            "spend_performance_duration",
            "spend_performance_first_token",
            "spend_performance_metric_help",
            "spend_performance_model_effort",
            "spend_performance_output",
            "spend_performance_p95_duration",
            "spend_performance_p95_first_token",
            "spend_performance_p95_help",
            "spend_performance_p95_samples",
            "spend_performance_speed_range",
            "spend_performance_speed_range_help",
            "spend_performance_turn_count",
            "spend_performance_turns",
            "spend_turn_performance_help",
        ]
        for language in AppLanguage.allCases where language != .system && language != .english {
            let url = resources.appendingPathComponent("\(language.rawValue).lproj/Localizable.strings")
            let catalog = try #require(NSDictionary(contentsOf: url) as? [String: String])
            for key in keys {
                let phrase = try #require(catalog[key], "Missing \(language.rawValue): \(key)")
                #expect(!phrase.isEmpty)
                #expect(phrase != english[key], "Untranslated \(language.rawValue): \(key)")
            }
        }
    }

    @Test
    func `statistics time zone controls are translated in every catalog`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resources = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        #expect(catalogs.count == AppLanguage.allCases.count - 1)
        for url in catalogs {
            let catalog = try #require(NSDictionary(contentsOf: url.appendingPathComponent("Localizable.strings"))
                as? [String: String])
            for key in [
                "Statistics time zone",
                "Use Mac's current time zone",
                "Daily usage uses a fixed time zone. Changing it may move usage to a different day.",
            ] {
                let phrase = try #require(catalog[key], "Missing phrase in \(url.lastPathComponent)")
                #expect(!phrase.isEmpty)
                if url.lastPathComponent != "en.lproj" { #expect(phrase != key) }
            }
        }
    }

    @Test
    func `supported browser guidance is translated with one browser list placeholder`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resources = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        for url in catalogs {
            let catalog = try #require(NSDictionary(contentsOf: url.appendingPathComponent("Localizable.strings"))
                as? [String: String])
            let key = "Supported browsers: %@. Use Manual for other browsers."
            let phrase = try #require(catalog[key], "Missing phrase in \(url.lastPathComponent)")
            #expect(phrase.components(separatedBy: "%@").count == 2)
            #expect(phrase.count(where: { $0 == "%" }) == 1)
            if url.lastPathComponent != "en.lproj" { #expect(phrase != key) }
        }
    }

    @Test
    func `provider color menu bar controls are translated in every catalog`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resources = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        #expect(catalogs.count == AppLanguage.allCases.count - 1)
        for url in catalogs {
            let catalog = try #require(NSDictionary(contentsOf: url.appendingPathComponent("Localizable.strings"))
                as? [String: String])
            for key in [
                "Color by provider",
            ] {
                let phrase = try #require(catalog[key], "Missing phrase in \(url.lastPathComponent)")
                #expect(!phrase.isEmpty)
                if url.lastPathComponent != "en.lproj" { #expect(phrase != key) }
            }
        }
    }

    private let languageKeys = [
        "language_system",
        "language_english",
        "language_german",
        "language_spanish",
        "language_catalan",
        "language_chinese_simplified",
        "language_chinese_traditional",
        "language_portuguese_brazilian",
        "language_swedish",
        "language_french",
        "language_dutch",
        "language_ukrainian",
        "language_russian",
        "language_italian",
        "language_vietnamese",
        "language_japanese",
        "language_korean",
        "language_turkish",
        "language_indonesian",
        "language_polish",
        "language_arabic",
        "language_persian",
        "language_thai",
        "language_galician",
        "language_czech",
    ]

    @Test
    func `every catalog localizes the complete model weekly phrase with one argument`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resources = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        #expect(catalogs.count == AppLanguage.allCases.count - 1)
        for url in catalogs {
            let catalog = try #require(NSDictionary(contentsOf: url.appendingPathComponent("Localizable.strings"))
                as? [String: String])
            let phrase = try #require(catalog["%@ weekly"], "Missing phrase in \(url.lastPathComponent)")
            #expect(phrase.components(separatedBy: "%@").count == 2)
            #expect(phrase.count(where: { $0 == "%" }) == 1)
            #expect(phrase != "%@")
        }
    }

    @Test
    func `catalan plugin sidebar uses the same terminology as its pane`() {
        CodexBarLocalizationOverride.$appLanguage.withValue("ca") {
            #expect(SettingsPane.plugins.title == "Connectors")
            #expect(L("Provider Plugins") == "Connectors de proveïdor")
        }
    }

    @Test
    func `app language catalog includes Ukrainian`() {
        #expect(AppLanguage.allCases.contains(.ukrainian))
        #expect(AppLanguage.ukrainian.rawValue == "uk")
    }

    @Test
    func `app language catalog includes Russian`() {
        #expect(AppLanguage.allCases.contains(.russian))
        #expect(AppLanguage.russian.rawValue == "ru")
    }

    @Test
    func `app language catalog includes Korean`() {
        #expect(AppLanguage.allCases.contains(.korean))
        #expect(AppLanguage.korean.rawValue == "ko")
    }

    @Test
    func `app language catalog includes Turkish`() {
        #expect(AppLanguage.allCases.contains(.turkish))
        #expect(AppLanguage.turkish.rawValue == "tr")
    }

    @Test
    func `app language catalog includes Italian`() {
        #expect(AppLanguage.allCases.contains(.italian))
        #expect(AppLanguage.italian.rawValue == "it")
    }

    @Test
    func `app language catalog includes Indonesian`() {
        #expect(AppLanguage.allCases.contains(.indonesian))
        #expect(AppLanguage.indonesian.rawValue == "id")
    }

    @Test
    func `app language catalog includes Polish`() {
        #expect(AppLanguage.allCases.contains(.polish))
        #expect(AppLanguage.polish.rawValue == "pl")
    }

    @Test
    func `app language catalog includes Arabic Persian and Thai`() {
        #expect(AppLanguage.arabic.rawValue == "ar")
        #expect(AppLanguage.persian.rawValue == "fa")
        #expect(AppLanguage.thai.rawValue == "th")
    }

    @Test
    func `app language catalog includes Galician`() {
        #expect(AppLanguage.allCases.contains(.galician))
        #expect(AppLanguage.galician.rawValue == "gl")
    }

    @Test
    func `app language catalog includes Czech`() {
        #expect(AppLanguage.allCases.contains(.czech))
        #expect(AppLanguage.czech.rawValue == "cs")
    }

    @Test
    func `adaptive activity consent is localized in every app language`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let keys = [
            "refresh_adaptive_agent_aware",
            "adaptive_activity_consent_title",
            "adaptive_activity_consent_message",
            "adaptive_activity_consent_allow",
            "adaptive_activity_consent_decline",
        ]

        for language in AppLanguage.allCases where language != .system {
            let url = resourcesURL.appendingPathComponent("\(language.rawValue).lproj/Localizable.strings")
            let catalog = try #require(NSDictionary(contentsOf: url) as? [String: String])
            for key in keys {
                #expect(catalog[key]?.isEmpty == false, "\(language.rawValue).\(key)")
            }
        }
    }

    @Test
    func `Workspaces is localized in every app language`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")

        for language in AppLanguage.allCases where language != .system {
            let url = resourcesURL.appendingPathComponent("\(language.rawValue).lproj/Localizable.strings")
            let catalog = try #require(NSDictionary(contentsOf: url) as? [String: String])
            #expect(catalog["Workspaces"]?.isEmpty == false)
        }
    }

    @Test
    func `language picker labels use stable native names`() {
        let expected: [AppLanguage: String] = [
            .system: "System",
            .english: "English",
            .chineseSimplified: "简体中文",
            .chineseTraditional: "繁體中文",
            .japanese: "日本語",
            .spanish: "Español",
            .portugueseBrazilian: "Português (Brasil)",
            .korean: "한국어",
            .german: "Deutsch",
            .french: "Français",
            .arabic: "العربية",
            .italian: "Italiano",
            .vietnamese: "Tiếng Việt",
            .dutch: "Nederlands",
            .turkish: "Türkçe",
            .ukrainian: "Українська",
            .russian: "Русский",
            .indonesian: "Bahasa Indonesia",
            .polish: "Polski",
            .persian: "فارسی",
            .thai: "ไทย",
            .galician: "Galego",
            .catalan: "Català",
            .swedish: "Svenska",
            .czech: "Čeština",
        ]

        #expect(expected.count == AppLanguage.allCases.count)

        let japaneseLabels = CodexBarLocalizationOverride.$appLanguage.withValue("ja") {
            Dictionary(uniqueKeysWithValues: AppLanguage.allCases.map { ($0, $0.label) })
        }
        let arabicLabels = CodexBarLocalizationOverride.$appLanguage.withValue("ar") {
            Dictionary(uniqueKeysWithValues: AppLanguage.allCases.map { ($0, $0.label) })
        }

        #expect(japaneseLabels == expected)
        #expect(arabicLabels == expected)
    }

    @Test
    func `system language preserves an external Apple Languages override`() {
        Self.withTemporaryDefaults(for: #function) { defaults, _ in
            defaults.set(["de"], forKey: "AppleLanguages")

            AppLanguagePreferenceMigration.clearLegacyOverrideIfOwned(
                storedAppLanguage: "",
                defaults: defaults)

            #expect(defaults.stringArray(forKey: "AppleLanguages") == ["de"])
        }
    }

    @Test
    func `matching legacy language override is cleared`() {
        Self.withTemporaryDefaults(for: #function) { defaults, suiteName in
            defaults.set(["ja"], forKey: "AppleLanguages")

            AppLanguagePreferenceMigration.clearLegacyOverrideIfOwned(
                storedAppLanguage: "ja",
                defaults: defaults)

            #expect(defaults.persistentDomain(forName: suiteName)?["AppleLanguages"] == nil)
        }
    }

    @Test
    func `unrelated external language override is preserved`() {
        Self.withTemporaryDefaults(for: #function) { defaults, _ in
            defaults.set(["de"], forKey: "AppleLanguages")

            AppLanguagePreferenceMigration.clearLegacyOverrideIfOwned(
                storedAppLanguage: "ja",
                defaults: defaults)

            #expect(defaults.stringArray(forKey: "AppleLanguages") == ["de"])
        }
    }

    @Test
    func `new language bundles include representative native labels`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let expectations: [String: [String: String]] = [
            "ar": [
                "language_arabic": "العربية",
                "tab_general": "عام",
                "quit_app": "إنهاء CodexBar",
                "usage_percent_suffix_left": "متبقٍ",
            ],
            "fa": [
                "language_persian": "فارسی",
                "tab_general": "عمومی",
                "quit_app": "خروج از CodexBar",
                "usage_percent_suffix_left": "باقی مانده",
            ],
            "th": [
                "language_thai": "ไทย",
                "tab_general": "ทั่วไป",
                "quit_app": "ออกจาก CodexBar",
                "usage_percent_suffix_left": "คงเหลือ",
            ],
            "ru": [
                "language_russian": "Русский",
                "tab_general": "Общие",
                "quit_app": "Выйти из CodexBar",
                "usage_percent_suffix_left": "осталось",
            ],
            "gl": [
                "language_galician": "Galego",
                "tab_general": "Xeral",
                "quit_app": "Saír de CodexBar",
                "terminal_app_title": "Terminal predeterminado",
                "terminal_app_subtitle": "Terminal usado pola acción Abrir terminal",
            ],
            "cs": [
                "language_czech": "Čeština",
                "tab_general": "Obecné",
                "quit_app": "Ukončit CodexBar",
                "terminal_app_title": "Výchozí terminál",
                "terminal_app_subtitle": "Terminál používaný akcí Otevřít terminál",
            ],
            "ca": [
                "Projects": "Projectes",
                "iCloud Sync": "Sincronització amb iCloud",
                "Input": "Entrada",
                "Cache write": "Escriptura a la memòria cau",
                "Copy Image": "Copia la imatge",
                "hooks_add_rule": "Afegeix una regla",
                "menu_bar_layout_scope_help": "Editeu la disposició predeterminada o substituïu-la per a un proveïdor.",
                "%@: %@": "%@: %@",
                "Sign in with Claude Code...": "Inicia sessió amb Claude Code...",
                "keychain_access_caption":
                    "Desactiveu totes les lectures i escriptures del Clauer. " +
                    "Feu-ho si macOS continua mostrant sol·licituds de «Chrome/Brave/Edge Safe Storage» " +
                    "fins i tot després de triar «Permet sempre». La importació de galetes del navegador no " +
                    "estarà disponible mentre aquesta opció estigui activada; enganxeu manualment les " +
                    "capçaleres Cookie a Proveïdors. L'OAuth de Claude/Codex mitjançant la CLI continuarà funcionant.",
                "language_catalan": "Català",
                "quota_warning_notifications_subtitle":
                    "Avisa quan la quota restant de sessió o setmanal baixa per sota dels llindars configurats.",
            ],
        ]

        for (locale, expectedValues) in expectations {
            let url = resourcesURL.appendingPathComponent("\(locale).lproj/Localizable.strings")
            let catalog = try #require(NSDictionary(contentsOf: url) as? [String: String])
            for (key, expectedValue) in expectedValues {
                #expect(catalog[key] == expectedValue, "\(locale).\(key)")
            }
        }
    }

    @Test
    func `german manual action labels do not describe a handbook`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let germanURL = root.appendingPathComponent("Sources/CodexBar/Resources/de.lproj/Localizable.strings")
        let german = try #require(NSDictionary(contentsOf: germanURL) as? [String: String])

        #expect(german["Manual"] == "Manuell")
        #expect(german["refresh_manual"] == "Manuell")
    }

    @Test
    func `galician localization matches the English catalog`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let englishURL = resourcesURL.appendingPathComponent("en.lproj/Localizable.strings")
        let galicianURL = resourcesURL.appendingPathComponent("gl.lproj/Localizable.strings")
        let english = try #require(NSDictionary(contentsOf: englishURL) as? [String: String])
        let galician = try #require(NSDictionary(contentsOf: galicianURL) as? [String: String])

        #expect(Set(galician.keys) == Set(english.keys))
    }

    @Test
    func `czech localization matches the English catalog`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let englishURL = resourcesURL.appendingPathComponent("en.lproj/Localizable.strings")
        let czechURL = resourcesURL.appendingPathComponent("cs.lproj/Localizable.strings")
        let english = try #require(NSDictionary(contentsOf: englishURL) as? [String: String])
        let czech = try #require(NSDictionary(contentsOf: czechURL) as? [String: String])

        #expect(Set(czech.keys) == Set(english.keys))
    }

    @Test
    func `model breakdown unavailable exists in every app catalog`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(
            at: resourcesURL,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }

        #expect(catalogs.count == 24)
        for catalogURL in catalogs {
            let stringsURL = catalogURL.appendingPathComponent("Localizable.strings")
            let catalog = try #require(NSDictionary(contentsOf: stringsURL) as? [String: String])
            let value = try #require(catalog["Model breakdown unavailable"])
            #expect(!value.isEmpty, "\(catalogURL.lastPathComponent)")
            #expect(!value.contains("%"), "\(catalogURL.lastPathComponent)")
            if catalogURL.lastPathComponent == "en.lproj" {
                #expect(value == "Model breakdown unavailable")
            }
        }
    }

    @Test
    func `partial spend copy exists in every app catalog`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(
            at: resourcesURL,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }

        #expect(catalogs.count == 24)
        for catalogURL in catalogs {
            let stringsURL = catalogURL.appendingPathComponent("Localizable.strings")
            let catalog = try #require(NSDictionary(contentsOf: stringsURL) as? [String: String])
            let estimate = try #require(catalog["Partial estimate"])
            let breakdown = try #require(catalog["Partial model breakdown"])
            let subscriptions = try #require(catalog["%d of %d subscriptions have spend"])
            #expect(!estimate.isEmpty, "\(catalogURL.lastPathComponent)")
            #expect(!breakdown.isEmpty, "\(catalogURL.lastPathComponent)")
            #expect(!estimate.contains("%"), "\(catalogURL.lastPathComponent)")
            #expect(!breakdown.contains("%"), "\(catalogURL.lastPathComponent)")
            #expect(subscriptions.contains("%d"), "\(catalogURL.lastPathComponent)")
            if catalogURL.lastPathComponent == "en.lproj" {
                #expect(estimate == "Partial estimate")
                #expect(breakdown == "Partial model breakdown")
                #expect(subscriptions == "%d of %d subscriptions have spend")
                #expect(String(format: subscriptions, 1, 3) == "1 of 3 subscriptions have spend")
            }
        }
    }

    @Test
    func `catalan localization matches the English catalog`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let englishURL = resourcesURL.appendingPathComponent("en.lproj/Localizable.strings")
        let catalanURL = resourcesURL.appendingPathComponent("ca.lproj/Localizable.strings")
        let english = try #require(NSDictionary(contentsOf: englishURL) as? [String: String])
        let catalan = try #require(NSDictionary(contentsOf: catalanURL) as? [String: String])

        #expect(Set(catalan.keys) == Set(english.keys))
        let statusFormat = try #require(catalan["%@: %@"])
        #expect(String(format: statusFormat, "Quota", "42") == "Quota: 42")
    }

    @Test
    func `localized catalogs include every app language label`() throws {
        #expect(self.languageKeys.count == AppLanguage.allCases.count)

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(
            at: resourcesURL,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }

        for catalogURL in catalogs {
            let stringsURL = catalogURL.appendingPathComponent("Localizable.strings")
            let contents = try String(contentsOf: stringsURL, encoding: .utf8)
            for key in self.languageKeys {
                #expect(contents.contains("\"\(key)\""), "Missing \(key) in \(catalogURL.lastPathComponent)")
            }
        }
    }

    @Test
    func `localized catalogs include workday pace setting copy`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(
            at: resourcesURL,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }

        for catalogURL in catalogs {
            let stringsURL = catalogURL.appendingPathComponent("Localizable.strings")
            let catalog = try #require(NSDictionary(contentsOf: stringsURL) as? [String: String])
            let title = catalog["weekly_progress_work_days_title"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let appearanceKeys = [
                "workday_tick_appearance_title",
                "workday_tick_appearance_subtitle",
                "workday_tick_appearance_hidden",
                "workday_tick_appearance_subtle",
                "workday_tick_appearance_high_contrast",
            ]

            #expect(title?.isEmpty == false, "Missing workday title in \(catalogURL.lastPathComponent)")
            for key in appearanceKeys {
                let value = catalog[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
                #expect(value?.isEmpty == false, "Missing \(key) in \(catalogURL.lastPathComponent)")
            }
        }
    }

    @Test
    func `localized catalogs include default terminal setting copy`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(
            at: resourcesURL,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }

        for catalogURL in catalogs {
            let stringsURL = catalogURL.appendingPathComponent("Localizable.strings")
            let catalog = try #require(NSDictionary(contentsOf: stringsURL) as? [String: String])
            let title = catalog["terminal_app_title"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = catalog["terminal_app_subtitle"]?.trimmingCharacters(in: .whitespacesAndNewlines)

            #expect(title?.isEmpty == false, "Missing default terminal title in \(catalogURL.lastPathComponent)")
            #expect(subtitle?.isEmpty == false, "Missing default terminal subtitle in \(catalogURL.lastPathComponent)")
        }
    }

    @Test
    func `ukrainian localization bundle exists and contains key UI labels`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let ukURL = root.appendingPathComponent("Sources/CodexBar/Resources/uk.lproj/Localizable.strings")
        let contents = try String(contentsOf: ukURL, encoding: .utf8)

        let requiredKeys = [
            "\"language_title\"",
            "\"language_subtitle\"",
            "\"language_system\"",
            "\"language_ukrainian\"",
            "\"tab_general\"",
            "\"quit_app\"",
        ]
        for key in requiredKeys {
            #expect(contents.contains(key), "Missing localization key: \(key)")
        }
    }

    @Test
    func `korean localization bundle includes representative native labels`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let koURL = root.appendingPathComponent("Sources/CodexBar/Resources/ko.lproj/Localizable.strings")
        let catalog = try #require(NSDictionary(contentsOf: koURL) as? [String: String])

        #expect(catalog["language_korean"] == "한국어")
        #expect(catalog["tab_general"] == "일반")
        #expect(catalog["quota_warning_session"] == "세션")
        #expect(catalog["quota_warning_warning"] == "경고")
        #expect(catalog["quit_app"] == "CodexBar 종료")
    }

    @Test
    func `turkish localization matches English catalog and preserves format placeholders`() throws {
        let (english, turkish) = try Self.catalogs(comparing: "tr")

        #expect(Set(turkish.keys) == Set(english.keys))
        #expect(turkish["language_turkish"] == "Türkçe")
        #expect(turkish["tab_general"] == "Genel")
        #expect(turkish["quit_app"] == "CodexBar'dan Çık")
        #expect(turkish["display_mode_percent_desc"]?.contains("%45") == true)
        #expect(turkish["session_depleted_notification_body"]?.hasPrefix("0% kaldı.") == true)

        let format = try #require(turkish["quota_warning_notification_body"])
        let rendered = String(
            format: format,
            locale: Locale(identifier: "tr_TR"),
            arguments: ["%20", 15, "oturum"])
        #expect(rendered.contains("15%"))
        #expect(!rendered.contains("%2$d"))

        let historyFormat = try #require(turkish["%@: %@%% used"])
        let historyLabel = String(
            format: historyFormat,
            locale: Locale(identifier: "tr_TR"),
            arguments: ["12 Haz", "45"])
        #expect(historyLabel == "12 Haz: 45% kullanıldı")

        let usedFormat = try #require(turkish["%@ used"])
        let usedLabel = String(
            format: usedFormat,
            locale: Locale(identifier: "tr_TR"),
            arguments: ["45%"])
        #expect(usedLabel == "45% kullanıldı")
    }

    @Test
    func `italian localization matches English catalog and includes current UI labels`() throws {
        let (english, italian) = try Self.catalogs(comparing: "it")

        #expect(Set(italian.keys) == Set(english.keys))
        #expect(italian["Individual credits"] == "Crediti individuali")
        #expect(italian["Workspace"] == "Spazio di lavoro")
        #expect(italian["display_mode_reset_time"] == "Ora di reimpostazione")
        #expect(italian["display_mode_reset_time_desc"]?.contains("↻ 15:56") == true)
        #expect(italian["ory_session_…=…; csrftoken=…"] == "ory_session_…=…; csrftoken=…")
        #expect(italian["quota_warning_notifications_subtitle"]?.contains("scende sotto") == true)
        #expect(italian["metric_mistral_payg"] == "A consumo")
        #expect(italian["metric_mistral_monthly_plan"] == "Piano mensile")

        let unchanged = Set(english.keys.filter { italian[$0] == english[$0] })
        #expect(unchanged == Self.italianIntentionallyUnchanged)
    }

    /// Brands, protocol examples, pure format strings and accepted Italian cognates.
    private static let italianIntentionallyUnchanged: Set = [
        "/Applications/TcrBar.app/Contents/MacOS/tcr",
        "<1%% %@",
        "%.0f%% %@",
        "%@ %@",
        "%@: %@",
        "%@h",
        "00000000-0000-0000-0000-000000000000",
        "AKIA...",
        "API URL",
        "Amp CLI",
        "Bailian CLI",
        "Base",
        "Bearer eyJ...",
        "Bonus",
        "C/G 5h",
        "Chatbox AI",
        "Chrome",
        "Claude/GPT",
        "Cookie: ...",
        "Cookie: llama_dev_sess=...",
        "Cookie: …",
        "Cursor",
        "Enterprise",
        "Flash",
        "Flash Lite",
        "G 5h",
        "Gateway URL",
        "Gemini CLI",
        "Gemini Flash",
        "Gemini app",
        "GitHub",
        "GitHub cookies",
        "Google AI Ultra",
        "Google Developer Program",
        "Google OAuth",
        "Grok Build",
        "Grok CLI",
        "Helmcode Cloud",
        "Higgsfield",
        "Input",
        "Kimi Code",
        "LLMMAN_API_KEY",
        "Morse",
        "Meshy",
        "Muse CLI",
        "NaN Builders",
        "No",
        "OAuth",
        "Oasis-Token",
        "Oasis-Token=…",
        "OpenCodex",
        "OpenDesign",
        "Output",
        "Pro",
        "Proton Lumo",
        "Select",
        "SiliconFlow",
        "Singapore",
        "SuperGrok OAuth",
        "Token",
        "Trae CN",
        "Tripo",
        "TrustedRouter",
        "User-Agent",
        "Web",
        "Zed cookie",
        "ZeroGPU",
        "__raycast_session=…; csrf_token=…",
        "abliteration.ai",
        "ak_…",
        "antigravity-cli-usage",
        "antigravity-cli-version",
        "byte_unit_byte",
        "byte_unit_gigabyte",
        "byte_unit_kilobyte",
        "byte_unit_megabyte",
        "cb_...",
        "cos_…",
        "cpk-...",
        "curl 'https://ai.zoom.us/ai-computer/api/v1/credits/status' -H 'authorization: ...'",
        "default",
        "dg_...",
        "fk-...",
        "fw_...",
        "github.com",
        "gpt-4o-mini",
        "gsk_...",
        "hooks_executable_placeholder",
        "hooks_threshold_placeholder",
        "http_server_dashboard",
        "https://api.aixy-gateway.com",
        "https://api.siliconflow.cn",
        "https://bifrost.example.com",
        "https://litellm.example.com",
        "https://openrouter.ai/api/v1",
        "https://proxy.example.com",
        "https://resource.openai.azure.com",
        "https://sub2api.example.com",
        "kilo_...",
        "language_arabic",
        "language_czech",
        "language_galician",
        "language_italian",
        "language_persian",
        "language_russian",
        "language_thai",
        "link_github",
        "menu_bar_layout_separator_tilde",
        "ollama-...",
        "org/example-org",
        "ory_session_…=…; csrftoken=…",
        "proj_...",
        "project-slug",
        "section_privacy",
        "session_id=…",
        "session_quota_estimate_value_format",
        "sessionid=…; csrftoken=…",
        "sgamp_...",
        "sk-...",
        "sk-admin-...",
        "sk-ant-admin...",
        "sk-or-v1-...",
        "sk-…",
        "us-east-1",
        "user@example.com",
        "v0_...",
        "wk-...",
        "wrk_…",
        "ws_…",
        "x0mh0x",
        "xai-...",
        "xi-...",
        "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
        "~/.local/bin/cswap",
        "~/Library/Application Support/JetBrains/IntelliJIdea2024.3",
        // Measurement units and numeric formats are shared with English.
        "spend_performance_percent",
        "spend_performance_rate",
        "spend_performance_rate_range",
        "spend_performance_seconds",
        "spend_tools_coverage",
        "spend_tools_milliseconds",
    ]
}

extension LocalizationLanguageCatalogTests {
    @Test
    func `indonesian localization matches English catalog and preserves format placeholders`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let enURL = resourcesURL.appendingPathComponent("en.lproj/Localizable.strings")
        let idURL = resourcesURL.appendingPathComponent("id.lproj/Localizable.strings")
        let english = try #require(NSDictionary(contentsOf: enURL) as? [String: String])
        let indonesian = try #require(NSDictionary(contentsOf: idURL) as? [String: String])

        #expect(Set(indonesian.keys) == Set(english.keys))
        #expect(indonesian["language_indonesian"] == "Bahasa Indonesia")
        #expect(indonesian["tab_general"] == "Umum")
        #expect(indonesian["quit_app"] == "Keluar CodexBar")
        #expect(indonesian["30d"] == "30 hari")
        #expect(indonesian["On"] == "Aktif")
        #expect(indonesian["Off"] == "Nonaktif")

        let warningFormat = try #require(indonesian["quota_warning_notification_body"])
        let warning = String(
            format: warningFormat,
            locale: Locale(identifier: "id_ID"),
            arguments: ["20%", 15, "sesi"])
        #expect(warning.contains("15%"))
        #expect(!warning.contains("%2$d"))

        let historyFormat = try #require(indonesian["%@: %@%% used"])
        let historyLabel = String(
            format: historyFormat,
            locale: Locale(identifier: "id_ID"),
            arguments: ["12 Jun", "45"])
        #expect(historyLabel == "12 Jun: 45% terpakai")

        let daysFormat = try #require(indonesian["%dd"])
        let daysLabel = String(
            format: daysFormat,
            locale: Locale(identifier: "id_ID"),
            arguments: [30])
        #expect(daysLabel == "30 hari")
    }

    @Test
    func `polish localization matches English catalog and includes current UI labels`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let resourcesURL = root.appendingPathComponent("Sources/CodexBar/Resources")
        let enURL = resourcesURL.appendingPathComponent("en.lproj/Localizable.strings")
        let plURL = resourcesURL.appendingPathComponent("pl.lproj/Localizable.strings")
        let english = try #require(NSDictionary(contentsOf: enURL) as? [String: String])
        let polish = try #require(NSDictionary(contentsOf: plURL) as? [String: String])

        #expect(Set(polish.keys) == Set(english.keys))
        #expect(polish["Individual credits"] == "Kredyty indywidualne")
        #expect(polish["Workspace"] == "Obszar roboczy")
        #expect(polish["display_mode_reset_time"] == "Godzina resetu")
        #expect(polish["display_mode_reset_time_desc"]?.contains("↻ 15:56") == true)
    }

    @Test
    func `japanese usage chart accessibility text preserves argument meanings`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let jaURL = root.appendingPathComponent("Sources/CodexBar/Resources/ja.lproj/Localizable.strings")
        let catalog = try #require(NSDictionary(contentsOf: jaURL) as? [String: String])
        let format = try #require(catalog["%d days of usage data across %d services"])

        let rendered = String(
            format: format,
            locale: Locale(identifier: "ja_JP"),
            arguments: [7, 3])

        #expect(rendered.contains("7日間"))
        #expect(rendered.contains("3サービス"))
    }

    @Test
    func `korean usage chart accessibility text preserves argument meanings`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let koURL = root.appendingPathComponent("Sources/CodexBar/Resources/ko.lproj/Localizable.strings")
        let catalog = try #require(NSDictionary(contentsOf: koURL) as? [String: String])
        let format = try #require(catalog["%d days of usage data across %d services"])

        let rendered = String(
            format: format,
            locale: Locale(identifier: "ko_KR"),
            arguments: [7, 3])

        #expect(rendered.contains("7일간"))
        #expect(rendered.contains("3개 서비스"))
    }

    private static func catalogs(
        comparing languageCode: String) throws -> (english: [String: String], localized: [String: String])
    {
        let resourcesURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/CodexBar/Resources")
        let enURL = resourcesURL.appendingPathComponent("en.lproj/Localizable.strings")
        let localizedURL = resourcesURL.appendingPathComponent("\(languageCode).lproj/Localizable.strings")
        let english = try #require(NSDictionary(contentsOf: enURL) as? [String: String])
        let localized = try #require(NSDictionary(contentsOf: localizedURL) as? [String: String])
        return (english, localized)
    }

    private static func withTemporaryDefaults(
        for testName: String,
        _ body: (UserDefaults, String) -> Void)
    {
        let suiteName = "LocalizationLanguageCatalogTests.\(testName).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        body(defaults, suiteName)
    }
}

extension LocalizationLanguageCatalogTests {
    @Test
    func `Gemini app quota guidance is translated in every catalog`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resources = root.appendingPathComponent("Sources/CodexBar/Resources")
        let key = "Gemini app limits use your browser account and are separate from Gemini CLI quotas."
        for language in AppLanguage.allCases where language != .system && language != .english {
            let url = resources.appendingPathComponent("\(language.rawValue).lproj/Localizable.strings")
            let catalog = try #require(NSDictionary(contentsOf: url) as? [String: String])
            let phrase = try #require(catalog[key], "Missing \(language.rawValue): \(key)")
            #expect(!phrase.isEmpty)
            #expect(phrase != key, "Untranslated \(language.rawValue): \(key)")
            #expect(catalog["Gemini CLI"] == "Gemini CLI")
        }
    }

    @Test
    func `credential expiry settings and alerts are translated in every language`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resources = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        let english = try #require(NSDictionary(
            contentsOf: resources.appendingPathComponent("en.lproj/Localizable.strings")) as? [String: String])
        let keys = [
            "credential_expiry_notifications_title",
            "credential_expiry_notifications_subtitle",
            "credential_expiry_notification_title",
            "credential_expiry_notification_body",
        ]
        for url in catalogs {
            let catalog = try #require(NSDictionary(contentsOf: url.appendingPathComponent("Localizable.strings"))
                as? [String: String])
            for key in keys {
                let value = try #require(catalog[key], "Missing \(key) in \(url.lastPathComponent)")
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if url.lastPathComponent != "en.lproj" {
                    #expect(value != english[key], "Untranslated \(key) in \(url.lastPathComponent)")
                }
            }
            let alertTitle = try #require(catalog["credential_expiry_notification_title"])
            #expect(alertTitle.components(separatedBy: "%@").count == 2)
            #expect(alertTitle.count(where: { $0 == "%" }) == 1)
        }
    }

    @Test
    func `settings sharing and sync prose do not fall back to English in supported languages`() {
        let keys = [
            "%@ is unavailable. Edit the widget to choose a provider.",
            "No synced Macs yet.",
            "Sync settings and providers across your Macs via iCloud",
            "Hide native Codex when OpenCodex is present",
            "No model-level history in this local snapshot",
        ]
        for language in AppLanguage.allCases where language != .system && language != .english {
            CodexBarLocalizationOverride.$appLanguage.withValue(language.rawValue) {
                for key in keys {
                    #expect(L(key) != key, "Untranslated \(language.rawValue): \(key)")
                }
            }
        }
    }
}
