import CodexBarCore
import Foundation

struct JetBrainsProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .jetbrains

    /// JetBrains AI reads a local IDE quota file and has no CLI/version detector, so the default
    /// detail line and version row ("jetbrains not detected") would misleadingly read as "IDE not found".
    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation(showsVersionInSettings: false) { _ in "local" }
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        let path = context.settings.jetbrainsIDEBasePath
        return .jetbrains(.init(ideBasePath: path.isEmpty ? nil : path))
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        let detectedIDEs = JetBrainsIDEDetector.detectInstalledIDEs(includeMissingQuota: true)
        guard !detectedIDEs.isEmpty else { return [] }

        let options = [ProviderSettingsPickerOption(id: "", title: "Auto-detect")] + detectedIDEs.map {
            ProviderSettingsPickerOption(id: $0.basePath, title: $0.displayName)
        }

        return [
            ProviderSettingsPickerDescriptor(
                id: "jetbrains.ide",
                title: "JetBrains IDE",
                subtitle: "Select the IDE to monitor",
                binding: context.binding(\.jetbrainsIDEBasePath),
                options: options,
                isVisible: nil,
                onChange: nil,
                trailingText: {
                    guard context.settings.jetbrainsIDEBasePath.isEmpty else { return nil }
                    return JetBrainsIDEDetector.detectLatestIDE()?.displayName
                }),
        ]
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            ProviderSettingsFieldDescriptor(
                id: "jetbrains.customPath",
                title: "Custom Path",
                subtitle: "Override auto-detection with a custom IDE base path",
                kind: .plain,
                placeholder: "~/Library/Application Support/JetBrains/IntelliJIdea2024.3",
                binding: context.binding(\.jetbrainsIDEBasePath),
                actions: [],
                isVisible: {
                    let detectedIDEs = JetBrainsIDEDetector.detectInstalledIDEs()
                    return detectedIDEs.isEmpty || !context.settings.jetbrainsIDEBasePath.isEmpty
                }),
        ]
    }

    @MainActor
    func runLoginFlow(context: ProviderLoginContext) async -> Bool {
        await context.controller.runJetBrainsLoginFlow()
        return false
    }
}
