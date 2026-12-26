import CodexBarCore
import Foundation

extension StatusItemController {
    func storeIconObservationSignature() -> String {
        let showBrandPercent = self.settings.menuBarShowsBrandIconWithPercent
        let mergeIcons = self.shouldMergeIcons
        let visibleProviders = self.store.enabledProvidersForDisplay().map(\.rawValue).sorted().joined(separator: ",")
        let providers = self.menuBarRefreshProviders(mergeIcons: mergeIcons)
        let primaryProvider = mergeIcons ? providers.first : nil
        let providerSignatures = providers.map {
            self.providerStoreIconObservationSignature(for: $0, showBrandPercent: showBrandPercent)
        }.joined(separator: "||")
        return [
            "merge=\(mergeIcons ? "1" : "0")",
            "visible=\(visibleProviders)",
            "primary=\(primaryProvider?.rawValue ?? "nil")",
            "source=\(self.settings.unifiedIconSource.rawValue)",
            "focus=\(self.frontmostProviderMonitor?.currentProvider?.rawValue ?? "nil")",
            "iconStyle=\(self.store.iconStyle.rawValue)",
            "showUsed=\(self.settings.usageBarsShowUsed ? "1" : "0")",
            "brandPercent=\(showBrandPercent ? "1" : "0")",
            "hideCritters=\(self.settings.menuBarHidesCritters ? "1" : "0")",
            "needsAnimation=\(self.needsMenuBarIconAnimation() ? "1" : "0")",
            providerSignatures,
        ].joined(separator: "|")
    }

    private func providerStoreIconObservationSignature(
        for instanceID: ProviderInstanceID, showBrandPercent: Bool) -> String
    {
        guard let provider = instanceID.firstPartyProvider else {
            let layout = showBrandPercent ? self.menuBarLayoutRenderData(for: instanceID, now: Date()).hashValue : 0
            let signature = Self.pluginStoreIconObservationSignature(
                for: instanceID,
                snapshot: self.store.menuBarSnapshot(for: instanceID),
                settings: self.settings,
                hasError: self.store.errors[instanceID] != nil,
                sourceHash: UserProviderPluginRegistry.plugin(for: instanceID)?.sourceHash ?? "")
            return "\(signature)|layout=\(layout)"
        }
        let source = self.menuBarUsageSource(for: provider)
        let snapshot = source.snapshot
        let style = self.store.style(for: provider)
        let resolved = self.resolvedMenuBarIconPercents(
            provider: provider,
            snapshot: snapshot,
            style: style,
            showUsed: self.settings.usageBarsShowUsed)
        let creditsRemaining = self.menuBarCreditsRemainingForIcon(provider: provider, snapshot: snapshot)
        let scopedWeekly = MenuBarLayoutSemanticWindowResolver.scopedWeeklyNamedWindow(snapshot: snapshot)
        let displayText = showBrandPercent ? self.menuBarDisplayText(for: provider, snapshot: snapshot) : nil
        let layoutSignature = showBrandPercent ? self.storedMenuBarLayoutSignature(
            for: provider,
            snapshot: snapshot,
            scopedWeekly: scopedWeekly?.window,
            isFleet: source.isFleet)
        {
            self.menuBarLayoutWindows(provider: provider, snapshot: snapshot, now: Date())
        } : ""

        return [
            provider.rawValue,
            "style=\(style.rawValue)",
            "primary=\(Self.iconSignatureValue(resolved?.primary))",
            "weekly=\(Self.iconSignatureValue(resolved?.secondary))",
            "scopedWeekly=\(Self.iconSignatureValue(scopedWeekly?.window.usedPercent))",
            "scopedTitle=\(scopedWeekly?.title ?? "nil")",
            "credits=\(Self.iconSignatureValue(creditsRemaining))",
            "stale=\(self.menuBarIsStale(for: provider) ? "1" : "0")",
            "status=\(self.store.statusIndicator(for: provider).rawValue)",
            "anim=\(self.shouldAnimate(provider: provider) ? "1" : "0")",
            "refreshing=\(self.isRefreshingLocalMenuBarUsage(provider) ? "1" : "0")",
            "text=\(displayText ?? "nil")",
            "estimated=\(snapshot?.dataConfidence == .estimated)",
            layoutSignature,
        ].joined(separator: "|")
    }

    static func pluginStoreIconObservationSignature(
        for instanceID: ProviderInstanceID,
        snapshot: UsageSnapshot?,
        settings: SettingsStore,
        hasError: Bool,
        sourceHash: String) -> String
    {
        let preference = settings.menuBarShowsBrandIconWithPercent
            ? MenuBarPercentWindowPreference.current(in: settings.menuBarLayout(forPlugin: instanceID)) ?? .automatic
            : .automatic
        let percent = Self.pluginSwitcherMetricPercent(
            snapshot: snapshot, showUsed: settings.usageBarsShowUsed, preference: preference)
        let icon = settings.menuBarShowsBrandIconWithPercent ? snapshot?.iconProvider?.rawValue ?? "" : ""
        let summary = settings.menuBarShowsBrandIconWithPercent ? snapshot.map {
            PluginMenuBarSummaryRenderer.elements(snapshot: $0, showUsed: settings.usageBarsShowUsed).hashValue
        } : nil
        return "\(instanceID.rawValue)|percent=\(Self.iconSignatureValue(percent))" +
            "|error=\(hasError)|source=\(sourceHash)|icon=\(icon)|summary=\(summary ?? 0)"
    }

    func storedMenuBarLayoutSignature(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        scopedWeekly: RateWindow?,
        isFleet: Bool,
        resolveWindows: () -> MenuBarLayoutWindows) -> String
    {
        let resolution = self.renderedMenuBarLayoutResolution(for: provider)
        let tokens: [MenuBarLayoutToken]
        let metrics: Set<MenuBarConditionalMetric>
        if resolution.usesLegacyRendering {
            tokens = []
            metrics = []
        } else {
            tokens = resolution.layout.flattenedTokens(conditionals: self.settings.menuBarLayoutConditionals)
            metrics = self.referencedConditionalMetrics(resolution: resolution)
        }
        let account = tokens.contains(.accountLabel)
            ? self.menuBarLayoutAccountLabel(provider: provider, snapshot: snapshot) : nil
        // Multiple visible tokens and predicates can read the same projected windows.
        lazy var windows = resolveWindows()
        let pace = isFleet ? nil : Self.storedMenuBarLayoutPaceSignature(
            for: provider, snapshot: snapshot, resolution: resolution, store: self.store)
        { _ in windows }
        let fields: [(String, String?)] = [
            ("layoutCost", self.storedMenuBarLayoutCostSignature(
                for: provider, snapshot: snapshot, tokens: tokens, metrics: metrics)),
            ("layoutAccount", account.map { String($0.hashValue) }),
            ("layoutPace", pace),
            ("layoutBalance", self.storedMenuBarLayoutBalanceSignature(
                for: provider, snapshot: snapshot, tokens: tokens, metrics: metrics, windows: windows)),
            ("layoutLanes", self.storedMenuBarLayoutLaneSignature(
                for: provider, snapshot: snapshot, tokens: tokens, windows: windows)),
            ("layoutResets", self.storedMenuBarLayoutResetSignature(
                for: provider, snapshot: snapshot, tokens: tokens, windows: windows)),
            ("layoutCondWindows", self.storedMenuBarLayoutConditionalWindowSignature(
                scopedWeekly: scopedWeekly, metrics: metrics, windows: windows)),
            ("layoutSpend", isFleet ? nil : self.storedMenuBarLayoutSpendSignature(
                for: provider, snapshot: snapshot, tokens: tokens, metrics: metrics)),
        ]
        return fields.map { "\($0.0)=\($0.1 ?? "nil")" }.joined(separator: "|")
    }

    private func storedMenuBarLayoutResetSignature(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        tokens: [MenuBarLayoutToken],
        windows: @autoclosure () -> MenuBarLayoutWindows) -> String?
    {
        let selections = Set(tokens.compactMap(\.resetWindow))
        guard !selections.isEmpty else { return nil }
        let windows = windows()
        var hasher = Hasher()
        for selection in PercentWindow.allCases where selections.contains(selection) {
            let window = windows.resetWindow(selection, snapshot: snapshot)
            hasher.combine(selection)
            hasher.combine(window?.resetsAt)
            hasher.combine(window?.resetDescription)
            // Without an automatic window, its reset tokens show the balance.
            if selection == .automatic, window == nil {
                hasher.combine(Self.menuBarLayoutAutomaticText(
                    provider: provider,
                    snapshot: snapshot,
                    automatic: nil,
                    showsOptionalCredits: self.settings.showOptionalCreditsAndExtraUsage))
            }
        }
        return String(hasher.finalize())
    }

    private func storedMenuBarLayoutCostSignature(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        tokens: [MenuBarLayoutToken],
        metrics: Set<MenuBarConditionalMetric>) -> String?
    {
        let showsToday = tokens.contains(.costToday) || metrics.contains(.costToday)
        let showsLast30Days = tokens.contains(.costWindow) || metrics.contains(.costWindow)
        let showsThroughput = tokens.contains(.tokensPerMinute)
        let showsSparkline = tokens.contains(.tokensSparkline)
        guard showsToday || showsLast30Days || showsThroughput || showsSparkline else { return nil }

        let throughput = showsThroughput
            ? snapshot?.throughput?.latestTokensPerMinute.map(String.init)
            : "unused"
        let sparkline = showsSparkline
            ? snapshot?.throughput.map {
                String(MenuBarTokensSparkline(minutes: $0.minutes).hashValue)
            } : "unused"
        let costs = self.menuBarLayoutCosts(provider: provider)
        return [
            "throughput=\(throughput ?? "nil")",
            "sparkline=\(sparkline ?? "nil")",
            "today=\(showsToday ? costs.today ?? "nil" : "unused")",
            "last30Days=\(showsLast30Days ? costs.last30Days ?? "nil" : "unused")",
            // Predicates compare the unrounded amounts, and two token-cost updates can cross a
            // threshold while both format to the same cent, so a conditional also signs the numbers.
            "todayUSD=\(metrics.contains(.costToday) ? Self.exactSignatureValue(costs.todayUSD) : "unused")",
            "last30DaysUSD=\(metrics.contains(.costWindow) ? Self.exactSignatureValue(costs.last30DaysUSD) : "unused")",
        ].joined(separator: ",")
    }

    private func storedMenuBarLayoutBalanceSignature(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        tokens: [MenuBarLayoutToken],
        metrics: Set<MenuBarConditionalMetric>,
        windows: @autoclosure () -> MenuBarLayoutWindows) -> String?
    {
        guard !tokens.isEmpty else { return nil }
        let showsBalance = tokens.contains(.balance) || metrics.contains(.balance)
        let showsOptionalCredits = self.settings.showOptionalCreditsAndExtraUsage
        guard showsBalance else {
            // Auto percent and progress bars can display a prepaid wallet when no quota window is available.
            guard tokens.contains(.percent(window: .automatic)) || tokens.contains(.progressBar(window: .automatic)),
                  MenuBarLayoutBalanceResolver.prepaidBalanceCost(
                      provider: provider, snapshot: snapshot, showsOptionalCredits: showsOptionalCredits) != nil
            else { return nil }
            let windows = windows()
            return Self.menuBarLayoutAutomaticText(
                provider: provider,
                snapshot: snapshot,
                automatic: MenuBarLayoutRenderWindow(windows.automatic),
                showsOptionalCredits: showsOptionalCredits)
        }
        // The rendered text only carries the remaining row. A `balance used` predicate reads the "Used"
        // row instead, which no display token surfaces, so sign both amounts exactly.
        let amounts = MenuBarLayoutBalanceResolver.balanceAmountsUSD(
            provider: provider,
            snapshot: snapshot,
            showsOptionalCredits: showsOptionalCredits)
        let codexCredits = self.menuBarLayoutCodexCredits(provider: provider, snapshot: snapshot)
        let balanceText = MenuBarLayoutBalanceResolver.balance(
            provider: provider,
            snapshot: snapshot,
            codexCredits: codexCredits,
            showsOptionalCredits: showsOptionalCredits)
        return [
            "text=\(balanceText ?? "nil")",
            "remaining=\(Self.exactSignatureValue(amounts.remaining))",
            "used=\(Self.exactSignatureValue(amounts.used))",
        ].joined(separator: ",")
    }

    /// Pace tokens change with the historical dataset, the work-day setting, and the clock — none of
    /// which move the percent fields above. Without this contribution a `historicalPaceRevision` bump
    /// wakes the observer but leaves the signature unchanged, so a custom pace token would keep its
    /// stale value until an unrelated icon change forces a redraw.
    ///
    /// Conditional predicates on pace and run-out have the same dependency with no token to detect, so
    /// they widen the window set and contribute the run-out estimate itself: `runsOutMinutes` moves at
    /// minute granularity while the pace text only moves at whole-percent granularity.
    static func storedMenuBarLayoutPaceSignature(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        resolution: MenuBarLayoutResolution,
        store: UsageStore,
        windows: (Date) -> MenuBarLayoutWindows)
        -> String?
    {
        guard !resolution.usesLegacyRendering else { return nil }

        let conditionals = store.settings.menuBarLayoutConditionals
        let metrics = Set(resolution.layout
            .referencedConditionalPredicates(conditionals: conditionals)
            .map(\.metric))
        let tokens = resolution.layout.flattenedTokens(conditionals: conditionals)
        var paceWindows = Set(tokens
            .compactMap { token -> PercentWindow? in
                guard case let .pace(window) = token else { return nil }
                return window
            })
        if metrics.contains(.sessionPace) { paceWindows.insert(.session) }
        if metrics.contains(.weeklyPace) { paceWindows.insert(.weekly) }
        if metrics.contains(.automaticPace) { paceWindows.insert(.automatic) }
        if metrics.contains(.spendPace) { paceWindows.insert(.spend) }
        let extraPaceIDs = Set(tokens.compactMap { token -> String? in
            guard case let .extraPace(id) = token else { return nil }
            return id
        })
        let needsRunsOut = metrics.contains(.runsOutIn) || tokens.contains(.runsOut) || tokens.contains(.runsOutCompact)
        guard !paceWindows.isEmpty || !extraPaceIDs.isEmpty || needsRunsOut else { return nil }

        let now = Date()
        let windows = (!paceWindows.isEmpty || needsRunsOut) ? windows(now) : nil
        var components = PercentWindow.allCases
            .filter(paceWindows.contains)
            .map { percentWindow in
                let window: RateWindow? = switch percentWindow {
                case .session: windows?.session
                case .weekly: windows?.weekly
                case .scopedWeekly, .spend: nil
                case .automatic: windows?.automatic
                }
                if percentWindow == .spend {
                    let spendPace = store.menuBarLayoutSpend(provider: provider, snapshot: snapshot, now: now).pace
                    return "\(percentWindow.rawValue)=\(spendPace ?? "nil")"
                }
                let pace = store.menuBarLayoutPaceText(
                    provider: provider,
                    window: window,
                    dataConfidence: snapshot?.dataConfidence ?? .unknown,
                    now: now,
                    minimumElapsedPercent: percentWindow == .weekly ? 1 : nil)
                return "\(percentWindow.rawValue)=\(pace ?? "nil")"
            }
        if needsRunsOut {
            let runsOutMinutes = (windows?.weekly ?? windows?.automatic)
                .flatMap { store.weeklyPace(
                    provider: provider,
                    window: $0,
                    dataConfidence: snapshot?.dataConfidence ?? .unknown,
                    now: now) }
                .flatMap(\.etaSeconds)
                .map { Int(($0 / 60).rounded()) }
            components.append("runsOut=\(runsOutMinutes.map { String($0) } ?? "nil")")
        }
        for extra in MenuBarLayoutNamedExtra.windows(provider: provider, snapshot: snapshot)
            where extraPaceIDs.contains(extra.id)
        {
            let pace = store.menuBarLayoutPaceText(
                provider: provider,
                window: extra.window,
                dataConfidence: snapshot?.dataConfidence ?? .unknown,
                now: now)
            components.append("\(extra.id)=\(pace ?? "nil")")
        }
        return components.joined(separator: ",")
    }

    /// Direct lane tokens read `snapshot.tertiary` independently of the legacy icon percent
    /// resolver. Without this contribution a Third Party (or equivalent) lane can move while the
    /// observation signature stays put, so the custom token keeps a stale percent until an
    /// unrelated icon change forces a redraw.
    ///
    /// This covers what the layout *renders*, so it signs the displayed reading.
    /// `storedMenuBarLayoutConditionalWindowSignature` covers what conditionals *read*.
    private func storedMenuBarLayoutLaneSignature(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        tokens: [MenuBarLayoutToken],
        windows: @autoclosure () -> MenuBarLayoutWindows) -> String?
    {
        let lanes = Set(tokens.compactMap(\.selectedLane))
        let extras = MenuBarLayoutRenderExtra.signature(tokens: tokens, provider: provider, snapshot: snapshot)
        guard !lanes.isEmpty || extras != nil else { return nil }

        let windows = windows()
        let showUsed = self.settings.usageBarsShowUsed
        return MenuBarLayoutLane.allCases
            .filter(lanes.contains)
            .map { lane in
                let percent = showUsed
                    ? Self.laneWindow(lane, in: windows)?.usedPercent
                    : Self.laneWindow(lane, in: windows)?.remainingPercent
                return "\(lane.rawValue)=\(Self.iconSignatureValue(percent))"
            }
            .joined(separator: ",") + "@\(extras.map(String.init) ?? "nil")"
    }

    /// Window readings conditional predicates depend on but no display token exposes.
    ///
    /// The rendered percent follows `usageBarsShowUsed` and `remainingPercent` clamps at zero, while
    /// `RateWindow.usedPercent` deliberately preserves raw over-quota values — so a used-direction
    /// predicate such as `primaryLane > 105%` can flip from 104% to 106% while the displayed reading
    /// stays pinned at `0.000`. Countdown predicates depend on `resetsAt`, which no token contributes at
    /// all. Signing the raw used percent covers both directions, since remaining is derived from it.
    private func storedMenuBarLayoutConditionalWindowSignature(
        scopedWeekly: RateWindow?,
        metrics: Set<MenuBarConditionalMetric>,
        windows: @autoclosure () -> MenuBarLayoutWindows) -> String?
    {
        let metrics = metrics.filter(\.readsRateWindow)
        guard !metrics.isEmpty else { return nil }

        let windows = windows()
        return MenuBarConditionalMetric.allCases
            .filter(metrics.contains)
            .map { metric in
                let window: RateWindow? = switch metric {
                case .session, .sessionResetsIn: windows.session
                case .weekly, .weeklyResetsIn: windows.weekly
                case .scopedWeekly, .scopedWeeklyResetsIn: scopedWeekly
                case .automatic, .automaticResetsIn: windows.automatic
                case .spend, .spendResetsIn: windows.spend
                case .primaryLane: windows.primary
                case .secondaryLane: windows.secondary
                case .tertiaryLane: windows.tertiary
                default: nil
                }
                let resetsAt = window?.resetsAt?.timeIntervalSince1970
                return "\(metric.rawValue)=\(Self.iconSignatureValue(window?.usedPercent))" +
                    "@\(Self.exactSignatureValue(resetsAt))"
            }
            .joined(separator: ",")
    }

    /// Spend percent, money tokens, and amount predicates read provider cost data that no other signature component
    /// covers. Spend pace and reset readings are signed by the pace, reset, and conditional-window components.
    private func storedMenuBarLayoutSpendSignature(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        tokens: [MenuBarLayoutToken],
        metrics: Set<MenuBarConditionalMetric>) -> String?
    {
        let readsAmount = metrics.contains(.spendAmount)
        guard tokens.contains(where: Self.readsSpend) || readsAmount else { return nil }

        let spend = self.store.menuBarLayoutSpend(provider: provider, snapshot: snapshot, now: Date())
        return [
            "used=\(Self.iconSignatureValue(spend.window?.usedPercent))",
            "amount=\(spend.amount ?? "nil")",
            "budget=\(spend.budget ?? "nil")",
            // A spend-amount predicate compares these unrounded USD figures, which the text above rounds away.
            "usedUSD=\(readsAmount ? Self.exactSignatureValue(spend.usedUSD) : "unused")",
            "remainingUSD=\(readsAmount ? Self.exactSignatureValue(spend.remainingUSD) : "unused")",
        ].joined(separator: ",")
    }

    private static func readsSpend(_ token: MenuBarLayoutToken) -> Bool {
        switch token {
        case .percent(window: .spend), .spendAmount, .spendBudget: true
        default: false
        }
    }

    private static func laneWindow(_ lane: MenuBarLayoutLane, in windows: MenuBarLayoutWindows) -> RateWindow? {
        switch lane {
        case .primary: windows.primary
        case .secondary: windows.secondary
        case .tertiary: windows.tertiary
        }
    }

    /// Lossless signature component. `iconSignatureValue` rounds to three decimals, which is right for a
    /// rendered percentage but can hide a threshold crossing in an unrounded currency amount or an
    /// epoch timestamp.
    private static func exactSignatureValue(_ value: Double?) -> String {
        guard let value else { return "nil" }
        return String(value.bitPattern)
    }
}
