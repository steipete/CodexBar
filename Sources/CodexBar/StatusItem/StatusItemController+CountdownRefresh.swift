import CodexBarCore
import Foundation

extension StatusItemController {
    private nonisolated static let menuBarCountdownRefreshEpsilon: TimeInterval = 0.05

    func scheduleMenuBarCountdownRefreshIfNeeded(now: Date = .init()) {
        self.menuBarCountdownRefreshTask?.cancel()
        self.menuBarCountdownRefreshTask = nil

        var delays = self.codexPinDisplays.values.compactMap { display in
            display.nextReset.map { max(0, $0.timeIntervalSince(now)) + Self.menuBarCountdownRefreshEpsilon }
        }
        let providers = self.menuBarRefreshProviders(mergeIcons: self.shouldMergeIcons)
        let displayMode = self.settings.menuBarDisplayMode
        let refreshLegacyResets = self.settings.menuBarShowsBrandIconWithPercent
            && (displayMode == .resetTime || self.settings.menuBarShowsResetTimeWhenExhausted)

        var countdownResetDates: [Date] = []
        var absoluteResetDates: [Date] = []
        for provider in providers {
            let resolution = self.renderedMenuBarLayoutResolution(forInstanceID: provider)
            if !resolution.usesLegacyRendering,
               self.settings.menuBarIconStyle == .iconAndPercent
            {
                if provider.activeFirstPartyProvider == nil,
                   self.store.menuBarSnapshot(for: provider)?.menuBarItems.isEmpty == false
                {
                    continue
                }
                let resets = self.menuBarLayoutResets(layout: resolution.layout, now: now) {
                    self.menuBarLayoutRenderData(for: provider, now: now)
                }
                for (date, absolute) in resets.dates {
                    if absolute {
                        absoluteResetDates.append(date)
                    } else {
                        countdownResetDates.append(date)
                    }
                }
                delays += resets.delays
                if let builtIn = provider.activeFirstPartyProvider {
                    delays += self.menuBarPaceRefreshDelays(
                        provider: builtIn, resolution: resolution, now: now)
                }
                continue
            }

            guard refreshLegacyResets, let builtIn = provider.activeFirstPartyProvider else { continue }
            let resetDates = self.menuBarDisplayedResetDates(for: builtIn, now: now)
            switch self.settings.resetTimeDisplayStyle {
            case .countdown, .combined:
                countdownResetDates.append(contentsOf: resetDates)
            case .absolute:
                absoluteResetDates.append(contentsOf: resetDates)
            }
        }

        if let delay = Self.menuBarCountdownRefreshDelay(resetDates: countdownResetDates, now: now) {
            // Match the formatter's visible precision, then observe expiration for exhausted-lane transitions.
            delays.append(delay)
        }
        if let delay = Self.menuBarAbsoluteRefreshDelay(resetDates: absoluteResetDates, now: now) {
            // Absolute clocks don't tick each minute, but their human-friendly date label can change at
            // local midnight (for example, "tomorrow" becomes a same-day time). Wake at that boundary or
            // the reset itself, whichever comes first; the next icon update schedules any later boundary.
            delays.append(delay)
        }

        if self.menuBarObservesCodexReset(providers: providers.compactMap(\.activeFirstPartyProvider)) {
            let projection = self.store.codexConsumerProjection(surface: .menuBar, now: now)
            if let resetAt = projection.nextMenuBarStateChangeAt {
                delays.append(max(
                    Self.menuBarCountdownRefreshEpsilon,
                    resetAt.timeIntervalSince(now) + Self.menuBarCountdownRefreshEpsilon))
            }
        }
        guard let delay = delays.min() else { return }

        self.menuBarCountdownRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.menuBarCountdownRefreshTask = nil
            self.updateIcons()
        }
    }

    nonisolated static func menuBarCountdownRefreshDelay(
        resetDates: [Date],
        now: Date)
        -> TimeInterval?
    {
        resetDates.compactMap { resetDate -> TimeInterval? in
            let remaining = resetDate.timeIntervalSince(now)
            guard remaining > 0 else { return nil }
            let displayedMinutes = ceil(remaining / 60)
            let displayedHours = floor(displayedMinutes / 60)
            let nextMinutes = displayedMinutes >= 1440 && displayedHours.truncatingRemainder(dividingBy: 24) > 0
                ? displayedHours * 60 - 1 : displayedMinutes - 1
            let nextBoundaryRemaining = remaining >= 1 ? max(1, nextMinutes * 60) : 0
            return max(
                self.menuBarCountdownRefreshEpsilon,
                remaining - nextBoundaryRemaining + self.menuBarCountdownRefreshEpsilon)
        }.min()
    }

    nonisolated static func menuBarAbsoluteRefreshDelay(
        resetDates: [Date],
        now: Date,
        calendar: Calendar = .current)
        -> TimeInterval?
    {
        guard !resetDates.isEmpty, let nextDayStart = calendar.dateInterval(of: .day, for: now)?.end else { return nil }

        return resetDates.compactMap { resetDate -> TimeInterval? in
            guard resetDate > now else { return nil }
            let nextTextChange = min(resetDate, nextDayStart)
            return max(
                self.menuBarCountdownRefreshEpsilon,
                nextTextChange.timeIntervalSince(now) + self.menuBarCountdownRefreshEpsilon)
        }.min()
    }

    /// Resolve visible clocks and predicate wakeups against one snapshot. Static layouts need neither.
    func menuBarLayoutResets(
        layout: MenuBarLayout,
        now: Date,
        renderData: () -> MenuBarLayoutRenderData)
        -> (dates: [(date: Date, absolute: Bool)], delays: [TimeInterval])
    {
        let rules = self.settings.menuBarLayoutConditionals
        let predicates = layout.referencedConditionalPredicates(conditionals: rules)
            .filter { $0.metric.kind == .hours && $0.metric != .runsOutIn }
        guard !predicates.isEmpty || layout.flattenedTokens(conditionals: rules).contains(where: {
            $0.resetWindow != nil || $0.extraResetID != nil
        }) else { return ([], []) }

        let data = renderData()
        let conditionals = MenuBarLayoutConditional.byID(rules)
        let outcomes = conditionals.mapValues { $0.evaluatesTrue(data: data, now: now) }
        let dates = layout.lines.joined().compactMap { token -> (Date, Bool)? in
            guard let visible = MenuBarLayoutRenderer.resolvedDisplayToken(
                token, data: data, conditionals: conditionals, outcomes: outcomes),
                let date = MenuBarLayoutRenderer.resetWindow(for: visible, data: data)?.resetsAt
            else { return nil }
            return (date, visible.resetIsAbsolute)
        }

        // A hidden reset can become visible at a predicate threshold or expiration.
        let delays = predicates.compactMap { predicate -> TimeInterval? in
            let window: MenuBarLayoutRenderWindow? = switch predicate.metric {
            case .sessionResetsIn: data.session
            case .weeklyResetsIn: data.weekly
            case .scopedWeeklyResetsIn: data.scopedWeekly
            case .automaticResetsIn: data.automatic
            case .spendResetsIn: data.spend
            default: nil
            }
            guard let resetsAt = window?.resetsAt, resetsAt > now else { return nil }
            let flipAt = resetsAt.addingTimeInterval(-predicate.threshold * 3600)
            let nextChange = flipAt >= now ? min(flipAt, resetsAt) : resetsAt
            return nextChange.timeIntervalSince(now) + Self.menuBarCountdownRefreshEpsilon
        }
        return (dates, delays)
    }

    func menuBarRefreshProviders(mergeIcons: Bool) -> [ProviderInstanceID] {
        if let stackedProviders = self.stackedMergeIconProvidersIfActive() {
            return stackedProviders.providers.map(\.instanceID)
        }
        if mergeIcons {
            return [self.primaryProviderForUnifiedIcon()]
        }
        if self.store.debugForceAnimation { return UsageProvider.allCases.map(\.instanceID) }
        let visible = Set(self.menuBarEligibleProviders())
        if visible.isEmpty { return self.fallbackProvider.map { [$0.instanceID] } ?? [] }
        return UsageProvider.allCases.filter(visible.contains).map(\.instanceID)
    }

    private func menuBarObservesCodexReset(providers: [UsageProvider]) -> Bool {
        guard !self.menuBarUsageSource(for: .codex).isFleet else { return false }
        if providers.contains(.codex) {
            return true
        }
        guard self.stackedMergeIconProvidersIfActive() == nil,
              self.shouldMergeIcons, self.settings.unifiedIconSource == .highestUsage
        else {
            return false
        }
        let activeProviders = self.store.enabledFirstPartyProvidersForDisplay()
        return self.visibleOverviewProviderIDs(enabledProviders: activeProviders).contains(.codex)
    }

    nonisolated static func menuBarPaceRefreshDelay(window: RateWindow, now: Date) -> TimeInterval? {
        guard let boundary = UsageStore.paceElapsedBoundary(
            window: window,
            minimumElapsedPercent: 1),
            boundary > now
        else { return nil }
        return max(
            self.menuBarCountdownRefreshEpsilon,
            boundary.timeIntervalSince(now) + self.menuBarCountdownRefreshEpsilon)
    }

    private func menuBarPaceRefreshDelays(
        provider: UsageProvider,
        resolution: MenuBarLayoutResolution,
        now: Date) -> [TimeInterval]
    {
        let source = self.menuBarUsageSource(for: provider)
        guard !source.isFleet else { return [] }
        let metrics = self.referencedConditionalMetrics(resolution: resolution)
        let tokens = resolution.layout.flattenedTokens(conditionals: self.settings.menuBarLayoutConditionals)
        var delays: [TimeInterval] = []
        // Run-out text and clock-derived predicates can change every minute, even without a visible pace token.
        if metrics.contains(where: \.isClockDerivedRate) || tokens.contains(.runsOut) || tokens
            .contains(.runsOutCompact)
        {
            let secondsIntoMinute = now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
            delays.append(max(
                Self.menuBarCountdownRefreshEpsilon,
                60 - secondsIntoMinute + Self.menuBarCountdownRefreshEpsilon))
        }

        // Placed tokens and predicates share the same one-shot pace eligibility boundary.
        let weekly = tokens.contains(.pace(window: .weekly)) || metrics.contains(.weeklyPace)
        let spend = tokens.contains(.pace(window: .spend)) || metrics.contains(.spendPace)
        guard weekly || spend else { return delays }
        let windows = self.menuBarLayoutWindows(provider: provider, snapshot: source.snapshot, now: now)
        for window in [weekly ? windows.weekly : nil, spend ? windows.spend : nil].compactMap(\.self) {
            let elapsedWindow = self.store.paceWindowForElapsedEligibility(provider: provider, window: window)
            if let delay = Self.menuBarPaceRefreshDelay(window: elapsedWindow, now: now) {
                delays.append(delay)
            }
        }
        return delays
    }

    /// Metrics every conditional the layout places reads.
    func referencedConditionalMetrics(
        resolution: MenuBarLayoutResolution)
        -> Set<MenuBarConditionalMetric>
    {
        Set(resolution.layout
            .referencedConditionalPredicates(conditionals: self.settings.menuBarLayoutConditionals)
            .map(\.metric))
    }

    func observeMenuBarTimeEnvironmentChanges() {
        for name in [
            Notification.Name.NSSystemClockDidChange,
            .NSSystemTimeZoneDidChange,
            .NSCalendarDayChanged,
        ] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(self.handleMenuBarTimeEnvironmentDidChange),
                name: name,
                object: nil)
        }
    }

    @objc nonisolated func handleMenuBarTimeEnvironmentDidChange() {
        Task { @MainActor [weak self] in
            guard let self, !self.hasPreparedForAppShutdown else { return }
            self.handleMenuBarTimeEnvironmentChange()
        }
    }

    func handleMenuBarTimeEnvironmentChange() {
        self.updateIcons()
    }

    #if DEBUG
    func _test_isMenuBarCountdownRefreshScheduled() -> Bool {
        self.menuBarCountdownRefreshTask != nil
    }
    #endif
}
