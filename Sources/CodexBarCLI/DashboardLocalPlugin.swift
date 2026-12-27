import CodexBarCore
import Crypto
import Foundation

struct DashboardLocalPlugin: Sendable {
    let plugin: UserProviderPlugin
    let config: ProviderConfig
    let sortKey: Int
    let identityMode: DashboardIdentityMode
    let number: Int

    private static let idSalt = UUID().uuidString

    var id: String {
        let source = Self.idSalt + self.plugin.manifest.id.rawValue
        let digest = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        return "local-plugin:\(digest)"
    }

    static func enabled(
        in config: CodexBarConfig,
        identityMode: DashboardIdentityMode?,
        plugins: [UserProviderPlugin] = UserProviderPluginRegistry.all) -> [Self]
    {
        guard let identityMode else { return [] }
        var number = 0
        return config.providers.enumerated().compactMap { index, record in
            guard record.enabled == true,
                  let plugin = plugins.first(where: { $0.manifest.id == record.id })
            else { return nil }
            if record.id.firstPartyProvider != nil,
               UserProviderPluginRegistry.plugin(for: record.id) == nil
            {
                return nil
            }
            number += 1
            return Self(plugin: plugin, config: record, sortKey: index * 10, identityMode: identityMode, number: number)
        }
    }

    func fetch(approvalStore: ProviderPluginApprovalStore = ProviderPluginApprovalStore()) async
        -> DashboardProviderPayload
    {
        guard !self.plugin.manifest.capabilities.contains(.browserCookies) else {
            return self.row(message: "This plugin requires browser access from the Mac app.")
        }
        do {
            let snapshot = try await self.plugin.fetchUsage(
                settings: self.config.pluginSettings ?? [:],
                secrets: self.config.pluginSecrets ?? [:],
                approvalStore: approvalStore)
            return self.row(snapshot: snapshot)
        } catch {
            return self.row(message: "Plugin usage unavailable. Check the plugin in CodexBar on the Mac.")
        }
    }

    func row(
        snapshot: UsageSnapshot? = nil,
        message: String? = nil,
        detail: DashboardSnapshotDetail = .full) -> DashboardProviderPayload
    {
        let text = self.displayText
        let windows = snapshot.map { self.windows($0, text: text) } ?? []
        let details = snapshot.map { self.details($0, text: text) }
        let balance = snapshot?.providerCost.flatMap { cost -> DashboardCreditsPayload? in
            guard let balance = cost.balance, balance.isFinite else { return nil }
            let currency = cost.currencyCode
            let unit = currency.utf8.count == 3 && currency.utf8.allSatisfy { (65...90).contains($0) }
                ? currency : "credits"
            return DashboardCreditsPayload(remaining: balance, unit: unit)
        }
        return DashboardProviderPayload(
            id: self.id,
            name: self.identityMode == .full ? text(self.plugin.manifest.name) : "Plugin \(self.number)",
            enabled: true,
            source: "plugin",
            status: nil,
            identity: nil,
            windows: windows,
            credits: balance,
            cost: nil,
            display: DashboardDisplayPayload(accentColor: "#49A3B0", sortKey: self.sortKey, priority: "normal"),
            error: message.map { CodexBarCLI.makeErrorPayload(code: .failure, message: $0, kind: .provider) },
            updatedAt: snapshot?.updatedAt,
            accounts: nil,
            accountsError: nil,
            pluginDetails: details,
            detail: detail)
    }

    private var displayText: (String) -> String {
        let id = self.plugin.manifest.id
        let environment = ProcessInfo.processInfo.environment
        let overrides = self.plugin.manifest.settings.compactMap { setting in
            setting.kind == .secure
                ? environment[UserProviderPlugin.environmentKey(instanceID: id, settingKey: setting.key)] : nil
        }
        let secrets = (Array((self.config.pluginSecrets ?? [:]).values) + overrides)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        return { value in
            secrets.reduce(value) { $0.replacingOccurrences(of: $1, with: "[redacted]") }
        }
    }

    private func windows(_ snapshot: UsageSnapshot, text: (String) -> String) -> [DashboardWindowPayload] {
        let isFull = self.identityMode == .full
        let standard = [snapshot.primary, snapshot.secondary, snapshot.tertiary]
            .enumerated().compactMap { index, window -> DashboardWindowPayload? in
                guard let window else { return nil }
                let label = "Usage \(index + 1)"
                return DashboardSnapshotBuilder.makeWindow(
                    kind: "usage-\(index + 1)",
                    label: isFull ? window.title.map(text) ?? label : label,
                    window: window)
            }
        let extended = (snapshot.extraRateWindows ?? []).enumerated().map { index, window in
            DashboardSnapshotBuilder.makeWindow(
                kind: "extra-\(index + 1)",
                label: isFull ? text(window.title) : "Quota \(index + 1)",
                window: window.window,
                usageKnown: window.usageKnown)
        }
        return standard + extended
    }

    private func details(_ snapshot: UsageSnapshot, text: (String) -> String) -> [DashboardPluginDetail] {
        let isFull = self.identityMode == .full
        return snapshot.details.enumerated().compactMap { sectionIndex, section in
            let rows = section.rows.enumerated().compactMap { index, row -> DashboardPluginDetail.Row? in
                guard isFull || row.usageValue != nil else { return nil }
                return DashboardPluginDetail.Row(
                    label: isFull ? text(row.label) : "Metric \(index + 1)",
                    value: isFull ? text(row.value) : nil,
                    amount: row.usageValue)
            }
            guard !rows.isEmpty else { return nil }
            let fallback = "Details \(sectionIndex + 1)"
            return DashboardPluginDetail(
                title: isFull ? section.title.map(text) ?? fallback : fallback,
                rows: rows)
        }
    }
}
