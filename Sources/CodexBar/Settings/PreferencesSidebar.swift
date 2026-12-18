import AppKit
import CodexBarCore
import SwiftUI

/// System Settings-style sidebar: fixed app panes on top, one row per provider below.
@MainActor
struct SettingsSidebarView: View {
    @Bindable var settings: SettingsStore
    @Bindable var store: UsageStore
    @Binding var selection: SettingsPane
    var onSelectAbout: () -> Void = {}
    var showsSortToolbar = true
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                self.content
                    .searchable(text: self.$searchText, placement: .sidebar, prompt: L("Search settings"))
                    .searchFocused(self.$searchFocused)
                    .toolbar {
                        SettingsSidebarSortToolbar(
                            settings: self.settings,
                            isOn: self.sortShortcut,
                            title: self.sortShortcutTitle,
                            help: self.sortShortcutHelp,
                            onRestore: self.restoreProviderOrder)
                            .hidden(!self.showsSortToolbar)
                    }
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        SettingsSidebarSearchField(
                            searchText: self.$searchText,
                            isFocused: self.$searchFocused)
                        SettingsSidebarSortToggle(
                            settings: self.settings,
                            isOn: self.sortShortcut,
                            title: self.sortShortcutTitle,
                            help: self.sortShortcutHelp,
                            onRestore: self.restoreProviderOrder)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 16)
                    .padding(.bottom, 8)

                    self.content
                }
                .padding(.horizontal, 8)
            }
        }
        .background {
            Button(L("Search settings")) { self.searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            List(selection: Binding(self.$selection)) {
                self.appPanesSection
                self.providersSection
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            if self.settings.canUndoProviderOrderChange, let undoID = self.settings.providerOrderUndo?.id {
                // A new reorder gets a fresh banner identity, so its fade timer restarts.
                SettingsSidebarProviderOrderBanner {
                    self.settings.undoProviderOrderChange()
                }
                .id(undoID)
            }
        }
    }

    private static let appPanes: [SettingsSidebarAppPane] = [
        SettingsSidebarAppPane(pane: .general, systemImage: "gearshape.fill", color: .gray),
        SettingsSidebarAppPane(pane: .iCloudSync, systemImage: "icloud.fill", color: .blue),
        SettingsSidebarAppPane(pane: .usageSpend, systemImage: "chart.bar.fill", color: .green),
        SettingsSidebarAppPane(pane: .notifications, systemImage: "bell.badge.fill", color: .red),
        SettingsSidebarAppPane(pane: .menuBar, systemImage: "menubar.rectangle", color: .blue),
        SettingsSidebarAppPane(pane: .menu, systemImage: "filemenu.and.selection", color: .teal),
        SettingsSidebarAppPane(pane: .advanced, systemImage: "slider.horizontal.3", color: .purple),
        SettingsSidebarAppPane(pane: .hooks, systemImage: "bolt.horizontal.circle.fill", color: .orange),
        SettingsSidebarAppPane(pane: .plugins, systemImage: "puzzlepiece.extension.fill", color: .indigo),
        SettingsSidebarAppPane(pane: .about, systemImage: "info.circle.fill", color: .green),
        SettingsSidebarAppPane(pane: .debug, systemImage: "ladybug.fill", color: .red),
    ]

    private var filteredAppPanes: [SettingsSidebarAppPane] {
        let available = Self.appPanes.filter { $0.pane != .debug || self.settings.debugMenuEnabled }
        let matching = Set(SettingsSearch.filteredPanes(available.map(\.pane), query: self.searchText))
        return available.filter { matching.contains($0.pane) }
    }

    private var appPanesSection: some View {
        Section {
            ForEach(self.filteredAppPanes, id: \.pane) { item in
                if item.pane == .about {
                    SettingsSidebarAboutRow(onSelect: self.onSelectAbout)
                } else {
                    SettingsSidebarPaneRow(pane: item.pane, systemImage: item.systemImage, color: item.color)
                }
            }
        }
    }

    private var providersSection: some View {
        let ordered = self.orderedProviders
        let visibleProviders = self.filteredProviders(ordered)
        let enabledCount = ordered.count { self.isEnabled($0) }
        return Section {
            ForEach(visibleProviders, id: \.self) { provider in
                self.providerRow(provider)
            }
            .onMove { fromOffsets, toOffset in
                guard self.canReorderProviders else { return }
                if self.settings.moveVisibleProviders(
                    visibleProviders.map(\.instanceID), fromOffsets: fromOffsets, toOffset: toOffset)
                {
                    self.settings.registerProviderOrderUndo(in: self.undoManager)
                }
            }

            if visibleProviders.isEmpty, self.filteredAppPanes.isEmpty || !self.hasSearchQuery {
                Text(self.hasSearchQuery ? L("No matching settings or providers") : L("No matching providers"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(L("Clear filters")) {
                    self.searchText = ""
                    self.settings.providersEnabledOnly = false
                }
                .buttonStyle(.plain)
            }
        } header: {
            HStack(spacing: 4) {
                Text(L("tab_providers"))
                Spacer()
                Text(String(format: L("providers_on_count"), enabledCount))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .padding(.trailing, 10)
            }
        }
    }

    private func providerRow(_ provider: UsageProvider) -> some View {
        SettingsSidebarProviderRow(
            provider: provider,
            store: self.store,
            isEnabled: self.settings.enabledBinding(for: provider, metadata: self.store.metadata(for: provider)))
            .tag(SettingsPane.provider(provider.instanceID))
            .moveDisabled(!self.canReorderProviders)
    }

    private func restoreProviderOrder() {
        if self.settings.restoreDefaultProviderOrder() { self.settings.registerProviderOrderUndo(in: self.undoManager) }
    }

    private var orderedProviders: [UsageProvider] {
        if self.settings.providersSortedByWeeklyReset {
            let ordered = self.settings.orderedFirstPartyProviders()
            let enabled = Set(self.store.enabledProvidersForDisplay())
            let active = ordered.map(\.instanceID).filter(enabled.contains)
            return self.store.providersOrderedByWeeklyReset(active).compactMap(\.firstPartyProvider)
                + ordered.filter { !enabled.contains($0.instanceID) }
        }
        guard self.settings.providersSortedAlphabetically else {
            return self.settings.orderedFirstPartyProviders()
        }
        return CodexBarConfig.alphabeticalProviderOrder(enablement: self.isEnabled)
    }

    private func isEnabled(_ provider: UsageProvider) -> Bool {
        self.settings.isProviderEnabled(provider: provider, metadata: self.store.metadata(for: provider))
    }

    private func filteredProviders(_ ordered: [UsageProvider]) -> [UsageProvider] {
        let providers = self.settings.providersEnabledOnly ? ordered.filter { self.isEnabled($0) } : ordered
        return ProvidersPane.filteredProviders(
            providers,
            query: self.searchText,
            displayName: { self.store.metadata(for: $0).displayName })
    }

    private var hasSearchQuery: Bool {
        !self.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canReorderProviders: Bool {
        !self.settings.hasAutomaticProviderSort && !self.settings.providersEnabledOnly && !self.hasSearchQuery
    }

    private var sortShortcut: Binding<Bool> {
        Binding(
            get: { self.settings.hasAutomaticProviderSort },
            set: { isOn in
                self.settings.providersSortedByWeeklyReset = false
                self.settings.providersSortedAlphabetically = isOn
            })
    }

    private var sortShortcutTitle: String {
        self.settings.providersSortedByWeeklyReset ? L("Weekly reset") : L("Sort providers alphabetically")
    }

    private var sortShortcutHelp: String {
        if self.settings.providersSortedByWeeklyReset { return L("Weekly reset") }
        return self.settings.providersSortedAlphabetically
            ? L("Sorted alphabetically (enabled first) — click to use your custom order")
            : L("Sort providers alphabetically (enabled first)")
    }
}

extension SettingsStore {
    func enabledBinding(for provider: UsageProvider, metadata: ProviderMetadata) -> Binding<Bool> {
        Binding(
            get: { self.isProviderEnabled(provider: provider, metadata: metadata) },
            set: { self.setProviderEnabled(provider: provider, metadata: metadata, enabled: $0) })
    }
}

private struct SettingsSidebarAppPane: Hashable {
    let pane: SettingsPane
    let systemImage: String
    let color: Color
}

@MainActor
private struct SettingsSidebarPaneRow: View {
    let pane: SettingsPane
    let systemImage: String
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            SettingsIconChip(systemImage: self.systemImage, color: self.color)
            Text(self.pane.title)
        }
        .tag(self.pane)
    }
}

@MainActor
private struct SettingsSidebarAboutRow: View {
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let icon = NSApplication.shared.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: SettingsIconChip.side, height: SettingsIconChip.side)
                    .accessibilityHidden(true)
            } else {
                SettingsIconChip(systemImage: "info.circle.fill", color: .green)
            }
            Text(SettingsPane.about.title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        // List selection ignores clicks on the already-selected row; this also returns a pushed subpage to About.
        .simultaneousGesture(TapGesture().onEnded { self.onSelect() })
        .tag(SettingsPane.about)
    }
}

@MainActor
struct SettingsSidebarProviderRow: View {
    let provider: UsageProvider
    @Bindable var store: UsageStore
    @Binding var isEnabled: Bool

    var body: some View {
        let name = self.store.metadata(for: self.provider).displayName
        let indicator = self.store.status(for: self.provider)?.indicator
        HStack(spacing: 8) {
            Group {
                if let brand = ProviderBrandIcon.image(for: self.provider) {
                    Image(nsImage: brand)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "circle.dotted")
                        .resizable()
                        .scaledToFit()
                }
            }
            .frame(width: 16, height: 16)
            .foregroundStyle(self.isEnabled ? .primary : .secondary)
            .accessibilityHidden(true)

            Text(name)
                .foregroundStyle(self.isEnabled ? .primary : .secondary)

            Spacer(minLength: 4)

            if self.store.refreshingProviders.contains(self.provider.instanceID) {
                ProgressView()
                    .controlSize(.mini)
            }

            if self.isEnabled, self.store.statusChecksEnabled {
                Circle()
                    .fill(Self.statusColor(for: indicator))
                    .frame(width: 6, height: 6)
                    .help(Self.statusDescription(for: indicator))
                    .accessibilityHidden(true)
            }
        }
        .opacity(self.isEnabled ? 1 : 0.62)
        .contextMenu {
            Button(self.isEnabled ? L("Disable") : L("Enable")) {
                self.isEnabled.toggle()
            }
        }
        .accessibilityLabel(Self.accessibilityLabel(
            name: name,
            isEnabled: self.isEnabled,
            statusChecksEnabled: self.store.statusChecksEnabled,
            indicator: indicator))
    }

    nonisolated static func accessibilityLabel(
        name: String,
        isEnabled: Bool,
        statusChecksEnabled: Bool,
        indicator: ProviderStatusIndicator?) -> String
    {
        guard isEnabled else { return "\(name) — \(L("Disabled"))" }
        guard statusChecksEnabled else { return name }
        return "\(name) — \(self.statusDescription(for: indicator))"
    }

    nonisolated static func statusDescription(for indicator: ProviderStatusIndicator?) -> String {
        L("Provider service status: %@", (indicator ?? .unknown).label)
    }

    nonisolated static func statusColor(for indicator: ProviderStatusIndicator?) -> Color {
        switch indicator ?? .unknown {
        case .none: .green
        case .minor: .yellow
        case .major: .orange
        case .critical: .red
        case .maintenance, .unknown: .gray
        }
    }
}

private struct SettingsSidebarProviderOrderBanner: View {
    private enum AccessibilityElement: Hashable {
        case banner
        case message
        case undo
    }

    static let visibleDuration: Duration = .seconds(4)

    let onUndo: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = true
    @State private var isHovering = false
    @FocusState private var isUndoFocused: Bool
    @AccessibilityFocusState private var accessibilityFocus: AccessibilityElement?

    private var isInteracting: Bool {
        self.isHovering || self.isUndoFocused || self.accessibilityFocus != nil
    }

    var body: some View {
        ZStack {
            if self.isVisible {
                HStack {
                    Text(L("Provider order updated"))
                        .accessibilityFocused(self.$accessibilityFocus, equals: .message)
                    Spacer(minLength: 4)
                    Button(L("Undo"), action: self.onUndo)
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .focused(self.$isUndoFocused)
                        .accessibilityFocused(self.$accessibilityFocus, equals: .undo)
                }
                .font(.caption)
                .padding(8)
                .contentShape(Rectangle())
                .onHover { self.isHovering = $0 }
                .accessibilityElement(children: .contain)
                .accessibilityFocused(self.$accessibilityFocus, equals: .banner)
                .transition(.opacity)
            }
        }
        .task(id: self.isInteracting) {
            guard !self.isInteracting else { return }
            try? await Task.sleep(for: Self.visibleDuration)
            guard !Task.isCancelled, !self.isInteracting else { return }
            withAnimation(self.reduceMotion ? nil : .easeOut(duration: 0.4)) { self.isVisible = false }
        }
    }
}

private struct SettingsSidebarSearchField: View {
    @Binding var searchText: String
    @FocusState.Binding var isFocused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(L("Search settings"), text: self.$searchText)
                .textFieldStyle(.plain)
                .focused(self.$isFocused)

            if !self.searchText.isEmpty {
                Button {
                    self.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(L("Clear"))
                }
                .buttonStyle(.plain)
            }
        }
        .font(.callout)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1))
    }
}

/// macOS 26+ sidebar toolbar group: a standard toolbar toggle (which shows its own on state) and a
/// sorting menu, so the toolbar supplies their shared Liquid Glass.
private struct SettingsSidebarSortToolbar: ToolbarContent {
    let settings: SettingsStore
    @Binding var isOn: Bool
    let title: String
    let help: String
    let onRestore: () -> Void

    var body: some ToolbarContent {
        ToolbarItemGroup {
            Toggle(isOn: self.$isOn) {
                Label(self.title, systemImage: "arrow.up.arrow.down")
            }
            .help(self.help)

            Menu {
                SettingsSidebarSortOptions(settings: self.settings, onRestore: self.onRestore)
            } label: {
                Label(L("Provider sorting"), systemImage: "chevron.down")
            }
            .menuIndicator(.hidden)
            .help(L("Provider sorting"))
        }
    }
}

private struct SettingsSidebarSortToggle: View {
    @Bindable var settings: SettingsStore
    @Binding var isOn: Bool
    let title: String
    let help: String
    let onRestore: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button {
                self.isOn.toggle()
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.callout)
                    .foregroundStyle(self.isOn ? Color.accentColor : Color.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(self.help)
            .accessibilityLabel(self.title)
            .accessibilityAddTraits(self.isOn ? .isSelected : [])

            Menu {
                SettingsSidebarSortOptions(settings: self.settings, onRestore: self.onRestore)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(self.settings.providersEnabledOnly ? Color.accentColor : Color.secondary)
                    .frame(width: 14, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Provider sorting"))
            .accessibilityLabel(L("Provider sorting"))
        }
    }
}

private struct SettingsSidebarSortOptions: View {
    @Bindable var settings: SettingsStore
    let onRestore: () -> Void

    var body: some View {
        Toggle(L("Weekly reset"), isOn: self.$settings.providersSortedByWeeklyReset)
        Divider()
        Toggle(L("Only show enabled providers"), isOn: self.$settings.providersEnabledOnly)
        Divider()
        Button(L("Restore default order"), action: self.onRestore)
            .disabled(!self.settings.canRestoreDefaultProviderOrder)
            .help(L("Also restores the provider order in the menu bar. Can be undone."))
    }
}
