import AppKit
import CodexBarCore
import Foundation

struct MenuBarLayoutWindows {
    let primary: RateWindow?
    let secondary: RateWindow?
    let tertiary: RateWindow?
    let session: RateWindow?
    let weekly: RateWindow?
    let automatic: RateWindow?
    let spend: RateWindow?

    func resetWindow(_ selection: PercentWindow, snapshot: UsageSnapshot?) -> RateWindow? {
        let window: RateWindow? = switch selection {
        case .session: self.session
        case .weekly: self.weekly
        case .automatic: self.automatic
        case .scopedWeekly: MenuBarLayoutSemanticWindowResolver.scopedWeeklyNamedWindow(snapshot: snapshot)?.window
        case .spend: self.spend
        }
        return window?.isSyntheticPlaceholder == true ? nil : window
    }
}

/// Menu-bar cost values resolved in one pass: the display strings in the user's preferred currency plus
/// the same amounts in USD, which conditional predicates compare so a threshold does not shift when the
/// display currency does.
struct MenuBarLayoutCostValues {
    let today: String?
    let last30Days: String?
    let todayUSD: Double?
    let last30DaysUSD: Double?
}

extension StatusItemController {
    func applyStoredMenuBarLayoutIfNeeded(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        icon: NSImage?,
        warningFlash: Bool,
        statusItem: NSStatusItem,
        now: Date = .init())
        -> Bool?
    {
        let resolution = self.renderedMenuBarLayoutResolution(for: provider)
        guard !resolution.usesLegacyRendering,
              self.settings.menuBarIconStyle == .iconAndPercent,
              let button = statusItem.button
        else {
            statusItem.length = NSStatusItem.variableLength
            return nil
        }

        let renderedIcon = icon.map { warningFlash ? Self.quotaWarningFlashImage(base: $0) : $0 }
        let data = self.menuBarLayoutRenderData(
            provider: provider,
            snapshot: snapshot,
            warningFlash: warningFlash,
            now: now)
        let options = self.menuBarLayoutRenderOptions(forInstanceID: provider.instanceID, button: button, now: now)
        let rendered = self.menuBarLayoutRenderer.render(
            layout: resolution.layout,
            data: data,
            icon: renderedIcon,
            options: options)
        let expectedImagePosition: NSControl.ImagePosition = if rendered.statusImage != nil {
            .imageOnly
        } else if rendered.leadingIcon != nil {
            rendered.attributedTitle.length > 0 ? .imageLeft : .imageOnly
        } else {
            .noImage
        }
        let expectedTitle = rendered.statusImage == nil ? rendered.attributedTitle : NSAttributedString()
        let wasCached = button.image === (rendered.statusImage ?? rendered.leadingIcon)
            && button.imagePosition == expectedImagePosition
            && button.attributedTitle.isEqual(to: expectedTitle)
        // Stored layouts replace the image outside the legacy render-signature cache.
        self.lastAppliedMergedIconRenderSignature = nil
        self.lastAppliedProviderIconRenderSignatures[provider.instanceID] = nil
        statusItem.length = Self.applyMenuBarLayoutContent(rendered, for: button, gap: self.settings.menuBarLayoutGap)
        return wasCached
    }

    private var mergedIconPresentation: MergedIconPresentation {
        self.settings.mergedIconPresentation(
            activeProviders: self.store.enabledFirstPartyProvidersForDisplay(),
            mergeIcons: self.shouldMergeIcons)
    }

    func stackedMergeIconProvidersIfActive() -> MergedIconPresentation.Rows? {
        self.mergedIconPresentation.stackedProviders
    }

    func renderedMenuBarLayoutResolution(for provider: UsageProvider) -> MenuBarLayoutResolution {
        self.mergedIconPresentation.renderedResolution(
            self.settings.menuBarLayoutResolution(for: provider), for: provider)
    }

    /// Uses the existing merged status item so its identity, menu, and placement stay stable.
    func applyStoredStackedMenuBarLayoutIfNeeded(
        rows: MergedIconPresentation.Rows,
        now: Date = .init())
        -> Bool?
    {
        guard self.settings.menuBarShowsBrandIconWithPercent,
              self.settings.menuBarIconStyle == .iconAndPercent,
              let button = self.statusItem.button
        else {
            self.statusItem.length = NSStatusItem.variableLength
            return nil
        }
        let cells = rows.providers.map { provider in
            (
                name: L(self.store.metadata(for: provider).displayName),
                row: self.renderStackedProviderRow(provider: provider, now: now))
        }
        let rendered = MenuBarLayoutRenderer.composeProviderGrid(cells, gap: self.settings.menuBarLayoutGap)
        let wasCached = button.image == nil && button.attributedTitle.isEqual(to: rendered.attributedTitle)
        self.lastAppliedMergedIconRenderSignature = nil
        self.statusItem.length = Self.applyMenuBarLayoutContent(
            rendered,
            for: button,
            gap: self.settings.menuBarLayoutGap)
        return wasCached
    }

    private func renderStackedProviderRow(provider: UsageProvider, now: Date) -> MenuBarLayoutRenderedTitle {
        let resolution = self.renderedMenuBarLayoutResolution(for: provider)
        let warningFlash = self.quotaWarningFlashActive(provider: provider)
        let snapshot = self.menuBarUsageSource(for: provider).snapshot
        let icon = ProviderBrandIcon.image(for: provider)
            .map { warningFlash ? Self.quotaWarningFlashImage(base: $0) : $0 }
        let data = self.menuBarLayoutRenderData(
            provider: provider,
            snapshot: snapshot,
            warningFlash: warningFlash,
            now: now)
        let options = self.menuBarLayoutRenderOptions(
            forInstanceID: provider.instanceID,
            button: self.statusItem.button,
            now: now,
            forceStackedStyle: true)
        return self.menuBarLayoutRenderer.render(
            layout: resolution.layout,
            data: data,
            icon: icon,
            options: options)
    }

    private func isStatusItemHighlighted(forInstanceID instanceID: ProviderInstanceID, button: NSButton?) -> Bool {
        // Tracking sessions start before openMenus is populated and end before AppKit clears its highlight.
        if let menu = self.shouldMergeIcons ? self.mergedMenu : self.providerMenus[instanceID] {
            return self.menuSession.menuInteractionGeneration(for: ObjectIdentifier(menu)) != nil
        }
        return button?.isHighlighted == true
    }

    func providerTintColor(for provider: UsageProvider, button: NSButton) -> NSColor? {
        guard self.settings.menuBarColorByProvider else { return nil }
        return MenuBarLayoutRenderer.effectiveProviderTintColor(
            for: provider,
            options: self.menuBarLayoutRenderOptions(forInstanceID: provider.instanceID, button: button, now: Date()))
    }

    func menuBarLayoutRenderOptions(
        forInstanceID instanceID: ProviderInstanceID,
        button: NSButton?,
        now: Date,
        forceStackedStyle: Bool = false,
        isStale: Bool? = nil) -> MenuBarLayoutRenderOptions
    {
        let appearanceName = (button?.effectiveAppearance ?? NSApp.effectiveAppearance).name.rawValue
        return MenuBarLayoutRenderOptions(
            size: self.settings.menuBarLayoutSize,
            highContrast: self.shouldUseHighContrastStatusItemContent
                || (self.settings.menuBarColorByProvider && (self.settings.menuBarHighContrastOnInactiveDisplays
                        || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)),
            showUsed: self.settings.usageBarsShowUsed,
            conditionals: self.settings.menuBarLayoutConditionals,
            appearanceName: appearanceName,
            isDebugApp: Self.isDebugApp(bundleIdentifier: Bundle.main.bundleIdentifier),
            isStale: isStale ?? instanceID.firstPartyProvider.map { self.menuBarIsStale(for: $0) }
                ?? (self.store.errors[instanceID] != nil),
            isHighlighted: self.isStatusItemHighlighted(forInstanceID: instanceID, button: button),
            now: now,
            verticalAdjustment: self.settings.menuBarLayoutVerticalAdjustment,
            colorPace: self.settings.menuBarColorPace,
            colorByProvider: self.settings.menuBarColorByProvider,
            forceStackedStyle: forceStackedStyle,
            monospacedDigits: self.settings.menuBarLayoutMonospacedDigits,
            showWindowLabels: self.settings.menuBarLayoutShowWindowLabels)
    }

    func menuBarLayoutRenderData(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        warningFlash: Bool,
        now: Date = .init()) -> MenuBarLayoutRenderData
    {
        self.store.menuBarLayoutRenderData(
            provider: provider,
            snapshot: snapshot,
            iconKey: "\(provider.rawValue):\(warningFlash ? "warning" : "normal")",
            accountLabel: self.menuBarLayoutAccountLabel(provider: provider, snapshot: snapshot),
            costs: self.menuBarLayoutCosts(provider: provider, now: now),
            includeLocalDerivedData: !self.menuBarUsageSource(for: provider).isFleet,
            now: now)
    }

    func menuBarLayoutCodexCredits(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        now: Date = .init()) -> CreditsSnapshot?
    {
        guard !self.menuBarUsageSource(for: provider).isFleet else { return nil }
        return self.store.codexConsumerProjectionIfNeeded(
            for: provider,
            surface: .menuBar,
            snapshotOverride: snapshot,
            now: now)?.credits?.snapshot
    }

    func menuBarLayoutAccountLabel(provider: UsageProvider, snapshot: UsageSnapshot?) -> String? {
        let rawAccountLabel = snapshot?.accountEmail(for: provider)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return self.settings.hidePersonalInfo || rawAccountLabel?.isEmpty != false
            ? nil
            : rawAccountLabel
    }

    func menuBarLayoutCosts(
        provider: UsageProvider,
        now: Date = .init())
        -> MenuBarLayoutCostValues
    {
        guard !self.menuBarUsageSource(for: provider).isFleet else {
            return MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil)
        }
        return MenuBarLayoutCostResolver.values(
            snapshot: self.store.tokenSnapshotForCurrentProviderConfig(for: provider)?.snapshot,
            preferredCurrencyCode: self.settings.preferredCurrencyCode,
            now: now)
    }

    /// Select dates from the same semantic windows as reset display tokens. Keep styles separate:
    /// an absolute weekly clock must not cause minute-by-minute countdown wakeups.
    func menuBarLayoutResetDates(
        for provider: UsageProvider,
        now: Date,
        absolute: Bool? = nil) -> [Date]
    {
        let layout = self.renderedMenuBarLayoutResolution(for: provider).layout
        return self.menuBarLayoutResets(layout: layout, now: now) {
            self.menuBarLayoutRenderData(for: provider.instanceID, now: now)
        }.dates.compactMap { absolute == nil || $0.absolute == absolute ? $0.date : nil }
    }

    static func applyMenuBarLayoutContent(
        _ rendered: MenuBarLayoutRenderedTitle,
        for button: NSButton,
        gap: MenuBarLayoutGap) -> CGFloat
    {
        // Use one centered canvas for both monochrome and rich stacked rows.
        let statusImage = rendered.statusImage ?? (rendered.leadingIcon == nil
            ? MenuBarLayoutRenderer.richStackedStatusImage(
                title: rendered.attributedTitle,
                verticalAdjustment: rendered.verticalAdjustment,
                appearance: button.effectiveAppearance)
            : nil)
        let title = statusImage == nil ? rendered.attributedTitle : NSAttributedString()
        if !button.attributedTitle.isEqual(to: title) {
            button.attributedTitle = title
        }
        let image = statusImage ?? rendered.leadingIcon
        if button.image !== image {
            button.image = image
        }
        let position: NSControl.ImagePosition = image == nil ? .noImage : (title.length > 0 ? .imageLeft : .imageOnly)
        if button.imagePosition != position {
            button.imagePosition = position
        }
        if button.accessibilityTitle() != rendered.accessibilityLabel {
            button.setAccessibilityTitle(rendered.accessibilityLabel)
        }

        // AppKit exposes no content-inset API on NSStatusBarButton. Explicit item length is the actual
        // status-item padding mechanism: tight removes most edge space; regular keeps the native breathing room.
        return rendered.statusItemWidth(gap: gap)
    }

    @objc func refreshStatusItemContentForColorMode() {
        guard !self.hasPreparedForAppShutdown else { return }
        self.renderCodexPins()
        let hasRichImage = ([self.statusItem] + Array(self.statusItems.values))
            .contains { $0.isVisible && $0.button?.image?.isTemplate == false }
        // Rich images capture appearance even when provider coloring is disabled.
        guard self.settings.menuBarColorByProvider || self.shouldUseHighContrastStatusItemContent || hasRichImage else {
            return
        }

        if self.shouldMergeIcons {
            _ = self.applyIcon(phase: nil, bypassMergedMenuTrackingDeferral: true)
        } else {
            for provider in self.store.enabledFirstPartyProvidersForDisplay() {
                _ = self.applyIcon(for: provider, phase: nil)
            }
        }
    }
}

/// Shared layout values keep the editor and status item on the same balance and quota projection.
extension UsageStore {
    func menuBarLayoutRenderData(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        iconKey: String,
        accountLabel: String?,
        costs: MenuBarLayoutCostValues,
        includeLocalDerivedData: Bool = true,
        now: Date = .init())
        -> MenuBarLayoutRenderData
    {
        let windows = self.menuBarLayoutWindows(
            provider: provider,
            snapshot: snapshot,
            includeLocalDerivedData: includeLocalDerivedData,
            now: now)
        let costs = includeLocalDerivedData
            ? costs
            : MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil)
        let scopedNamed = MenuBarLayoutSemanticWindowResolver.scopedWeeklyNamedWindow(snapshot: snapshot)
        // Each displayed pace and its conditional delta must come from the same score.
        func pace(_ window: RateWindow?, minimumElapsedPercent: Double? = nil) -> UsagePace? {
            guard includeLocalDerivedData, let window else { return nil }
            return self.weeklyPace(
                provider: provider,
                window: window,
                dataConfidence: snapshot?.dataConfidence ?? .unknown,
                now: now,
                minimumElapsedPercent: minimumElapsedPercent)
        }
        func paceText(_ pace: UsagePace?) -> String? {
            MenuBarDisplayText.paceText(pace: pace, reservePositive: self.settings.menuBarPaceReservePositive)
        }

        let sessionPace = pace(windows.session)
        let weeklyPace = pace(windows.weekly, minimumElapsedPercent: 1)
        let automaticPace = pace(windows.automatic)
        // Run-out has no 1% elapsed fallback, even when the weekly token does.
        let runOutPace = windows.weekly == nil ? automaticPace : pace(windows.weekly)
        let runsOut = runOutPace
            .flatMap { UsagePaceText.weeklyDetail(provider: provider, pace: $0, now: now).rightLabel }
        let balanceAmounts = MenuBarLayoutBalanceResolver.balanceAmountsUSD(
            provider: provider,
            snapshot: snapshot,
            showsOptionalCredits: self.settings.showOptionalCreditsAndExtraUsage)
        let codexCredits = includeLocalDerivedData ? self.codexConsumerProjectionIfNeeded(
            for: provider,
            surface: .menuBar,
            snapshotOverride: snapshot,
            now: now)?.credits?.snapshot : nil
        let spend = includeLocalDerivedData
            ? self.menuBarLayoutSpend(provider: provider, snapshot: snapshot, now: now) : .unavailable
        let providerName = L(self.metadata(for: provider).displayName)
        let automatic = MenuBarLayoutRenderWindow(windows.automatic)

        return MenuBarLayoutRenderData(
            provider: provider.instanceID,
            quotaIsEstimated: snapshot?.dataConfidence == .estimated,
            iconKey: iconKey,
            providerName: providerName,
            accountLabel: includeLocalDerivedData ? accountLabel : nil,
            laneLabels: MenuBarLayoutLaneLabels(provider: provider, snapshot: snapshot),
            primary: MenuBarLayoutRenderWindow(windows.primary),
            secondary: MenuBarLayoutRenderWindow(windows.secondary),
            tertiary: MenuBarLayoutRenderWindow(windows.tertiary),
            extraRateWindows: MenuBarLayoutNamedExtra.windows(
                provider: provider, snapshot: snapshot, includeUnavailable: true, includeDynamic: true)
                .map { named in
                    var extra = MenuBarLayoutRenderExtra(named)
                    if extra.window != nil, let score = pace(named.window) {
                        extra.pace = paceText(score)
                        extra.paceDelta = score.deltaPercent.rounded()
                    }
                    return extra
                },
            session: MenuBarLayoutRenderWindow(windows.session),
            weekly: MenuBarLayoutRenderWindow(windows.weekly),
            scopedWeekly: MenuBarLayoutRenderWindow(scopedNamed?.window),
            scopedWeeklyTitle: scopedNamed?.title,
            automatic: automatic,
            automaticText: StatusItemController.menuBarLayoutAutomaticText(
                provider: provider,
                snapshot: snapshot,
                automatic: automatic,
                showsOptionalCredits: self.settings.showOptionalCreditsAndExtraUsage),
            sessionPace: paceText(sessionPace),
            weeklyPace: paceText(weeklyPace),
            automaticPace: paceText(automaticPace),
            runsOut: runsOut,
            balance: MenuBarLayoutBalanceResolver.balance(
                provider: provider,
                snapshot: snapshot,
                codexCredits: codexCredits,
                showsOptionalCredits: self.settings.showOptionalCreditsAndExtraUsage),
            tokensPerMinute: snapshot?.throughput?.latestTokensPerMinute,
            tokensSparkline: snapshot?.throughput.map { MenuBarTokensSparkline(minutes: $0.minutes) },
            costToday: costs.today,
            cost30d: costs.last30Days,
            metrics: MenuBarLayoutRenderMetrics(
                sessionPaceDelta: sessionPace?.deltaPercent.rounded(),
                weeklyPaceDelta: weeklyPace?.deltaPercent.rounded(),
                automaticPaceDelta: automaticPace?.deltaPercent.rounded(),
                runsOutMinutes: runOutPace?.etaSeconds.map { Int(($0 / 60).rounded()) },
                balanceRemainingUSD: balanceAmounts.remaining,
                balanceUsedUSD: balanceAmounts.used,
                costTodayUSD: costs.todayUSD,
                cost30dUSD: costs.last30DaysUSD,
                spendPaceDelta: spend.paceDelta,
                spendUsedUSD: spend.usedUSD,
                spendRemainingUSD: spend.remainingUSD),
            spend: MenuBarLayoutRenderWindow(spend.window),
            spendPace: spend.pace,
            spendAmount: spend.amount,
            spendBudget: spend.budget,
            spendCurrencySymbol: spend.currencySymbol)
    }

    func menuBarLayoutWindows(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        includeLocalDerivedData: Bool = true,
        now: Date)
        -> MenuBarLayoutWindows
    {
        let spend = includeLocalDerivedData ? self.spendLimit(for: provider, snapshot: snapshot, now: now)?.window : nil
        if includeLocalDerivedData, provider == .codex,
           let projection = self.codexConsumerProjectionIfNeeded(
               for: provider,
               surface: .menuBar,
               snapshotOverride: snapshot,
               now: now)
        {
            let session = projection.menuBarSelectableRateWindow(for: .session)
            let weekly = projection.menuBarSelectableRateWindow(for: .weekly)
            let automatic = projection.automaticMenuBarWindow()
            return MenuBarLayoutWindows(
                primary: session,
                secondary: weekly,
                tertiary: snapshot?.tertiary,
                session: session,
                weekly: weekly,
                automatic: automatic,
                spend: spend)
        }

        let snapshot = snapshot.map(ProviderDescriptorRegistry.descriptor(for: provider).presentation.quotaSnapshot)
        let semanticWindows = MenuBarLayoutSemanticWindowResolver.windows(
            provider: provider,
            snapshot: snapshot)
        // Provider-specific by design: Mistral's automatic lane can explicitly select its Monthly Plan window.
        let automaticPreference = provider == .mistral
            ? self.settings.menuBarMetricPreference(for: provider, snapshot: snapshot)
            : .automatic
        let automatic = MenuBarMetricWindowResolver.rateWindow(
            preference: automaticPreference,
            provider: provider,
            snapshot: snapshot,
            supportsAverage: self.settings.menuBarMetricSupportsAverage(for: provider),
            antigravityPrioritizeExhaustedQuotas: self.settings.antigravityPrioritizeExhaustedQuotas,
            now: now)
        return MenuBarLayoutWindows(
            primary: snapshot?.primary,
            secondary: snapshot?.secondary,
            tertiary: snapshot?.tertiary,
            session: semanticWindows.session,
            weekly: semanticWindows.weekly,
            automatic: MenuBarLayoutAutomaticWindowDisplayNormalizer.normalized(
                provider: provider,
                snapshot: snapshot,
                window: automatic),
            spend: spend)
    }
}
