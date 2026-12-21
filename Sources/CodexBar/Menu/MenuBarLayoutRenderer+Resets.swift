import CodexBarCore
import Foundation

struct MenuBarLayoutResetText: Hashable {
    let value: String?
    /// The full countdown for VoiceOver when `value` is compacted; nil otherwise. Part of the render cache key,
    /// so a cached title is not reused once the spoken countdown changes behind an unchanged compact value.
    let spokenValue: String?

    /// The text VoiceOver should read for this reset.
    var accessibleValue: String? {
        self.spokenValue ?? self.value
    }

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
        guard let date = window?.resetsAt else {
            self.value = fallback
            self.spokenValue = nil
            return
        }
        let full = MenuBarDisplayText.formattedTime(date, style: absolute ? .absolute : .countdown, now: now)
        if compactCountdown, !absolute {
            self.value = UsageFormatter.resetCountdownCompact(from: date, now: now)
            self.spokenValue = full
        } else {
            self.value = full
            self.spokenValue = nil
        }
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
