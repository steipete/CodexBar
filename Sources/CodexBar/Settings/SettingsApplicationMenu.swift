import AppKit

@MainActor
enum SettingsApplicationMenu {
    static let fallbackItemIdentifier = NSUserInterfaceItemIdentifier("com.steipete.codexbar.settings-fallback")

    enum RepairResult: Equatable {
        case unchanged(isFallback: Bool)
        case retryNeeded
        case repaired(previousCount: Int, installedFallback: Bool)
        case missingApplicationMenu
    }

    static func ensureSingleItem(
        in mainMenu: NSMenu,
        localizedTitle: String,
        target: AnyObject,
        action: Selector,
        allowMissingItemRepair: Bool = false)
        -> RepairResult
    {
        guard let applicationMenu = mainMenu.items.first?.submenu else {
            return .missingApplicationMenu
        }
        let candidates = applicationMenu.items.enumerated().filter { _, item in
            item.title == localizedTitle || item.keyEquivalent == ","
        }
        if candidates.count == 1,
           let candidate = candidates.first,
           candidate.element.title == localizedTitle,
           candidate.element.action != nil
        {
            return .unchanged(isFallback: candidate.element.identifier == self.fallbackItemIdentifier)
        }
        if candidates.isEmpty, !allowMissingItemRepair {
            return .retryNeeded
        }

        let previousCount = candidates.count
        if candidates.count > 1,
           let nativeCandidate = candidates.first(where: {
               $0.element.identifier != self.fallbackItemIdentifier
                   && $0.element.title == localizedTitle
                   && $0.element.action != nil
           })
        {
            for candidate in candidates.reversed() where candidate.element !== nativeCandidate.element {
                applicationMenu.removeItem(candidate.element)
            }
            return .repaired(previousCount: previousCount, installedFallback: false)
        }

        let preferredIndex = candidates.first?.offset
            ?? applicationMenu.items.firstIndex(where: \.isSeparatorItem).map { $0 + 1 }
            ?? applicationMenu.items.count
        for candidate in candidates.reversed() {
            applicationMenu.removeItem(candidate.element)
        }

        let item = NSMenuItem(title: localizedTitle, action: action, keyEquivalent: ",")
        item.identifier = self.fallbackItemIdentifier
        item.keyEquivalentModifierMask = .command
        item.target = target
        applicationMenu.insertItem(item, at: min(preferredIndex, applicationMenu.items.count))
        return .repaired(previousCount: previousCount, installedFallback: true)
    }
}
