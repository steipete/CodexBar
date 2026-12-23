import CodexBarCore
import Foundation

enum CodexBarLocalizationOverride {
    @TaskLocal static var appLanguage: String?
}

enum AppLanguagePreferenceMigration {
    private static let appleLanguagesKey = "AppleLanguages"

    static func clearLegacyOverrideIfOwned(
        storedAppLanguage: String,
        defaults: UserDefaults = .standard)
    {
        let language = storedAppLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !language.isEmpty,
              defaults.stringArray(forKey: self.appleLanguagesKey) == [language]
        else { return }

        defaults.removeObject(forKey: self.appleLanguagesKey)
    }
}

private func appLanguageDefaults() -> UserDefaults {
    if Bundle.main.bundleIdentifier != nil {
        return .standard
    }
    if UserDefaults.standard.object(forKey: "appLanguage") != nil {
        return .standard
    }
    // Fallback for running outside a .app bundle (swift run / debug builds)
    return UserDefaults(suiteName: "CodexBar") ?? .standard
}

private let isRunningTestsProcessAtStartup = TestProcessSafety.isRunning

private func resolvedAppLanguage() -> String {
    if let override = CodexBarLocalizationOverride.appLanguage {
        return override
    }
    if isRunningTestsProcessAtStartup {
        return "en"
    }
    return appLanguageDefaults().string(forKey: "appLanguage") ?? ""
}

func codexBarLocalizationSignature() -> String {
    resolvedAppLanguage()
}

/// The packaged resources are fixed for the process. Only the language selection changes.
let codexBarResourceBundle = codexBarLocalizationResourceBundle(mainBundle: .main)

private enum LocalizationBundleCache {
    static let english = lprojBundle(named: "en", in: codexBarResourceBundle)
    private static let lock = NSLock()
    private nonisolated(unsafe) static var bundles: [String: Bundle] = [:]

    static func bundle(for language: String) -> Bundle {
        if let cached = self.lock.withLock({ self.bundles[language] }) { return cached }

        // Keep filesystem lookups outside the lock on a language change (#1347).
        let preferred = language.isEmpty ? Bundle.preferredLocalizations(
            from: codexBarResourceBundle.localizations.filter { $0 != "Base" },
            forPreferences: Locale.preferredLanguages).first : language
        let resolved = preferred.flatMap { lprojBundle(named: $0, in: codexBarResourceBundle) }
            ?? self.english ?? codexBarResourceBundle
        self.lock.withLock { self.bundles[language] = resolved }
        return resolved
    }

    static func reset() {
        self.lock.withLock { self.bundles.removeAll() }
    }
}

func codexBarLocalizationResourceBundle(mainBundle: Bundle) -> Bundle {
    let bundleName = "CodexBar_CodexBar"
    guard mainBundle.bundleURL.pathExtension == "app" else {
        return Bundle.module
    }

    if let url = mainBundle.url(forResource: bundleName, withExtension: "bundle"),
       let bundle = Bundle(url: url)
    {
        return bundle
    }

    if let resourceURL = mainBundle.resourceURL?.absoluteURL,
       let bundle = Bundle(url: resourceURL.appendingPathComponent("\(bundleName).bundle"))
    {
        return bundle
    }

    return mainBundle
}

func localizedBundle() -> Bundle {
    LocalizationBundleCache.bundle(for: resolvedAppLanguage())
}

private func lprojBundle(named language: String, in resourceBundle: Bundle) -> Bundle? {
    let lowercased = language.lowercased()
    let candidates = language == lowercased ? [language] : [language, lowercased]
    for candidate in candidates where !candidate.isEmpty {
        if let path = resourceBundle.path(forResource: candidate, ofType: "lproj"),
           let bundle = Bundle(path: path)
        {
            return bundle
        }
    }
    return nil
}

func L(_ key: String) -> String {
    L(key, language: resolvedAppLanguage())
}

func L(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: L(key), locale: codexBarLocalizedResourceLocale(), arguments: arguments)
}

func L(_ key: String, language: String) -> String {
    codexBarLocalizedString(
        key, bundle: LocalizationBundleCache.bundle(for: language), resourceBundle: codexBarResourceBundle)
}

/// Uses an explicit duration for Simplified Chinese quota surfaces while preserving the generic
/// `Session` translation for conversations and other non-quota UI.
func localizedSessionQuotaLabel(_ label: String, windowMinutes: Int?) -> String {
    let localizedLabel = L(label)
    guard label == "Session",
          localizedBundle().bundleURL.lastPathComponent.caseInsensitiveCompare("zh-Hans.lproj") == .orderedSame,
          let windowMinutes
    else { return localizedLabel }

    if windowMinutes == 7 * 24 * 60 {
        return L("Weekly")
    }
    guard (60...(12 * 60)).contains(windowMinutes), windowMinutes.isMultiple(of: 60) else {
        return localizedLabel
    }
    return "\(codexBarLocalizedInteger(windowMinutes / 60)) \(L("Hour"))"
}

func codexBarLocalizedLocale() -> Locale {
    codexBarLocale(forLanguage: resolvedAppLanguage())
}

/// Returns the locale of the resource bundle currently selected by `L`.
///
/// This can differ from `Locale.current` when the app falls back to a supported language. Plural
/// formatting must use this locale so it follows the same language as the resolved strings.
func codexBarLocalizedResourceLocale() -> Locale {
    let bundleURL = localizedBundle().bundleURL
    guard bundleURL.pathExtension == "lproj" else {
        return codexBarLocalizedLocale()
    }
    return codexBarLocale(forLanguage: bundleURL.deletingPathExtension().lastPathComponent)
}

private func codexBarLocale(forLanguage language: String) -> Locale {
    guard !language.isEmpty else { return .current }
    let normalized = language.lowercased()
    if normalized == "ar" || normalized.hasPrefix("ar-") {
        return Locale(identifier: "\(language)@numbers=arab")
    }
    switch normalized {
    case "zh-hans":
        return Locale(identifier: "zh-Hans")
    case "zh-hant":
        return Locale(identifier: "zh-Hant")
    case "pt-br":
        return Locale(identifier: "pt-BR")
    default:
        return Locale(identifier: language)
    }
}

func codexBarLocalizedInteger(_ value: Int) -> String {
    value.formatted(.number.locale(codexBarLocalizedLocale()))
}

func codexBarLocalizedString(_ key: String, bundle: Bundle, resourceBundle: Bundle) -> String {
    let value = bundle.localizedString(forKey: key, value: nil, table: nil)
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty, value != key {
        return value
    }

    guard bundle.bundleURL.lastPathComponent != "en.lproj" else { return trimmed.isEmpty ? key : value }
    let englishBundle = resourceBundle === codexBarResourceBundle
        ? LocalizationBundleCache.english : lprojBundle(named: "en", in: resourceBundle)
    guard let englishBundle else {
        return trimmed.isEmpty ? key : value
    }

    let fallback = englishBundle.localizedString(forKey: key, value: nil, table: nil)
    return fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? key : fallback
}

func resetCodexBarLocalizationCache() {
    LocalizationBundleCache.reset()
}

func configureUsageFormatterLocalizationProvider() {
    UsageFormatter.setLocalizationProvider { L($0) }
    UsageFormatter.setLocaleProvider {
        codexBarLocalizedLocale()
    }
}
