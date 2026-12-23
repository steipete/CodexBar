import CodexBarCore
import Foundation

typealias ProviderMenuEntry = MenuDescriptor.Entry

struct ProviderMenuActionContext {
    let store: UsageStore
    let settings: SettingsStore
    let codexAccountPromotionCoordinator: CodexAccountPromotionCoordinator?
    let codexWorkspacesMenuEnabled: Bool
}

struct ProviderMenuLoginContext {
    let provider: UsageProvider
    let store: UsageStore
    let settings: SettingsStore
    let hasAccount: Bool
}
