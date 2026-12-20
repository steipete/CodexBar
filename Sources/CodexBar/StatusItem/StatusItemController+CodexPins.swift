import AppKit
import CodexBarCore

extension StatusItemController {
    func shortcutStatusItem(for provider: UsageProvider) -> NSStatusItem {
        if provider == .codex, let first = self.settings.codexMenuBarPins.first,
           let item = self.codexPinItems[first.id] { return item }
        return self.lazyStatusItem(for: provider)
    }

    func syncCodexPins(_ pins: [CodexMenuBarPin]) {
        for id in Array(self.codexPinItems.keys) where !pins.contains(where: { $0.id == id }) {
            guard let item = self.codexPinItems.removeValue(forKey: id) else { continue }
            item.menu?.cancelTrackingWithoutAnimation()
            if let submenu = item.menu?.items.compactMap(\.submenu).first {
                let key = ObjectIdentifier(submenu)
                self.removeMenuLifecycleState(key)
                self.menuProviders[key] = nil
            }
            item.menu = nil
            self.removeStatusItemPreservingPlacement(item)
            if !self.settings.codexMenuBarPins.contains(where: { $0.id == id }) {
                let name = StatusItemIdentity.codexPin(id).autosaveName
                let key = MenuBarStatusItemPlacementPreflight.preferredPositionKey(autosaveName: name)
                self.settings.userDefaults.removeObject(forKey: key)
            }
        }
        for pin in pins {
            let item = self.codexPinItems[pin.id] ?? Self.makeStatusItem(
                create: self.statusBar.statusItem(withLength:),
                identity: .codexPin(pin.id),
                defaults: self.settings.userDefaults,
                legacyDefaultItemIndex: nil,
                onCreated: { self.codexPinItems[pin.id] = $0 })
            if item.menu == nil { item.menu = self.makeCodexPinMenu() }
            self.setStatusItemVisiblePreservingPlacement(item, true)
        }
    }

    private func makeCodexPinMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for _ in 0..<3 {
            menu.addItem(withTitle: "", action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        let refresh = menu.addItem(withTitle: L("Refresh"), action: #selector(self.refreshCodexPins), keyEquivalent: "")
        refresh.target = self
        let full = menu.addItem(withTitle: "Codex", action: nil, keyEquivalent: "")
        full.submenu = self.makeMenu(for: .codex)
        let settings = menu.addItem(
            withTitle: L("Settings..."), action: #selector(self.showProviderSettings(_:)), keyEquivalent: "")
        settings.representedObject = UsageProvider.codex.rawValue
        settings.target = self
        return menu
    }

    @objc private func refreshCodexPins() {
        self.startManualRefresh(
            for: UsageProvider.codex.instanceID,
            originatingMenuID: nil,
            originatingMenuInteractionGeneration: nil)
    }

    func renderCodexPins() {
        guard !self.codexPinItems.isEmpty, !self.hasPreparedForAppShutdown else { return }
        let accounts = self.settings.codexVisibleAccountProjectionForMenuDisplay?.visibleAccounts ?? []
        let unique = CodexMenuBarPin.uniqueAccounts(accounts)
        let now = Date()
        for pin in self.settings.activeCodexMenuBarPins {
            guard let item = self.codexPinItems[pin.id], let button = item.button else { continue }
            let account = unique[pin.owner]
            let snapshot = pin.reading(account: account, records: self.store.codexAccountSnapshots)
            let label = L("Account %@", String(pin.number))
            let title = self.settings.hidePersonalInfo ? label : account?.menuDisplayName ?? label
            var data = self.store.menuBarLayoutRenderData(
                provider: .codex,
                snapshot: snapshot,
                iconKey: "codex-pin-\(pin.number)",
                accountLabel: nil,
                costs: MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil),
                includeLocalDerivedData: false,
                now: now)
            data.accountLabel = "\(pin.number)·"
            data.weekly = CodexMenuBarPin.currentWindow(data.weekly, now: now)
            var options = self.menuBarLayoutRenderOptions(
                forInstanceID: UsageProvider.codex.instanceID,
                button: button,
                now: now)
            options.isStale = data.weekly == nil
            let rendered = self.menuBarLayoutRenderer.render(
                layout: MenuBarLayout(lines: [[.icon, .accountLabel, .percent(window: .weekly)]]),
                data: data,
                icon: self.brandIcon(.codex),
                options: options)
            item.length = Self.applyMenuBarLayoutContent(rendered, for: button, gap: self.settings.menuBarLayoutGap)
            button.toolTip = title
            item.menu?.item(at: 0)?.title = title
            item.menu?.item(at: 1)?.title = self.pinMetric(L("Session"), data.session, now: now)
            item.menu?.item(at: 2)?.title = self.pinMetric(L("Weekly"), data.weekly, now: now)
        }
    }

    private func pinMetric(_ label: String, _ window: MenuBarLayoutRenderWindow?, now: Date) -> String {
        guard let window = CodexMenuBarPin.currentWindow(window, now: now) else { return "\(label) —" }
        let used = self.settings.usageBarsShowUsed
        let value = used ? window.usedPercent : window.remainingPercent
        return "\(label)  \(String(format: "%.0f%%", value)) \(used ? L("used") : L("left"))"
    }
}

extension CodexMenuBarPin {
    static func currentWindow(_ window: MenuBarLayoutRenderWindow?, now: Date) -> MenuBarLayoutRenderWindow? {
        guard let window, window.usedPercent.isFinite, window.resetsAt.map({ $0 > now }) ?? true else { return nil }
        return window
    }
}
