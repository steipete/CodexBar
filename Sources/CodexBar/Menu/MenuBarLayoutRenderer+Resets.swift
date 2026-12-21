import CodexBarCore
import Foundation

struct MenuBarLayoutResetText: Hashable {
    let value: String?

    init(
        window: MenuBarLayoutRenderWindow?,
        provider: ProviderInstanceID,
        now: Date,
        absolute: Bool,
        compactCountdown: Bool = false)
    {
        let metadata = provider.firstPartyProvider.map { ProviderDescriptorRegistry.descriptor(for: $0).metadata }
        // Balance-only providers keep their documented legacy reset-token balance aliases.
        let fallback = metadata?.usesDetailBackedWindow == true && metadata?.balanceOnly != true ? nil : window?
            .resetDescription
        self.value = window?.resetsAt.map { date in
            if compactCountdown, !absolute {
                return UsageFormatter.resetCountdownCompact(from: date, now: now)
            }
            return MenuBarDisplayText.formattedTime(date, style: absolute ? .absolute : .countdown, now: now)
        } ?? fallback
    }
}

extension MenuBarLayoutRenderer {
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
