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
                let content = AccountUsageMenuList(
                    group: group,
                    updatedAt: snapshot.updatedAt,
                    hidePersonalInfo: self.settings.hidePersonalInfo)
                menu.addItem(self.makeMenuCardItem(
                    content.frame(width: width, height: min(390, 68 + CGFloat(group.accounts.count) * 29)),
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
        let summary = self.group.summary(for: self.group.provider.metrics[0], at: self.now)
        HStack(spacing: 8) {
            Image(systemName: self.expanded ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.semibold))
                .frame(width: 10)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(self.group.provider.name + " · VPS").fontWeight(.semibold)
                    Spacer()
                    Text(summary.coverage).monospacedDigit()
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
    let group: AccountUsageGroup
    let updatedAt: Date
    let hidePersonalInfo: Bool
    @State private var selected: AccountUsageWindow.Metric?

    var body: some View {
        let metrics = self.group.provider.metrics.filter { metric in
            self.group.accounts.contains { $0.windows.contains { $0.metric == metric } }
        }
        let chosen = self.selected.flatMap { metrics.contains($0) ? $0 : nil } ??
            metrics.first ?? self.group.provider.metrics[0]
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(metrics, id: \.self) { metric in
                    Button {
                        self.selected = metric
                    } label: {
                        Text(metric.title)
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                chosen == metric ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08),
                                in: .rect(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen == metric ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 5)
            Divider()
            AccountUsageListView(
                group: self.group.displaying(chosen, at: Date()),
                hidePersonalInfo: self.hidePersonalInfo)
            Divider()
            HStack {
                Text(L("Usage remaining"))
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
