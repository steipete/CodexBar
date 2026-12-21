import CodexBarCore
import Foundation

/// Local presentation preferences. The random ID is the only value exposed to AppKit.
struct CodexMenuBarPin: Codable, Equatable, Identifiable {
    static let defaultsKey = "codexMenuBarPinsV1"
    static let limit = 4
    static let provider = UsageProvider.codex
    static let layout = MenuBarLayout(lines: [[.icon, .accountLabel, .percent(window: .weekly)]])

    let id: UUID
    let owner: String
    let number: Int

    static func load(from defaults: UserDefaults) -> [Self] {
        guard let data = defaults.data(forKey: self.defaultsKey),
              let pins = try? JSONDecoder().decode([Self].self, from: data),
              pins.count <= self.limit,
              Set(pins.map(\.id)).count == pins.count,
              Set(pins.map(\.number)).count == pins.count,
              Set(pins.map(\.owner)).count == pins.count,
              pins.allSatisfy({ (1...self.limit).contains($0.number) && $0.owner.count == 64 &&
                      $0.owner.allSatisfy(\.isHexDigit) })
        else { return [] }
        return pins
    }

    /// Reuse the account rename binding only for a resolved login + workspace.
    /// Its recovery key can follow a profile path and is never eligible for a pin.
    static func key(_ account: CodexVisibleAccount) -> String? {
        guard CodexIdentityResolver.normalizeEmail(account.email) != nil,
              ManagedCodexAccount.normalizeWorkspaceAccountID(account.workspaceAccountID) != nil
        else { return nil }
        return account.customNameKey
    }

    static func uniqueAccounts(_ accounts: [CodexVisibleAccount]) -> [String: CodexVisibleAccount] {
        let eligible = accounts.compactMap { account in self.key(account).map { ($0, account) } }
        return Dictionary(grouping: eligible, by: \.0).compactMapValues { rows in
            rows.count == 1 ? rows[0].1 : nil
        }
    }

    static func adding(_ owner: String, to pins: [Self]) -> [Self] {
        guard !pins.contains(where: { $0.owner == owner }),
              let number = (1...self.limit).first(where: { n in !pins.contains { $0.number == n } })
        else { return pins }
        return pins + [Self(id: UUID(), owner: owner, number: number)]
    }

    func reading(
        account: CodexVisibleAccount?,
        records: [CodexAccountUsageSnapshot]) -> UsageSnapshot?
    {
        guard let account, account.authenticationHealthLabel == nil, Self.key(account) == self.owner else { return nil }
        let matches = records.filter { $0.id == account.id }
        guard matches.count == 1, let row = matches.first, row.error == nil,
              // A managed OAuth refresh can rotate credentials before saved metadata catches up.
              row.account.selectionSource == account.selectionSource,
              row.account.authenticationHealthLabel == nil,
              UsageStore.codexPriorSnapshotAccountMatches(row.account, account: account)
        else { return nil }
        if let identity = row.snapshot?.identity {
            guard identity.providerID == Self.provider.instanceID else { return nil }
            if let email = CodexIdentityResolver.normalizeEmail(identity.accountEmail),
               email != CodexIdentityResolver.normalizeEmail(account.email) { return nil }
        }
        return row.snapshot
    }
}

extension SettingsStore {
    var activeCodexMenuBarPins: [CodexMenuBarPin] {
        guard !self.codexMenuBarPins.isEmpty, !self.mergeIcons, self.codexUsageDataSource == .oauth else { return [] }
        return self.codexMenuBarPins
    }

    func setCodexMenuBarPin(_ owner: String, enabled: Bool) {
        let next = enabled ? CodexMenuBarPin.adding(owner, to: self.codexMenuBarPins)
            : self.codexMenuBarPins.filter { $0.owner != owner }
        guard next != self.codexMenuBarPins, let data = try? JSONEncoder().encode(next) else { return }
        self.userDefaults.set(data, forKey: CodexMenuBarPin.defaultsKey)
        self.codexMenuBarPins = next
    }
}
