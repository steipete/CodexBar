import CodexBarCore
import Foundation

struct MenuBarLayoutResetText: Hashable {
    let value: String?

    init(
        window: MenuBarLayoutRenderWindow?,
        balance: String? = nil,
        provider: ProviderInstanceID,
        now: Date,
        absolute: Bool)
    {
        let metadata = provider.firstPartyProvider.map { ProviderDescriptorRegistry.descriptor(for: $0).metadata }
        // Balance-only providers keep their documented legacy reset-token balance aliases.
        let fallback = metadata?.usesDetailBackedWindow == true && metadata?.balanceOnly != true ? nil
            : window?.resetDescription ?? balance
        self.value = window?.resetsAt.map { date in
            MenuBarDisplayText.formattedTime(date, style: absolute ? .absolute : .countdown, now: now)
        } ?? fallback
    }
}

extension MenuBarLayoutRenderer {
    static func resetText(
        for token: MenuBarLayoutToken,
        data: MenuBarLayoutRenderData,
        now: Date) -> MenuBarLayoutResetText?
    {
        let window = self.resetWindow(for: token, data: data)
        // Without an automatic window, Auto % resolves to the balance; its reset tokens show the same amount.
        let balance = token.resetWindow == .automatic && data.automatic == nil ? data.automaticText : nil
        guard window != nil || balance != nil else { return nil }
        return MenuBarLayoutResetText(
            window: window,
            balance: balance,
            provider: data.provider,
            now: now,
            absolute: token.resetIsAbsolute)
    }

    static func resetWindow(
        for token: MenuBarLayoutToken,
        data: MenuBarLayoutRenderData) -> MenuBarLayoutRenderWindow?
    {
        if let id = token.extraResetID {
            guard let window = data.extraWindow(id)?.window, window.resetsAt != nil else { return nil }
            return window
        }
        return token.resetWindow.flatMap { self.window($0, data: data) }
    }

    static func window(
        _ percentWindow: PercentWindow,
        data: MenuBarLayoutRenderData)
        -> MenuBarLayoutRenderWindow?
    {
        switch percentWindow {
        case .session: data.session
        case .weekly: data.weekly
        case .scopedWeekly: data.scopedWeekly
        case .automatic: data.automatic
        case .spend: data.spend
        }
    }
}
