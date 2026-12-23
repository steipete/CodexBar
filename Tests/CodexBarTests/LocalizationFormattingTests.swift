import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct LocalizationFormattingTests {
    @Test
    func `Arabic formatted integers use the selected resource number system`() {
        CodexBarLocalizationOverride.$appLanguage.withValue("ar") {
            #expect(L("%d%% in reserve", 12) == "١٢% في الاحتياط")
            #expect(L("%d%% in reserve", 12).contains(codexBarLocalizedInteger(12)))
        }
    }

    @Test
    func `Italian quota notifications preserve thresholds and window labels`() {
        CodexBarLocalizationOverride.$appLanguage.withValue("it") {
            #expect(L("quota_warning_notification_body", "20%", 15, "settimanale") ==
                "Rimane 20%. Hai raggiunto la soglia di avviso del 15% per la quota settimanale.")
            #expect(L("quota_warning_notification_title", "Codex", "settimanale") ==
                "Quota settimanale di Codex quasi esaurita")
        }
    }

    @Test
    func `Czech quota windows inflect both counts independently`() {
        CodexBarLocalizationOverride.$appLanguage.withValue("cs") {
            let key = "≈%d full 5h windows of weekly left · %d windows until reset"
            #expect(L(key, 1, 3) == "Zbývá ≈1 celé 5h okno z týdenního limitu · 3 okna do obnovení")
            #expect(L(key, 3, 5) == "Zbývají ≈3 celá 5h okna z týdenního limitu · 5 oken do obnovení")
            #expect(L(key, 5, 1) == "Zbývá ≈5 celých 5h oken z týdenního limitu · 1 okno do obnovení")
        }
    }

    @Test(arguments: ["ru", "pl", "ar"])
    func `generic formatter follows the plural rules of the selected resources`(language: String) {
        CodexBarLocalizationOverride.$appLanguage.withValue(language) {
            let key = "≈%d full 5h windows of weekly left · %d windows until reset"
            for count in [0, 1, 2, 5, 21, 101] {
                #expect(L(key, 0, count) == String(
                    format: L(key), locale: codexBarLocalizedResourceLocale(), arguments: [0, count]))
            }
        }
    }

    @Test(arguments: [("ar", true), ("fa", true), ("en", false), ("zh-Hans", false), ("zz", false)])
    func `layout direction follows the resolved resource including fallback`(language: String, rtl: Bool) {
        CodexBarLocalizationOverride.$appLanguage.withValue(language) {
            #expect(codexBarLocalizedLayoutDirection() == (rtl ? .rightToLeft : .leftToRight))
        }
    }

    @Test
    func `SwiftUI localization modifier overrides the inherited system environment`() throws {
        try CodexBarLocalizationOverride.$appLanguage.withValue("ar") {
            let capture = EnvironmentCapture()
            let renderer = ImageRenderer(content: EnvironmentProbe(capture: capture)
                .codexBarLocalized()
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.layoutDirection, .leftToRight))
            _ = try #require(renderer.nsImage)
            #expect(capture.direction == .rightToLeft)
            #expect(capture.locale?.language.languageCode?.identifier == "ar")
        }
    }

    @MainActor
    private final class EnvironmentCapture {
        var locale: Locale?
        var direction: LayoutDirection?
    }

    private struct EnvironmentProbe: View {
        @Environment(\.locale) private var locale
        @Environment(\.layoutDirection) private var direction
        let capture: EnvironmentCapture

        var body: some View {
            self.capture.locale = self.locale
            self.capture.direction = self.direction
            return Text(verbatim: "fixture").frame(width: 80, height: 30)
        }
    }
}
