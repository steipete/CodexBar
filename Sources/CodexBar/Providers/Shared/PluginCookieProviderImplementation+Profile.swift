import CodexBarCore
import Foundation
import SweetCookieKit
import SwiftUI

extension ProviderSettingsContext {
    func visiblePickers(for implementation: (any ProviderImplementation)?) -> [ProviderSettingsPickerDescriptor] {
        var pickers = implementation?.settingsPickers(context: self).filter { $0.isVisible?() ?? true } ?? []
        guard let index = pickers.firstIndex(where: \.isCookieSource),
              pickers[index].binding.wrappedValue == ProviderCookieSource.auto.rawValue else { return pickers }
        let descriptor = ProviderDescriptorRegistry.descriptor(for: self.provider)
        let order = descriptor.automaticCookieBrowsers
        guard !order.isEmpty else { return pickers }
        let saved = self.settings.providerConfig(for: self.provider)?.browserID
        let installed = order.filter(self.store.browserDetection.hasInstalledCookieStore).map(\.rawValue)
        if let choice = descriptor.automaticCookieBrowser(id: saved, source: .auto) {
            pickers[index].scopeCookieLabel(to: choice)
        }
        let unavailable = saved.map { !installed.contains($0) } ?? false
        guard installed.count > 1 || unavailable else { return pickers }
        pickers.insert(self.browserPicker(browsers: installed, automatic: true), at: index + 1)
        return pickers
    }

    func browserPicker(browsers: [String], automatic: Bool = false) -> ProviderSettingsPickerDescriptor {
        var options = browsers.map {
            ProviderSettingsPickerOption(id: $0, title: Browser(rawValue: $0)?.displayName ?? $0)
        }
        if automatic { options.insert(.init(id: "", title: "Automatic"), at: 0) }
        if let saved = self.settings.providerConfig(for: self.provider)?.browserID, !browsers.contains(saved) {
            let name = Browser(rawValue: saved)?.displayName ?? saved
            options.append(.init(id: saved, title: automatic ? L("%@ (unavailable)", name) : saved))
        }
        func selectedID() -> String {
            let config = self.settings.providerConfig(for: self.provider)
            if automatic { return config?.browserID ?? "" }
            return ProviderBrowserProfile.selected(in: config, browsers: browsers)?.browserID ?? config?.browserID ?? ""
        }
        return ProviderSettingsPickerDescriptor(
            id: "browser",
            title: L("Browser"),
            subtitle: "",
            binding: Binding(
                get: { selectedID() },
                set: { value in
                    guard browsers.contains(value) || (automatic && value.isEmpty),
                          value != selectedID() else { return }
                    self.store.clearProviderState(self.provider)
                    if automatic {
                        _ = CookieHeaderCache.clearAllScopesDetailed(provider: self.provider)
                        ProviderPluginSessionFile.clearForBrowserChange(provider: self.provider)
                    }
                    self.settings.updateProviderConfig(provider: self.provider) {
                        $0.browserID = value.isEmpty ? nil : value
                        $0.browserProfileID = nil
                    }
                }),
            options: options,
            isVisible: nil,
            onChange: nil)
    }
}

@MainActor
extension PluginCookieProviderImplementation {
    func browserProfilePicker(
        browser: String,
        context: ProviderSettingsContext,
        profiles: [BrowserProfile]? = nil) -> ProviderSettingsPickerDescriptor
    {
        let browser = Browser(rawValue: browser)
        let profiles = profiles ?? browser.flatMap { try? BrowserCookieClient().codexBarStores(for: $0) }
            .map { ProviderBrowserProfile.selectableProfiles(from: $0) } ?? []
        var seen = Set<String>()
        var options = [ProviderSettingsPickerOption(id: "", title: L("Select profile…"))]
        options += profiles.filter { seen.insert($0.id).inserted }.map {
            ProviderSettingsPickerOption(id: $0.id, title: $0.name, localizesTitle: false)
        }
        if let saved = context.settings.providerConfig(for: self.id)?.browserProfileID,
           !saved.isEmpty, !seen.contains(saved)
        {
            options.append(.init(
                id: saved,
                title: L("Unavailable profile: %@", URL(fileURLWithPath: saved).lastPathComponent)))
        }
        return ProviderSettingsPickerDescriptor(
            id: "browser-profile",
            title: L("Browser profile"),
            subtitle: L(
                "Read only the selected %@ profile. Accounts are never selected automatically.",
                browser?.displayName ?? "browser"),
            binding: Binding(
                get: { context.settings.providerConfig(for: self.id)?.browserProfileID ?? "" },
                set: { value in
                    guard let browsers = self.spec.webSource?.settingsSection?.selectedProfileBrowsers,
                          let selected = ProviderBrowserProfile.selected(
                              in: context.settings.providerConfig(for: self.id), browsers: browsers),
                          selected.browserID == browser?.rawValue
                    else { return }
                    context.store.clearProviderState(self.id)
                    context.settings.updateProviderConfig(provider: self.id) {
                        $0.browserProfileID = value.isEmpty ? nil : value
                    }
                }),
            options: options,
            isVisible: nil,
            onChange: nil,
            trailingActions: [ProviderCookieRefreshAction.descriptor(
                provider: self.id, cookieSource: { .auto }, context: context)])
    }
}
