import AppKit
import CodexBarCore
import SwiftUI

extension StatusItemController {
    func refreshAccountUsageSnapshot() {
        guard !SettingsStore.isRunningTests else { return }
        let url = CodexBarConfigStore.defaultURL().deletingLastPathComponent()
            .appendingPathComponent("account-usage.json")
        let next = AccountUsageSnapshot.load(from: url)
        guard next != self.accountUsageSnapshot || self.expandedUsageProvider != nil || next != nil else { return }
        self.expandedUsageProvider = nil
        self.accountUsageSnapshot = next
        self.invalidateMenus()
    }

    /// Keep the main switcher and action section in place while inspecting remote accounts.
    func addAccountUsageItems(
        to menu: NSMenu,
        selection: ProviderSwitcherSelection,
        width: CGFloat,
        captureMenu: NSMenu) -> Bool
    {
        guard let snapshot = self.accountUsageSnapshot else { return false }
        let now = Date()
        let stale = snapshot.isStale(at: now)
        let showAll = selection == .overview || !self.shouldMergeIcons ||
            self.store.enabledFirstPartyProvidersForDisplay().count <= 1
        var inspecting = false
        for group in snapshot.groups where !group.accounts.isEmpty {
            guard showAll || selection.provider?.rawValue == group.provider.rawValue else { continue }
            let expanded = self.expandedUsageProvider == group.provider
            let id = "remote-usage-" + group.provider.rawValue
            let header = AccountUsageHeader(group: group, now: now, stale: stale, expanded: expanded)
            let item = self.makeMenuCardItem(
                header.frame(width: width),
                id: id,
                width: width,
                onClick: { [weak self, weak captureMenu] in
                    guard let self, let captureMenu else { return }
                    self.expandedUsageProvider = expanded ? nil : group.provider
                    self.invalidateMenus()
                    self.deferSwitcherMenuRebuildIfStillVisible(captureMenu, provider: selection.provider)
                })
            menu.addItem(item)
            if expanded {
                inspecting = true
                let screen = captureMenu.items.first?.view?.window?.screen ?? NSScreen.main
                let layout = AccountUsageListLayout(
                    count: group.accounts.count,
                    screenHeight: screen?.visibleFrame.height ?? 800)
                let content = AccountUsageMenuList(
                    layout: layout,
                    group: group,
                    updatedAt: snapshot.updatedAt,
                    hidePersonalInfo: self.settings.hidePersonalInfo)
                menu.addItem(self.makeMenuCardItem(
                    content.frame(width: width, height: layout.height),
                    id: id + "-list",
                    width: width,
                    containsInteractiveControls: true))
            }
        }
        if inspecting { menu.addItem(.separator()) }
        return inspecting
    }
}

struct AccountUsageHeader: View {
    let group: AccountUsageGroup
    let now: Date
    let stale: Bool
    let expanded: Bool
    @Environment(\.menuItemHighlighted) private var highlighted

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: self.expanded ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.semibold))
                .frame(width: 10)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(self.group.provider.name + " · VPS").fontWeight(.semibold)
                    Spacer()
                    Text(L("%@ accounts", String(self.group.accounts.count))).monospacedDigit()
                }
                HStack(spacing: 8) {
                    if self.stale {
                        Text(L("stale data"))
                    } else {
                        Text(L("metric_pref_average"))
                        ForEach(self.group.provider.metrics.prefix(2), id: \.self) { metric in
                            Text("\(metric.title) \(self.group.summary(for: metric, at: self.now).percent)")
                        }
                        Text(L("left"))
                    }
                }
                .font(.caption)
                .foregroundStyle(MenuHighlightStyle.secondary(self.highlighted))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
        .foregroundStyle(MenuHighlightStyle.primary(self.highlighted))
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(self.expanded ? L("Hide details") : L("Show details"))
    }
}

struct AccountUsageMenuList: View {
    let layout: AccountUsageListLayout
    let group: AccountUsageGroup
    let updatedAt: Date
    let hidePersonalInfo: Bool
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let stale = context.date.timeIntervalSince(self.updatedAt) > 15 * 60
            VStack(spacing: 0) {
                if !stale {
                    HStack(spacing: 8) {
                        ForEach(self.group.statusCounts(at: context.date), id: \.state) { item in
                            Text("\(item.count) \(item.state.title)")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.bottom, 5)
                }
                HStack(spacing: 6) {
                    Text(L("Account")).padding(.leading, 18)
                    Spacer(minLength: 0)
                    ForEach(self.group.provider.metrics.prefix(2), id: \.self) { metric in
                        HStack(spacing: 3) {
                            Circle().fill(metric.tint).frame(width: 6, height: 6)
                            Text(metric.title).lineLimit(1).minimumScaleFactor(0.75)
                        }
                        .frame(width: AccountUsageListView.columnWidth)
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 5)
                Divider()
                AccountUsageListView(
                    rowHeight: self.layout.rowHeight,
                    group: self.group,
                    hidePersonalInfo: self.hidePersonalInfo,
                    now: context.date,
                    stale: stale)
                Divider()
                HStack {
                    Text(stale ? L("stale data") : L("Usage remaining"))
                    Spacer()
                    Text(L("Updated"))
                    Text(self.updatedAt, style: .time)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 5)
            }
        }
    }
}
