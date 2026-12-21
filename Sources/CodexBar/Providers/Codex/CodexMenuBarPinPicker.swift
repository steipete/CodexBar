import CodexBarCore
import SwiftUI

struct CodexMenuBarPinPicker: View {
    let state: CodexAccountsSectionState
    let settings: SettingsStore
    let refresh: () -> Void

    var body: some View {
        let pins = self.settings.codexMenuBarPins
        let accounts = CodexMenuBarPin.uniqueAccounts(self.state.visibleAccounts)
        if accounts.count > 1 || !pins.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(L("Menu bar")) · \(L("Weekly usage"))")
                    .font(.headline)
                if self.settings.mergeIcons {
                    Button("\(L("Disable")) · \(L("Merge Icons"))") { self.settings.mergeIcons = false }
                } else if self.settings.codexUsageDataSource != .oauth {
                    Text("\(L("Source")) · \(CodexUsageDataSource.oauth.displayName)")
                        .foregroundStyle(.secondary)
                }
                ForEach(self.state.visibleAccounts) { account in
                    if let key = CodexMenuBarPin.key(account), accounts[key] != nil {
                        self.checkbox(key: key, label: self.state.displayName(for: account))
                    }
                }
                ForEach(pins.filter { accounts[$0.owner] == nil }) { pin in
                    self.checkbox(key: pin.owner, label: L("Account unavailable"))
                }
            }
        }
    }

    private func checkbox(key: String, label: String) -> some View {
        let pins = self.settings.codexMenuBarPins
        let pin = pins.first { $0.owner == key }
        let title = pin.map { "\($0.number) · \(label)" } ?? label
        let canAdd = !self.settings.mergeIcons && self.settings.codexUsageDataSource == .oauth &&
            pins.count < CodexMenuBarPin.limit
        return Toggle(isOn: Binding(
            get: { self.settings.codexMenuBarPins.contains { $0.owner == key } },
            set: { selected in
                self.settings.setCodexMenuBarPin(key, enabled: selected)
                if selected { self.refresh() }
            })) {
                Text(verbatim: title).lineLimit(1)
            }
            .toggleStyle(.checkbox)
                .disabled(pin == nil && !canAdd)
    }
}
