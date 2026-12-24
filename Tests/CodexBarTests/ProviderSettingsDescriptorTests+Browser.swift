import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

extension ProviderSettingsDescriptorTests {
    @Test(ProviderTransportRegressionFixtures())
    func `switching browsers discards the saved Notion session before returning to automatic`() throws {
        let fixture = try self.makeSettingsFixture(suite: #function)
        let picker = fixture.settingsContext(provider: .notion).browserPicker(browsers: ["brave"], automatic: true)
        let url = ProviderSessionStoreFile.url(for: "notion-session.json")
        try CredentialFileWriter.writePrivate(Data(#"{"tokenV2":"fixture"}"#.utf8), to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        picker.binding.wrappedValue = "brave"
        picker.binding.wrappedValue = ""
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test(ProviderTransportRegressionFixtures())
    func `automatic browser choice follows store availability and retains missing selections`() throws {
        let browsers = BrowserDetection(
            homeDirectory: "/fixtures/browser",
            cacheTTL: 600,
            now: Date.init,
            fileExists: { path in
                if path.hasSuffix(".app") {
                    return path.hasSuffix("/Google Chrome.app") || path.hasSuffix("/Brave Browser.app")
                }
                return path.contains("/Google/Chrome") || path.contains("/BraveSoftware/Brave-Browser")
            },
            directoryContents: { _ in ["Default"] },
            applicationURLs: { [] },
            profileAccessIssue: { _ in nil })
        let single = BrowserDetection(
            homeDirectory: "/fixtures/one",
            cacheTTL: 600,
            now: Date.init,
            fileExists: { $0.hasSuffix("/Google Chrome.app") || $0.contains("/Google/Chrome") },
            directoryContents: { _ in ["Default"] },
            applicationURLs: { [] },
            profileAccessIssue: { _ in nil })
        let one = try self.makeSettingsFixture(suite: "single-store", browserDetection: single)
        one.settings.updateProviderConfig(provider: .gemini) { $0.source = .web }
        let singleContext = one.settingsContext(provider: .gemini)
        func singlePicker() -> ProviderSettingsPickerDescriptor? {
            singleContext.visiblePickers(for: GeminiProviderImplementation()).first { $0.id == "browser" }
        }
        #expect(singlePicker() == nil)
        one.settings.updateProviderConfig(provider: .gemini) { $0.browserID = "chrome" }
        #expect(singlePicker() == nil)
        one.settings.updateProviderConfig(provider: .gemini) { $0.browserID = "firefox" }
        #expect(singlePicker()?.options.last?.title == L("%@ (unavailable)", "Firefox"))
        let fixture = try self.makeSettingsFixture(suite: #function, browserDetection: browsers)
        let context = fixture.settingsContext(provider: .gemini)
        let implementation = GeminiProviderImplementation()
        func pickers() -> [ProviderSettingsPickerDescriptor] { context.visiblePickers(for: implementation) }
        #expect(!pickers().contains { $0.id == "browser" })
        fixture.settings.updateProviderConfig(provider: .gemini) { $0.source = .web }
        #expect(pickers().map(\.id) == [
            "gemini-usage-source", "gemini-cookie-source", "browser", "gemini-account-index",
        ])
        let picker = try #require(pickers().first { $0.id == "browser" })
        #expect(picker.options.map(\.id) == ["", "chrome", "brave"])
        #expect(picker.binding.wrappedValue.isEmpty)
        fixture.store.snapshots[.gemini] = UsageSnapshot(primary: nil, secondary: nil, updatedAt: .now)
        CookieHeaderCache.store(provider: .gemini, cookieHeader: "session=other", sourceLabel: "Chrome")
        #expect(CookieHeaderCache.load(provider: .gemini) != nil)
        picker.binding.wrappedValue = "brave"
        #expect(fixture.store.snapshots[.gemini] == nil)
        #expect(CookieHeaderCache.load(provider: .gemini) == nil)
        let snapshot = ProviderRegistry.makeSettingsSnapshot(
            provider: .gemini, settings: fixture.settings, tokenOverride: nil)
        #expect(snapshot.browserID == "brave")
        picker.binding.wrappedValue = ""
        #expect(fixture.settings.providerConfig(for: .gemini)?.browserID == nil)
        for source in [ProviderCookieSource.manual, .off] {
            fixture.settings.geminiCookieSource = source
            #expect(!pickers().contains { $0.id == "browser" })
        }
    }
}
