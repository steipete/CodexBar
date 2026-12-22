import AppKit
import CodexBarCore

extension StatusItemController {
    private static let measuredStandardMenuWidthCacheLimit = 96

    func menuCardWidth(
        for providers: [UsageProvider],
        selectedProvider: UsageProvider?,
        descriptor: MenuDescriptor) -> CGFloat
    {
        guard self.shouldMergeIcons, !providers.isEmpty,
              providers.count + self.topLevelUserProviderPlugins().count > 1
        else { return self.measuredMenuCardWidth(for: [(selectedProvider, descriptor.sections)]) }

        return self.measuredMenuCardWidth(for: providers.map { provider in
            let menu = provider == selectedProvider ? descriptor
                : self.makeMenuDescriptor(provider: provider, includeContextualActions: true)
            return (provider, menu.sections)
        })
    }

    func measuredMenuCardWidth(
        for sectionSets: [(provider: UsageProvider?, sections: [MenuDescriptor.Section])]) -> CGFloat
    {
        let baselineWidth = Self.menuCardBaseWidth
        return sectionSets.reduce(baselineWidth) { width, entry in
            max(width, self.measuredStandardMenuWidth(
                for: entry.sections, baseWidth: baselineWidth, provider: entry.provider))
        }
    }

    func makeMenuDescriptor(
        provider: UsageProvider?,
        includeContextualActions: Bool,
        selection: ProviderSwitcherSelection? = nil,
        codexWorkspacesMenuEnabled: Bool = CodexWorkspacesMenuAvailability.isEnabledForCurrentProcess) -> MenuDescriptor
    {
        let pluginDashboardAvailable: Bool = if case let .provider(instanceID)? = selection,
                                                instanceID.firstPartyProvider == nil
        {
            self.userPluginDashboardURL(for: instanceID) != nil
        } else {
            false
        }
        return MenuDescriptor.build(
            provider: provider,
            store: self.store,
            account: self.account,
            managedCodexAccountCoordinator: self.managedCodexAccountCoordinator,
            codexAccountPromotionCoordinator: self.codexAccountPromotionCoordinator,
            updateReady: self.updater.updateStatus.isUpdateReady,
            availableUpdateVersion: self.updater.updateStatus.availableVersion,
            isInstallingUpdate: self.updater.updateStatus.isInstalling,
            canCheckForUpdates: self.updater.isAvailable,
            includeContextualActions: includeContextualActions,
            pluginDashboardAvailable: pluginDashboardAvailable,
            codexWorkspacesMenuEnabled: codexWorkspacesMenuEnabled,
            agentSessionsEnabled: self.settings.agentSessionsEnabled,
            agentSessionLabelStyle: self.settings.agentSessionLabelStyle,
            agentSessionsHideUnreachableHosts: self.settings.agentSessionsHideUnreachableHosts,
            localAgentSessions: self.agentSessions.localSessions,
            remoteAgentHosts: self.agentSessions.remoteHosts)
    }

    func measuredStandardMenuWidth(
        for sections: [MenuDescriptor.Section],
        baseWidth: CGFloat,
        provider: UsageProvider? = nil) -> CGFloat
    {
        let cacheKey = self.measuredStandardMenuWidthCacheKey(
            for: sections, baseWidth: baseWidth, provider: provider)
        if let cached = self.measuredStandardMenuWidthCache[cacheKey] {
            return cached
        }

        let measuringMenu = NSMenu()
        measuringMenu.autoenablesItems = false
        self.addActionableSections(sections, to: measuringMenu, width: baseWidth, provider: provider)
        let measured = ceil(measuringMenu.size.width)
        if self.measuredStandardMenuWidthCache.count >= Self.measuredStandardMenuWidthCacheLimit {
            self.measuredStandardMenuWidthCache.removeAll(keepingCapacity: true)
        }
        self.measuredStandardMenuWidthCache[cacheKey] = measured
        return measured
    }

    private func measuredStandardMenuWidthCacheKey(
        for sections: [MenuDescriptor.Section],
        baseWidth: CGFloat,
        provider: UsageProvider?) -> String
    {
        var parts = [
            "base=\(Int((baseWidth * 100).rounded()))",
            "status=\(self.store.statusChecksEnabled):\(provider?.rawValue ?? "none")",
            "font=\(Self.menuCardHeightTextScaleToken())",
            self.menuLocalizationSignature(),
        ]
        for section in sections where section.entries.contains(where: \.isActionable) {
            parts.append("[")
            for entry in section.entries {
                parts.append(self.measuredStandardMenuWidthCacheToken(for: entry))
            }
            parts.append("]")
        }
        return parts.joined(separator: "\u{1f}")
    }

    private func measuredStandardMenuWidthCacheToken(for entry: MenuDescriptor.Entry) -> String {
        switch entry {
        case let .text(text, style):
            "text:\(style):\(text)"
        case .action(_, .focusAgentSession):
            // Fixed-width rows and child menus do not affect the parent menu's width.
            "session"
        case .action(_, .refresh):
            "persistentRefresh"
        case let .action(title, action):
            [
                "action",
                title,
                action.systemImageName ?? "",
                self.shortcutKey(for: action) ?? "",
                self.menuActionSubtitle(for: action) ?? "",
            ].joined(separator: ":")
        case let .unavailable(title, _):
            "unavailable:\(title)"
        case let .submenu(title, systemImageName, _):
            "submenu:\(title):\(systemImageName ?? "")"
        case .divider:
            "divider"
        }
    }
}
