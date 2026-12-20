import AppKit
import CodexBarCore
import QuartzCore

extension StatusItemController {
    private static let loadingPercentEpsilon = 0.0001
    private static let blinkActiveTickInterval: Duration = .milliseconds(75)
    private static let blinkIdleFallbackInterval: Duration = .seconds(1)
    static let loadingAnimationFPS: Double = 30.0
    static let loadingAnimationPhaseIncrement: Double =
        2.7 / StatusItemController.loadingAnimationFPS
    private nonisolated static let loadingAnimationMaxContinuousDuration: TimeInterval = 30.0
    func needsMenuBarIconAnimation() -> Bool {
        // Stacked rows always render through the layout-token path (`applyStoredStackedMenuBarLayoutIfNeeded`
        // requires `menuBarShowsBrandIconWithPercent`), which has no phase-driven blink/wiggle/tilt/morph
        // rendering — scheduling the 30 FPS driver here would only burn CPU for frames that never change.
        if self.stackedMergeIconProvidersIfActive() != nil {
            return false
        }
        if self.shouldMergeIcons {
            guard let primaryProvider = self.primaryProviderForUnifiedIcon().firstPartyProvider else { return false }
            return self.shouldAnimate(provider: primaryProvider)
        }
        return UsageProvider.allCases.contains { self.shouldAnimate(provider: $0) }
    }

    func activeLoadingAnimationPhase() -> Double? {
        guard self.needsMenuBarIconAnimation(), self.animationDriver != nil else { return nil }
        return self.animationPhase
    }

    func updateBlinkingState() {
        #if DEBUG
        guard !self.isReleasedForTesting else { return }
        #endif
        guard self.isBlinkingAllowed(), !self.needsMenuBarIconAnimation(), !self.blinkingProviders().isEmpty else {
            self.stopBlinking()
            return
        }
        guard self.blinkTask == nil else { return }
        self.seedBlinkStatesIfNeeded()
        let sleep = self.blinkSleep
        self.blinkTask = Task { [weak self] in
            while !Task.isCancelled, let delay = self?.blinkTickSleepDuration() {
                do { try await sleep(delay) } catch { return }
                guard !Task.isCancelled else { return }
                self?.tickBlink()
            }
        }
    }

    private func blinkingProviders() -> [UsageProvider] {
        guard self.stackedMergeIconProvidersIfActive() == nil else { return [] }
        let merged = self.shouldMergeIcons
        let providers = merged
            ? [self.primaryProviderForUnifiedIcon()].compactMap(\.firstPartyProvider)
            : UsageProvider.allCases.filter(self.isVisible)
        return providers.filter { provider in
            guard !merged || self.isEnabled(provider),
                  !self.shouldAnimate(provider: provider) else { return false }
            // Stored layouts stay static even without an SVG; only legacy rendering falls back to a critter.
            return !self.settings.menuBarShowsBrandIconWithPercent
                || (self.renderedMenuBarLayoutResolution(for: provider).usesLegacyRendering
                    && self.brandIcon(provider) == nil)
        }
    }

    private func seedBlinkStatesIfNeeded() {
        let now = self.blinkNow()
        for provider in UsageProvider.allCases where self.blinkStates[provider.instanceID] == nil {
            self.blinkStates[provider.instanceID] = BlinkState(
                nextBlink: now.addingTimeInterval(BlinkState.randomDelay()))
        }
    }

    private func stopBlinking() {
        guard let task = self.blinkTask else { return }
        task.cancel()
        self.blinkTask = nil
        self.blinkAmounts.removeAll()
        self.applyAnimationFrame(phase: self.activeLoadingAnimationPhase())
    }

    private func applyAnimationFrame(phase: Double?) {
        if self.shouldMergeIcons {
            self.applyIcon(phase: phase)
        } else {
            for provider in UsageProvider.allCases {
                self.applyIcon(for: provider, phase: phase)
            }
        }
    }

    private func blinkTickSleepDuration() -> Duration {
        let now = self.blinkNow()
        var nextWakeAt: Date?

        for provider in self.blinkingProviders() {
            let state =
                self
                    .blinkStates[provider.instanceID]
                    ?? BlinkState(nextBlink: now.addingTimeInterval(BlinkState.randomDelay()))
            if state.blinkStart != nil {
                return Self.blinkActiveTickInterval
            }

            let candidate: Date = state.pendingSecondStart ?? state.nextBlink
            nextWakeAt = min(candidate, nextWakeAt ?? candidate)
        }

        guard let nextWakeAt else { return Self.blinkIdleFallbackInterval }
        let delay = nextWakeAt.timeIntervalSince(now)
        if delay <= 0 {
            return Self.blinkActiveTickInterval
        }
        return .seconds(delay)
    }

    private func tickBlink(now: Date? = nil) {
        let now = now ?? self.blinkNow()
        guard self.isBlinkingAllowed(at: now) else {
            self.stopBlinking()
            return
        }

        let blinkDuration: TimeInterval = 0.36
        let doubleBlinkChance = 0.18
        let doubleDelayRange: ClosedRange<TimeInterval> = 0.22...0.34
        // Cache merge state once per tick to avoid repeated enabled-provider lookups.
        let mergeIcons = self.shouldMergeIcons

        for provider in self.blinkingProviders() {
            var state =
                self
                    .blinkStates[provider.instanceID]
                    ?? BlinkState(nextBlink: now.addingTimeInterval(BlinkState.randomDelay()))

            if let pendingSecond = state.pendingSecondStart, now >= pendingSecond {
                state.blinkStart = now
                state.pendingSecondStart = nil
            }

            if let start = state.blinkStart {
                let elapsed = now.timeIntervalSince(start)
                if elapsed >= blinkDuration {
                    state.blinkStart = nil
                    if let pending = state.pendingSecondStart, now < pending {
                        // Wait for the planned double-blink.
                    } else {
                        state.pendingSecondStart = nil
                        state.nextBlink = now.addingTimeInterval(BlinkState.randomDelay())
                    }
                    self.assignMotion(amount: 0, for: provider, effect: state.effect)
                } else {
                    let progress = max(0, min(elapsed / blinkDuration, 1))
                    let symmetric = progress < 0.5 ? progress * 2 : (1 - progress) * 2
                    let eased = pow(symmetric, 2.2) // slightly punchier than smoothstep
                    self.assignMotion(amount: CGFloat(eased), for: provider, effect: state.effect)
                }
            } else if now >= state.nextBlink {
                state.blinkStart = now
                state.effect = self.randomEffect(for: provider)
                if state.effect == .blink, Double.random(in: 0...1) < doubleBlinkChance {
                    state.pendingSecondStart = now.addingTimeInterval(
                        Double.random(in: doubleDelayRange))
                }
                self.assignMotion(amount: 0, for: provider, effect: state.effect)
            } else {
                self.assignMotion(amount: 0, for: provider, effect: state.effect)
            }

            self.blinkStates[provider.instanceID] = state
            if !mergeIcons {
                self.applyIcon(for: provider, phase: nil)
            }
        }
        if mergeIcons {
            self.applyIcon(phase: nil)
        }
    }

    private func blinkAmount(for provider: UsageProvider) -> CGFloat {
        guard self.isBlinkingAllowed() else { return 0 }
        return self.blinkAmounts[provider.instanceID] ?? 0
    }

    private func wiggleAmount(for provider: UsageProvider) -> CGFloat {
        guard self.isBlinkingAllowed() else { return 0 }
        return self.wiggleAmounts[provider.instanceID] ?? 0
    }

    private func tiltAmount(for provider: UsageProvider) -> CGFloat {
        guard self.isBlinkingAllowed() else { return 0 }
        return self.tiltAmounts[provider.instanceID] ?? 0
    }

    private func assignMotion(amount: CGFloat, for provider: UsageProvider, effect: MotionEffect) {
        self.blinkAmounts[provider.instanceID] = effect == .blink ? amount : 0
        self.wiggleAmounts[provider.instanceID] = effect == .wiggle ? amount : 0
        self.tiltAmounts[provider.instanceID] = effect == .tilt ? amount : 0
    }

    private func randomEffect(for provider: UsageProvider) -> MotionEffect {
        // Provider-specific by design: Claude's star glyph uses wiggle rather than rotational tilt.
        if provider == .claude {
            Bool.random() ? .blink : .wiggle
        } else {
            Bool.random() ? .blink : .tilt
        }
    }

    private func isBlinkingAllowed(at date: Date? = nil) -> Bool {
        if self.settings.randomBlinkEnabled {
            return true
        }
        if let until = self.blinkForceUntil, until > (date ?? self.blinkNow()) {
            return true
        }
        self.blinkForceUntil = nil
        return false
    }

    @discardableResult
    func applyIcon(
        phase: Double?,
        bypassMergedMenuTrackingDeferral: Bool = false) -> Bool
    {
        guard let button = self.statusItem.button else { return false }
        if !bypassMergedMenuTrackingDeferral, self.shouldMergeIcons, self.isMergedMenuOpen {
            self.deferredMergedIconRenderAfterTracking = true
            self.noteIconPerfRender(skipped: true)
            return true
        }
        defer {
            let providers = self.stackedMergeIconProvidersIfActive()?.providers
                ?? self.primaryProviderForUnifiedIcon().firstPartyProvider.map { [$0] } ?? []
            self.updateMenuBarSourceDescription(for: button, providers: providers)
        }

        if let rows = self.stackedMergeIconProvidersIfActive(),
           let result = self.applyStoredStackedMenuBarLayoutIfNeeded(rows: rows)
        {
            return result
        }
        let selected = self.primaryProviderForUnifiedIcon()
        guard let provider = selected.firstPartyProvider else {
            guard let plugin = UserProviderPluginRegistry.plugin(for: selected) else { return false }
            let snapshot = self.store.menuBarSnapshot(for: selected)
            let showUsed = self.settings.usageBarsShowUsed
            let lanes = Self.pluginMeterPercents(snapshot: snapshot, showUsed: showUsed)
            let showBrand = self.settings.menuBarShowsBrandIconWithPercent
            // Returning to a built-in provider must redraw even if its last quota is unchanged.
            self.lastAppliedMergedIconRenderSignature = nil
            if showBrand, let snapshot, !snapshot.menuBarItems.isEmpty {
                let elements = PluginMenuBarSummaryRenderer.elements(snapshot: snapshot, showUsed: showUsed)
                let options = PluginMenuBarSummaryRenderer.Options(
                    sourceHash: plugin.sourceHash,
                    monospaced: self.settings.menuBarLayoutMonospacedDigits,
                    highContrast: self.shouldUseHighContrastStatusItemContent,
                    appearance: button.effectiveAppearance.name.rawValue)
                let rendered = self.menuBarLayoutRenderer.pluginSummary.render(
                    elements: elements, options: options, fallbackIcon: {
                        Self.userPluginSwitcherIcon(for: plugin, snapshot: nil, brandIcon: self.brandIcon)
                    })
                let cached = button.image === rendered.statusImage
                    && (rendered.statusImage != nil || button.attributedTitle.isEqual(to: rendered.attributedTitle))
                self.statusItem.length = Self.applyMenuBarLayoutContent(
                    rendered, for: button, gap: self.settings.menuBarLayoutGap)
                self.noteIconPerfRender(skipped: cached)
                return cached
            }
            let image = showBrand ? self.userPluginSwitcherIcon(for: plugin) : IconRenderer.makeIcon(
                primaryRemaining: lanes.primary,
                weeklyRemaining: lanes.secondary,
                creditsRemaining: nil,
                stale: self.store.errors[selected] != nil,
                style: .combined,
                hideCritters: true)
            if let result = self.applyPluginMenuBarLayout(instanceID: selected, icon: image) {
                self.noteIconPerfRender(skipped: result)
                return result
            }
            self.statusItem.length = NSStatusItem.variableLength
            self.setButtonContent(image: image, title: nil, tint: nil, for: button)
            self.noteIconPerfRender(skipped: false)
            return false
        }
        return self.applyIcon(for: provider, phase: phase, statusItem: self.statusItem, merged: true)
    }

    func applyDeferredMergedIconRenderAfterTrackingIfNeeded() {
        guard self.deferredMergedIconRenderAfterTracking else { return }
        guard self.shouldMergeIcons else {
            self.deferredMergedIconRenderAfterTracking = false
            return
        }
        guard !self.isMergedMenuOpen else { return }
        self.deferredMergedIconRenderAfterTracking = false
        let phase: Double? = self.animationDriver == nil ? nil : self.animationPhase
        self.applyIcon(phase: phase)
    }

    private func shouldSkipMergedIconRender(_ signature: String) -> Bool {
        if self.shouldMergeIcons, self.lastAppliedMergedIconRenderSignature == signature {
            return true
        }
        self.lastAppliedMergedIconRenderSignature = signature
        return false
    }

    private func shouldSkipProviderIconRender(provider: UsageProvider, signature: String) -> Bool {
        if self.lastAppliedProviderIconRenderSignatures[provider.instanceID] == signature {
            return true
        }
        self.lastAppliedProviderIconRenderSignatures[provider.instanceID] = signature
        return false
    }

    @discardableResult
    func applyIcon(for provider: UsageProvider, phase: Double?) -> Bool {
        guard let statusItem = self.statusItems[provider.instanceID] else { return false }
        return self.applyIcon(for: provider, phase: phase, statusItem: statusItem, merged: false)
    }

    // swiftlint:disable:next function_body_length
    private func applyIcon(
        for provider: UsageProvider,
        phase: Double?,
        statusItem: NSStatusItem,
        merged: Bool) -> Bool
    {
        guard let button = statusItem.button else { return false }
        if !merged {
            self.updateMenuBarSourceDescription(for: button, providers: [provider])
        }
        let shouldSkipRender: (String) -> Bool = { signature in
            merged ? self.shouldSkipMergedIconRender(signature)
                : self.shouldSkipProviderIconRender(provider: provider, signature: signature)
        }
        let providerTint = self.providerTintColor(for: provider, button: button)
        let snapshot = self.menuBarUsageSource(for: provider).snapshot
        // IconRenderer treats these values as a left-to-right "progress fill" percentage; depending on the
        // user setting we pass either "percent left" or "percent used".
        let showUsed = self.settings.usageBarsShowUsed
        let showBrandPercent = self.settings.menuBarShowsBrandIconWithPercent
        if !showBrandPercent {
            statusItem.length = NSStatusItem.variableLength
        }
        let style = merged ? self.store.iconStyle : self.store.style(for: provider)
        let warningFlash = self.quotaWarningFlashActive(provider: provider)

        if showBrandPercent,
           let wasCached = self.applyStoredMenuBarLayoutIfNeeded(
               provider: provider,
               snapshot: snapshot,
               icon: self.brandIcon(provider),
               warningFlash: warningFlash,
               statusItem: statusItem)
        {
            self.noteIconPerfRender(skipped: wasCached)
            return wasCached
        }

        if showBrandPercent || IconRemainingResolver.usesNeutralGlyph(provider: provider, snapshot: snapshot),
           let brand = self.brandIcon(provider)
        {
            var quotas: [(String, RateWindow)] = []
            let displayText = showBrandPercent ? self.menuBarDisplayText(for: provider, snapshot: snapshot) {
                quotas.append(($0, $1))
            } : nil
            let displayedImage = warningFlash ? Self.quotaWarningFlashImage(base: brand) : brand
            let signature = [
                "mode=brandPercent",
                "provider=\(provider.rawValue)",
                "style=\(String(describing: style))",
                "text=\(displayText ?? "nil")",
                "warningFlash=\(warningFlash ? "1" : "0")",
                "highContrast=\(self.shouldUseHighContrastStatusItemContent ? "1" : "0")",
                "providerTint=\(providerTint?.description ?? "template")",
            ].joined(separator: "|")
            let cached = shouldSkipRender(signature)
            self.setButtonContent(image: displayedImage, title: displayText, tint: providerTint, for: button)
            if showBrandPercent {
                self.applyQuotaColors(quotas, provider: provider, button: button)
            }
            self.noteIconPerfRender(skipped: cached)
            return cached
        }

        // OpenRouter always gets a meter here — the brand-logo fallback was removed on purpose.
        let resolved = self.resolvedMenuBarIconPercents(
            provider: provider,
            snapshot: snapshot,
            style: self.store.style(for: provider),
            showUsed: showUsed)
        var primary = resolved?.primary
        var weekly = resolved?.secondary
        var credits = self.menuBarCreditsRemainingForIcon(provider: provider, snapshot: snapshot)
        var stale = self.menuBarIsStale(for: provider)
        var morphProgress: Double?

        let needsAnimation = merged ? self.needsMenuBarIconAnimation() : self.shouldAnimate(provider: provider)
        if let phase, needsAnimation {
            var pattern = self.animationPattern
            // Provider-specific by design: Claude's star glyph cannot render the icon-only unbraid transition.
            if pattern == .unbraid, (merged && style == .combined) || (!merged && provider == .claude) {
                pattern = .cylon
            }
            if pattern == .unbraid {
                morphProgress = pattern.value(phase: phase) / 100
            } else {
                // Keep loading animation layout stable: IconRenderer switches layouts at `weeklyRemaining == 0`.
                primary = max(pattern.value(phase: phase), Self.loadingPercentEpsilon)
                weekly = max(
                    pattern.value(phase: phase + pattern.secondaryOffset),
                    Self.loadingPercentEpsilon)
                credits = nil
                stale = false
            }
        }

        let isLoading = phase != nil && needsAnimation
        let blink = merged
            ? (style == .combined ? 0 : self.blinkAmount(for: provider))
            : self.loadingBlinkAmount(for: provider, style: style, phase: isLoading ? phase : nil)
        let wiggle = merged && style == .combined ? 0 : self.wiggleAmount(for: provider)
        let tilt = merged && style == .combined ? 0 : self.tiltAmount(for: provider) * .pi / 28
        let activity = merged ? "anim=\(needsAnimation ? 1 : 0)" : "loading=\(isLoading ? 1 : 0)"
        let statusIndicator = self.store.statusIndicator(for: provider)
        // Brand + percent returns above; remaining paths are image-only apart from the debug marker.
        let canSkipCachedRender = Self.prepareButtonForImageOnlyCacheHit(
            button,
            highContrast: self.shouldUseHighContrastStatusItemContent,
            isDebugApp: Self.isDebugApp(bundleIdentifier: Bundle.main.bundleIdentifier))
        let image: NSImage
        if let morphProgress {
            let signature = [
                "mode=morph",
                "provider=\(provider.rawValue)",
                "style=\(String(describing: style))",
                "morph=\(Self.iconSignatureValue(morphProgress))",
                "status=\(statusIndicator.rawValue)",
                "warningFlash=\(warningFlash ? "1" : "0")",
                activity,
                "hideCritters=\(self.settings.menuBarHidesCritters ? "1" : "0")",
                "highContrast=\(self.shouldUseHighContrastStatusItemContent ? "1" : "0")",
                "providerTint=\(providerTint?.description ?? "template")",
            ].joined(separator: "|")
            if shouldSkipRender(signature), canSkipCachedRender {
                self.noteIconPerfRender(skipped: true)
                return true
            }
            image = IconRenderer.makeMorphIcon(
                progress: morphProgress,
                style: style,
                hideCritters: self.settings.menuBarHidesCritters)
        } else {
            let signature = [
                "mode=icon;measured=\(snapshot?.primary?.measured != nil)",
                "provider=\(provider.rawValue)",
                "style=\(String(describing: style))",
                "primary=\(Self.iconSignatureValue(primary))",
                "weekly=\(Self.iconSignatureValue(weekly))",
                "credits=\(Self.iconSignatureValue(credits))",
                "stale=\(stale ? "1" : "0")",
                "status=\(statusIndicator.rawValue)",
                "blink=\(Self.iconSignatureValue(Double(blink)))",
                "wiggle=\(Self.iconSignatureValue(Double(wiggle)))",
                "tilt=\(Self.iconSignatureValue(Double(tilt)))",
                "warningFlash=\(warningFlash ? "1" : "0")",
                activity,
                "hideCritters=\(self.settings.menuBarHidesCritters ? "1" : "0")",
                "highContrast=\(self.shouldUseHighContrastStatusItemContent ? "1" : "0")",
                "providerTint=\(providerTint?.description ?? "template")",
            ].joined(separator: "|")
            if shouldSkipRender(signature), canSkipCachedRender {
                self.noteIconPerfRender(skipped: true)
                return true
            }
            image = IconRenderer.makeIcon(
                primaryRemaining: primary,
                weeklyRemaining: weekly,
                creditsRemaining: credits,
                stale: stale,
                style: style,
                blink: blink,
                wiggle: wiggle,
                tilt: tilt,
                statusIndicator: statusIndicator,
                hideCritters: self.settings.menuBarHidesCritters,
                quotaLayoutPolicy: .provider(provider, snapshot: snapshot))
        }
        self.setButtonContent(
            image: warningFlash ? Self.quotaWarningFlashImage(base: image) : image,
            title: nil,
            tint: providerTint,
            for: button)
        self.noteIconPerfRender(skipped: false)
        return false
    }

    private func loadingBlinkAmount(for provider: UsageProvider, style: IconStyle, phase: Double?) -> CGFloat {
        guard style == .warp, let phase else { return self.blinkAmount(for: provider) }
        let normalized = (sin(phase * 3) + 1) / 2
        return CGFloat(max(0, min(normalized, 1)))
    }

    static func iconSignatureValue(_ value: Double?) -> String {
        guard let value else { return "nil" }
        return String(format: "%.3f", value)
    }

    func resolvedMenuBarIconPercents(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        style: IconStyle,
        showUsed: Bool)
        -> (primary: Double?, secondary: Double?)?
    {
        guard let snapshot else { return nil }
        let preference = self.settings.menuBarMetricPreference(for: provider, snapshot: snapshot)
        if preference == .monthlyPlan {
            let window = MenuBarMetricWindowResolver.rateWindow(
                preference: preference,
                provider: provider,
                snapshot: snapshot,
                supportsAverage: self.settings.menuBarMetricSupportsAverage(for: provider))
            return (primary: showUsed ? window?.usedPercent : window?.remainingPercent, secondary: nil)
        }
        // Provider-specific by design: Mistral's balance/spend text replaces percentage lanes in its icon.
        if provider == .mistral {
            return (primary: nil, secondary: nil)
        }
        return IconRemainingResolver.resolvedPercents(
            snapshot: snapshot,
            style: style,
            showUsed: showUsed,
            secondaryOverrideWindowID: self.settings.copilotIconSecondaryWindowOverrideID(snapshot: snapshot))
    }

    func menuBarCreditsRemainingForIcon(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        now: Date = Date()) -> Double?
    {
        // Derive the menu-bar credits fallback from the same Codex projection path the rendered
        // icon and menu use (`codexConsumerProjection` -> `menuBarFallback`), instead of a
        // hand-rolled rate-window predicate. The projection is pure value composition over
        // already-loaded snapshot/credits state (no IO), so this stays cheap while keeping the
        // icon render, this signature input, and the menu-bar fallback semantics on a single
        // source of truth — a hand-rolled approximation can silently drift from the projection
        // as its fallback logic evolves.
        // Provider-specific by design: only Codex projects credits into the menu-bar icon fallback.
        guard provider == .codex, !self.menuBarUsageSource(for: provider).isFleet else { return nil }
        return self.store.codexMenuBarCreditsRemaining(
            snapshotOverride: snapshot,
            now: now)
    }

    func quotaWarningFlashActive(provider: UsageProvider, now: Date = Date()) -> Bool {
        guard !self.menuBarUsageSource(for: provider).isFleet,
              let until = self.quotaWarningFlashUntil[provider.instanceID] else { return false }
        if until > now {
            return true
        }
        self.quotaWarningFlashUntil.removeValue(forKey: provider.instanceID)
        self.quotaWarningFlashTasks.removeValue(forKey: provider.instanceID)?.cancel()
        return false
    }

    func startQuotaWarningFlash(provider: UsageProvider, postedAt: Date = Date()) {
        let until = postedAt.addingTimeInterval(Self.quotaWarningFlashDuration)
        self.quotaWarningFlashUntil[provider.instanceID] = until
        self.quotaWarningFlashTasks[provider.instanceID]?.cancel()
        self.updateIcons()
        self.applyQuotaWarningIconDuringMergedMenuTrackingIfNeeded()
        self.quotaWarningFlashTasks[provider.instanceID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.quotaWarningFlashDuration))
            await MainActor.run { [weak self] in
                self?.clearExpiredQuotaWarningFlash(provider: provider)
            }
        }
    }

    func clearExpiredQuotaWarningFlash(provider: UsageProvider, now: Date = Date()) {
        guard let currentUntil = self.quotaWarningFlashUntil[provider.instanceID],
              currentUntil <= now
        else {
            return
        }
        self.quotaWarningFlashUntil.removeValue(forKey: provider.instanceID)
        self.quotaWarningFlashTasks.removeValue(forKey: provider.instanceID)
        self.updateIcons()
        self.applyQuotaWarningIconDuringMergedMenuTrackingIfNeeded()
    }

    private func applyQuotaWarningIconDuringMergedMenuTrackingIfNeeded() {
        guard self.shouldMergeIcons,
              self.isMergedMenuOpen
        else {
            return
        }
        let phase: Double? = self.animationDriver == nil ? nil : self.animationPhase
        self.applyIcon(phase: phase, bypassMergedMenuTrackingDeferral: true)
    }

    static func quotaWarningFlashImage(base: NSImage) -> NSImage {
        let image = NSImage(size: base.size)
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: base.size)
        NSColor.systemRed.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
        base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        NSColor.systemRed.withAlphaComponent(0.28).setFill()
        NSBezierPath(rect: rect).fill()
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    var shouldUseHighContrastStatusItemContent: Bool {
        self.settings.menuBarHighContrastOnInactiveDisplays
            && self.settings.menuBarIconStyle == .iconAndPercent
    }

    static func prepareButtonForImageOnlyCacheHit(
        _ button: NSButton,
        highContrast: Bool,
        isDebugApp: Bool) -> Bool
    {
        if highContrast {
            guard button.image == nil,
                  button.imagePosition == .noImage,
                  button.attributedTitle.length > 0
            else { return false }
            return button.attributedTitle.attribute(
                .attachment,
                at: 0,
                effectiveRange: nil) is NSTextAttachment
        }

        guard button.image != nil else { return false }

        self.setImageButtonTitle(self.buttonTitle(nil, hasImage: true, isDebugApp: isDebugApp), for: button)
        return true
    }

    private static func setImageButtonTitle(_ value: String, for button: NSButton) {
        if button.title != value {
            button.title = value
        }
        let position: NSControl.ImagePosition = value.isEmpty ? .imageOnly : .imageLeft
        if button.imagePosition != position {
            button.imagePosition = position
        }
    }

    /// Preserve legacy labels, pace, credits and reset substitutions. Only style values emitted as quotas.
    private func applyQuotaColors(_ quotas: [(String, RateWindow)], provider: UsageProvider, button: NSButton) {
        guard !self.shouldUseHighContrastStatusItemContent else { return }
        let original = button.attributedTitle
        let title = NSMutableAttributedString(attributedString: original)
        title.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: title.length))
        defer {
            if !original.isEqual(to: title) { button.attributedTitle = title }
        }
        guard self.settings.menuBarColorByQuota, !quotas.isEmpty else { return }
        let options = self.menuBarLayoutRenderOptions(forInstanceID: provider.instanceID, button: button, now: Date())
        var start = 0
        for (text, window) in quotas {
            let range = (title.string as NSString).range(
                of: text, range: NSRange(location: start, length: title.length - start))
            guard range.location != NSNotFound else { continue }
            title.replaceCharacters(in: range, with: MenuBarLayoutRenderer.percentageText(
                text,
                window: MenuBarLayoutRenderWindow(window),
                attributes: title.attributes(at: range.location, effectiveRange: nil),
                options: options))
            start = NSMaxRange(range)
        }
    }

    private func setButtonContent(image: NSImage, title: String?, tint: NSColor?, for button: NSStatusBarButton) {
        if let label = self.menuBarLayoutRenderer.pluginSummary.lastAccessibilityLabel,
           button.accessibilityTitle() == label
        {
            button.setAccessibilityTitle(nil)
        }
        let image = tint.map { MenuBarLayoutRenderer.attachmentImage(image, tint: $0, isMonochrome: false) } ?? image
        let isDebugApp = Self.isDebugApp(bundleIdentifier: Bundle.main.bundleIdentifier)
        let value = Self.buttonTitle(
            title,
            hasImage: true,
            isDebugApp: isDebugApp)

        if self.shouldUseHighContrastStatusItemContent {
            button.image = nil
            button.imagePosition = .noImage
            button.attributedTitle = Self.highContrastButtonTitle(image: image, title: value)
            return
        }

        if button.image !== image {
            button.image = image
        }
        Self.setImageButtonTitle(value, for: button)
    }

    static func highContrastButtonTitle(image: NSImage, title: String) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(
            x: 0,
            y: ((font.capHeight - image.size.height) / 2).rounded(),
            width: image.size.width,
            height: image.size.height)

        let value = NSMutableAttributedString(attachment: attachment)
        if !title.isEmpty {
            value.append(NSAttributedString(
                string: title,
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.labelColor,
                ]))
        }
        return value
    }

    nonisolated static func buttonTitle(_ title: String?, hasImage: Bool, isDebugApp: Bool = false) -> String {
        var parts: [String] = []
        if let title, !title.isEmpty {
            parts.append(title)
        }
        if isDebugApp {
            parts.append("D")
        }
        let value = parts.joined(separator: " ")
        return hasImage && !value.isEmpty ? " \(value)" : value
    }

    func menuBarDisplayText(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        now: Date = .init(),
        onQuota: ((String, RateWindow) -> Void)? = nil) -> String?
    {
        let mode = self.settings.menuBarDisplayMode
        let preference = self.settings.menuBarMetricPreference(for: provider, snapshot: snapshot)
        // Provider-specific by design: legacy preferences select balance text before quota and display modes.
        let usesBalance = switch provider {
        case .openrouter: preference == .automatic
        case .mimo: snapshot?.primary == nil || preference == .secondary
        case .opencodego, .devpass: snapshot?.primary == nil && snapshot?.secondary == nil
        case .mistral: self.menuBarMetricWindow(for: provider, snapshot: snapshot, now: now) == nil
        default: !ProviderDescriptorRegistry.descriptor(for: provider).presentation.menuBarBalanceUsesPrepaidCost
        }
        if usesBalance, let balance = MenuBarLayoutBalanceResolver.legacyBalance(
            provider: provider,
            snapshot: snapshot,
            showsOptionalCredits: self.settings.showOptionalCreditsAndExtraUsage)
        {
            return balance
        }
        if provider == .kiro {
            return self.kiroMenuBarText(provider: provider, snapshot: snapshot, now: now, onQuota: onQuota)
        }
        if mode != .resetTime,
           preference == .extraUsage,
           provider != .cursor || mode == .pace,
           let spend = Self.extraUsageSpendDisplayText(snapshot: snapshot)
        {
            return spend
        }

        let percentWindow = self.menuBarMetricWindow(for: provider, snapshot: snapshot, now: now)
        let isFleet = self.menuBarUsageSource(for: provider).isFleet
        let codexProjection = isFleet ? nil : self.store.codexConsumerProjectionIfNeeded(
            for: provider,
            surface: .menuBar,
            snapshotOverride: snapshot,
            now: now)

        // The combined "Session + Weekly" metric (Codex and Claude) shows both lanes in percent mode
        // ("5h 12% · W 45%") and, in pace/both modes, pairs the session usage with the weekly pace.
        let combinedLanes = self.combinedSessionWeeklyLanes(
            for: provider, snapshot: snapshot, projection: codexProjection)

        let pace: UsagePace?
        switch mode {
        case .percent:
            pace = nil
        case .pace, .both:
            let paceWindow = self.menuBarPaceWindow(
                for: provider,
                snapshot: snapshot,
                projection: codexProjection,
                combinedLanes: combinedLanes,
                percentWindow: percentWindow)
            pace = isFleet ? nil : paceWindow.flatMap { window in
                self.store.weeklyPace(
                    provider: provider,
                    window: window,
                    dataConfidence: snapshot?.dataConfidence ?? .unknown,
                    now: now)
            }
        case .resetTime:
            return MenuBarDisplayText.displayText(
                mode: mode,
                percentWindow: percentWindow,
                showUsed: self.settings.usageBarsShowUsed,
                estimated: snapshot?.dataConfidence == .estimated,
                resetTimeDisplayStyle: self.settings.resetTimeDisplayStyle,
                now: now,
                onQuota: onQuota)
        }
        if mode == .percent,
           !self.settings.usageBarsShowUsed,
           codexProjection?.menuBarFallback == .creditsBalance,
           let creditsRemaining = codexProjection?.credits?.remaining,
           creditsRemaining > 0
        {
            return
                UsageFormatter
                    .creditsString(from: creditsRemaining)
                    .replacingOccurrences(of: " left", with: "")
        }
        if let combinedLanes, mode == .percent, let combinedText = MenuBarDisplayText.combinedSessionWeeklyPercentText(
            sessionWindow: combinedLanes.session,
            weeklyWindow: combinedLanes.weekly,
            showUsed: self.settings.usageBarsShowUsed,
            resetTimeDisplayStyle: self.settings.resetTimeDisplayStyle,
            showsResetTimeWhenExhausted: self.settings.menuBarShowsResetTimeWhenExhausted,
            now: now,
            onQuota: onQuota)
        {
            return combinedText
        }

        let displayPercentWindow: RateWindow? = if let combinedLanes {
            Self.combinedDisplayPercentWindow(lanes: combinedLanes, fallback: percentWindow)
        } else {
            percentWindow
        }
        return MenuBarDisplayText.displayText(
            mode: mode,
            percentWindow: displayPercentWindow,
            pace: pace,
            paceReservePositive: self.settings.menuBarPaceReservePositive,
            showUsed: self.settings.usageBarsShowUsed,
            estimated: snapshot?.dataConfidence == .estimated,
            resetTimeDisplayStyle: self.settings.resetTimeDisplayStyle,
            showsResetTimeWhenExhausted: self.settings.menuBarShowsResetTimeWhenExhausted,
            now: now,
            onQuota: onQuota)
    }

    nonisolated static func menuBarLayoutAutomaticText(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        automatic: MenuBarLayoutRenderWindow?,
        showsOptionalCredits: Bool = true) -> String?
    {
        // Provider-specific by design: DeepInfra's real billing window has no balance detail.
        let balanceOnly = provider == .deepseek
            || (provider == .deepinfra && automatic?.resetDescription != nil && automatic?.resetsAt == nil)
        guard automatic == nil || balanceOnly else { return nil }
        return MenuBarLayoutBalanceResolver.balance(
            provider: provider,
            snapshot: snapshot,
            showsOptionalCredits: showsOptionalCredits)
    }

    nonisolated static func extraUsageSpendDisplayText(snapshot: UsageSnapshot?) -> String? {
        guard let cost = snapshot?.providerCost,
              cost.limit > 0,
              cost.used >= 0,
              // Codex extra usage is denominated in credits, not money: currency formatting would emit
              // the bare amount ("2000.6633599996567") instead of a spend value, so it keeps the percent text.
              cost.isMonetary
        else {
            return nil
        }
        return UsageFormatter.currencyString(cost.used, currencyCode: cost.currencyCode)
    }

    private func kiroMenuBarText(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        now: Date,
        onQuota: ((String, RateWindow) -> Void)?) -> String?
    {
        let mode = self.settings.menuBarDisplayMode
        let text = Self.kiroDisplayText(
            snapshot: snapshot,
            mode: self.settings.kiroMenuBarDisplayMode,
            showUsed: self.settings.usageBarsShowUsed)
        guard let text else { return nil }
        let pace = !self.menuBarUsageSource(for: provider).isFleet && (mode == .pace || mode == .both)
            ? self.store.menuBarLayoutPaceText(
                provider: provider,
                window: snapshot?.primary,
                dataConfidence: snapshot?.dataConfidence ?? .unknown,
                now: now) : nil
        if mode == .pace, let pace { return pace }
        if let onQuota, let window = snapshot?.primary,
           let percent = MenuBarDisplayText.percentText(
               window: window,
               showUsed: self.settings.kiroMenuBarDisplayMode != .percentLeft && self.settings.usageBarsShowUsed),
           text == percent || text.hasSuffix(" · \(percent)")
        {
            onQuota(percent, window)
        }
        return pace.map { "\(text) · \($0)" } ?? text
    }

    nonisolated static func kiroDisplayText(
        snapshot: UsageSnapshot?,
        mode: KiroMenuBarDisplayMode,
        showUsed: Bool)
        -> String?
    {
        guard mode != .hidden, let snapshot else { return nil }
        let percentText = MenuBarDisplayText.percentText(
            window: snapshot.primary,
            showUsed: showUsed)
        let creditsLeft = snapshot.detailRow(label: "Credits left")?.value
        let creditsTotal = snapshot.detailRow(label: "Credits total")?.value

        switch mode {
        case .automatic, .creditsLeft:
            return creditsTotal == "0" ? percentText : creditsLeft ?? percentText
        case .hidden:
            return nil
        case .percentLeft:
            return MenuBarDisplayText.percentText(window: snapshot.primary, showUsed: false)
        case .creditsAndPercent:
            guard creditsTotal != "0" else { return percentText }
            guard let percentText else { return creditsLeft }
            return creditsLeft.map { "\($0) · \(percentText)" } ?? percentText
        case .usedAndTotal:
            guard creditsTotal != "0" else { return percentText }
            let creditsUsed = snapshot.detailRow(label: "Credits used")?.value
            let usedTotal = [creditsUsed, creditsTotal].compactMap(\.self).joined(separator: " / ")
            return usedTotal.isEmpty ? percentText : usedTotal
        case .overageCreditsWhenExhausted, .overageCostWhenExhausted, .overageCreditsAndCostWhenExhausted:
            break
        }

        guard creditsTotal != "0" else { return percentText }
        let fallback = creditsLeft ?? percentText
        guard creditsLeft == "0",
              snapshot.detailRow(label: "Overages")?.value
                  .trimmingCharacters(in: .whitespacesAndNewlines)
                  .lowercased()
                  .hasPrefix("enabled") == true
        else {
            return fallback
        }

        let credits = snapshot.detailRow(label: "Overage usage").map { row in
            let suffix = " credits"
            return row.value.hasSuffix(suffix)
                ? L("%@ over", String(row.value.dropLast(suffix.count))) : row.value
        }
        let cost = snapshot.detailRow(label: "Overage cost").map { L("%@ over", $0.value) }

        if mode == .overageCostWhenExhausted {
            return cost ?? credits ?? fallback
        }
        if mode == .overageCreditsAndCostWhenExhausted, let credits, let cost {
            let creditsValue = credits.replacingOccurrences(of: " over", with: "")
            let costValue = cost.replacingOccurrences(of: " over", with: "")
            return "\(creditsValue) · \(costValue)"
        }
        return credits ?? cost ?? fallback
    }

    /// Resolves the session (5h) and weekly (7d) lanes for the combined "Session + Weekly" menu-bar
    /// metric, or nil when that metric is not active for `provider`. Codex resolves its lanes through the
    /// consumer projection; Claude has none, so it classifies by window cadence — a 7-day window the OAuth
    /// mapper parked in `primary` (the five_hour fallback) must not be mislabeled as a 5-hour session lane.
    private func combinedSessionWeeklyLanes(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        projection: CodexConsumerProjection?) -> (session: RateWindow?, weekly: RateWindow?)?
    {
        // Provider-specific by design: only Codex and Claude expose the combined session-and-weekly menu metric.
        guard provider == .codex || provider == .claude,
              self.settings.menuBarMetricPreference(for: provider, snapshot: snapshot) == .primaryAndSecondary
        else { return nil }
        // A Claude account that only exposes an enterprise/extra-usage spend limit has no real
        // session/weekly lanes; defer to the resolver's spend-limit routing instead of rendering an
        // empty or 0% placeholder lane under the combined metric.
        if provider == .claude,
           let snapshot,
           MenuBarMetricWindowResolver.claudeSpendLimitWindow(snapshot: snapshot) != nil
        {
            return nil
        }
        let session = Self.combinedSessionLane(snapshot: snapshot, projection: projection)
        let weekly: RateWindow? = if let projection {
            projection.menuBarSelectableRateWindow(for: .weekly)
        } else {
            Self.rateWindow(in: snapshot, matchingCadenceMinutes: Self.weeklyWindowMinutes)
        }
        return (session, weekly)
    }

    /// Reset dates for every lane whose menu-bar text is currently rendered as a reset time, so the
    /// countdown scheduler can refresh each of them. Reset-time mode drives a single window. The smart
    /// "reset time when exhausted" option can surface BOTH combined session/weekly lanes in percent mode,
    /// while pace/both render the one lane chosen by `combinedDisplayPercentWindow` — mirror that presentation
    /// here rather than scheduling whichever lane happened to drive the icon.
    func menuBarDisplayedResetDates(for provider: UsageProvider, now: Date) -> [Date] {
        let source = self.menuBarUsageSource(for: provider)
        let snapshot = source.snapshot
        let layoutResolution = self.renderedMenuBarLayoutResolution(for: provider)
        if !layoutResolution.usesLegacyRendering,
           self.settings.menuBarIconStyle == .iconAndPercent
        {
            return self.menuBarLayoutResetDates(for: provider, now: now)
        }
        let mode = self.settings.menuBarDisplayMode

        let projection = source.isFleet
            ? nil : self.store.codexConsumerProjectionIfNeeded(
                for: provider,
                surface: .menuBar,
                snapshotOverride: snapshot,
                now: now)
        if let lanes = self.combinedSessionWeeklyLanes(
            for: provider, snapshot: snapshot, projection: projection),
            lanes.session != nil || lanes.weekly != nil
        {
            switch mode {
            case .percent:
                // Percent renders both lanes independently, so schedule every exhausted reset.
                return [lanes.session, lanes.weekly]
                    .compactMap(\.self)
                    .filter { $0.remainingPercent <= 0 }
                    .compactMap(\.resetsAt)
            case .pace, .both:
                // Pace/both render one usage lane alongside the weekly pace. Use that exact lane rather
                // than `menuBarMetricWindow`, whose tie-breaking can select the other exhausted window.
                let window = Self.combinedDisplayPercentWindow(
                    lanes: lanes,
                    fallback: self.menuBarMetricWindow(for: provider, snapshot: snapshot, now: now))
                guard let window, window.remainingPercent <= 0 else { return [] }
                return window.resetsAt.map { [$0] } ?? []
            case .resetTime:
                break
            }
        }

        guard let window = self.menuBarMetricWindow(for: provider, snapshot: snapshot, now: now)
        else { return [] }
        // Outside reset-time mode the reset text is only visible once the quota is exhausted.
        if mode != .resetTime, window.remainingPercent > 0 {
            return []
        }
        return window.resetsAt.map { [$0] } ?? []
    }

    /// The combined metric's session (5h) lane. Codex resolves it through the consumer projection; other
    /// providers classify by window cadence. A 5-hour lane the provider only synthesized to stand in for an
    /// absent session — Claude web's null `five_hour` placeholder, flagged at the boundary — is dropped so a
    /// weekly-only account falls back to its weekly lane instead of rendering a phantom `5h 0%`/`5h 100%`
    /// session. A genuine session (even one freshly reset to 0%) is not flagged, so it is kept.
    private static func combinedSessionLane(
        snapshot: UsageSnapshot?,
        projection: CodexConsumerProjection?) -> RateWindow?
    {
        if let projection {
            return projection.menuBarSelectableRateWindow(for: .session)
        }
        let session = Self.rateWindow(in: snapshot, matchingCadenceMinutes: Self.sessionWindowMinutes)
        return session?.isSyntheticPlaceholder == true ? nil : session
    }

    /// The window the weekly pace is computed on in pace/both modes. Codex paces on its projected weekly
    /// lane; the combined Session + Weekly metric paces on the weekly lane too (matching Codex); Abacus
    /// has no secondary window so it paces on the primary monthly credits; everything else paces on the
    /// selected percent window.
    private func menuBarPaceWindow(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        projection: CodexConsumerProjection?,
        combinedLanes: (session: RateWindow?, weekly: RateWindow?)?,
        percentWindow: RateWindow?) -> RateWindow?
    {
        if let projection {
            return projection.menuBarSelectableRateWindow(for: .weekly)
        }
        // Provider-specific by design: Abacus publishes its weekly semantic window in the primary lane.
        if provider == .abacus {
            return snapshot?.primary
        }
        if let combinedLanes {
            return combinedLanes.weekly
        }
        return percentWindow
    }

    /// The usage window shown for the combined metric in pace/both modes. It pairs the SESSION usage with
    /// the weekly pace, so the usage component normally comes from the session lane — not the
    /// most-constrained lane that drives the icon/bar. Two exceptions: fall back to the weekly lane when no
    /// session lane exists (the five_hour OAuth fallback or Claude web's filtered null-session
    /// placeholder), and surface the weekly lane when it is exhausted
    /// — it is then the binding cap with no pace to show, and a roomy session number would hide it.
    private static func combinedDisplayPercentWindow(
        lanes: (session: RateWindow?, weekly: RateWindow?),
        fallback: RateWindow?) -> RateWindow?
    {
        if let weekly = lanes.weekly, weekly.remainingPercent <= 0 {
            return weekly
        }
        return lanes.session ?? lanes.weekly ?? fallback
    }

    private static let sessionWindowMinutes = 5 * 60
    private static let weeklyWindowMinutes = 7 * 24 * 60

    /// Returns the first session/weekly snapshot lane whose window cadence matches `minutes`.
    /// Used by the combined Session + Weekly metric for providers without a Codex consumer
    /// projection so a fallback weekly window parked in `primary` is not mislabeled as a session lane.
    private static func rateWindow(in snapshot: UsageSnapshot?, matchingCadenceMinutes minutes: Int) -> RateWindow? {
        [snapshot?.primary, snapshot?.secondary]
            .compactMap(\.self)
            .first { $0.windowMinutes == minutes }
    }

    func primaryProviderForUnifiedIcon() -> ProviderInstanceID {
        let fallback = self.defaultProviderForUnifiedIcon()
        return UnifiedIconContext(
            source: self.settings.unifiedIconSource,
            focusedProvider: self.frontmostProviderMonitor?.currentProvider,
            isMergedMenuOpen: self.isMergedMenuOpen,
            isStacked: self.stackedMergeIconProvidersIfActive() != nil)
            .resolve(
                fallback: fallback,
                mergeIcons: self.shouldMergeIcons,
                enabledProviders: Set(self.store.enabledFirstPartyProvidersForDisplay()))
    }

    private func defaultProviderForUnifiedIcon() -> ProviderInstanceID {
        let active = self.store.enabledFirstPartyProvidersForDisplay()
        let overview = self.visibleOverviewProviderIDs(enabledProviders: active)
        let allowsPlugins = self.shouldMergeIcons && self.settings.unifiedIconSource == .currentSelection
        let localEnabled = Set(self.store.enabledProviders())
        let enabled = self.store.enabledProvidersForDisplay().filter { instanceID in
            if let provider = instanceID.firstPartyProvider { return self.isEnabled(provider) }
            return allowsPlugins && localEnabled.contains(instanceID)
        }
        if self.settings.unifiedIconSource == .highestUsage, self.shouldMergeIcons {
            let candidates = overview.compactMap(\.firstPartyProvider)
            if let highest = self.store.providerWithHighestUsage(
                candidateProviders: candidates,
                usageSource: self.menuBarUsageSource)
            {
                return highest.provider.instanceID
            }
            // Keep the Overview subset authoritative while its quotas are unavailable or exhausted.
            if let fallback = candidates.first(where: self.isEnabled) {
                return fallback.instanceID
            }
        }
        if self.shouldMergeIcons, self.settings.mergedMenuLastSelectedWasOverview,
           let provider = overview.first(where: enabled.contains)
        {
            return provider
        }
        if let selected = UnifiedIconContext.currentSelectionProvider(
            selected: self.shouldMergeIcons ? self.selectedMenuProvider : nil, enabled: Set(enabled))
        {
            return selected
        }
        // Provider-specific by design: Codex remains the placeholder when no provider is available.
        return enabled.first(where: {
            self.store.menuBarSnapshot(for: $0) != nil
                || $0.firstPartyProvider.map { self.menuBarUsageSource(for: $0).isFleet } == true
        }) ?? enabled.first ?? .codex
    }

    @objc func handleDebugBlinkNotification() {
        #if DEBUG
        guard !self.isReleasedForTesting else { return }
        #endif
        self.forceBlinkNow()
    }

    private func forceBlinkNow() {
        let providers = self.blinkingProviders()
        guard !providers.isEmpty else { return }
        let now = self.blinkNow()
        self.blinkForceUntil = now.addingTimeInterval(0.6)
        self.seedBlinkStatesIfNeeded()

        for provider in providers {
            guard var state = self.blinkStates[provider.instanceID] else { continue }
            state.blinkStart = now
            state.pendingSecondStart = nil
            state.effect = self.randomEffect(for: provider)
            state.nextBlink = now.addingTimeInterval(BlinkState.randomDelay())
            self.blinkStates[provider.instanceID] = state
            self.assignMotion(amount: 0, for: provider, effect: state.effect)
        }

        // If the blink task is currently in a long idle sleep, restart it so this forced blink
        // keeps animating on the active frame cadence immediately.
        self.blinkTask?.cancel()
        self.blinkTask = nil
        self.updateBlinkingState()
        self.tickBlink(now: now)
    }

    func shouldAnimate(provider: UsageProvider) -> Bool {
        guard !self.menuBarUsageSource(for: provider).isFleet else { return false }
        if self.store.debugForceAnimation {
            return true
        }

        // The only visible disabled provider is the empty-install placeholder (#269, #139).
        guard self.store.isEnabled(provider), !self.store.hasSatisfiedUsageFetch(for: provider) else { return false }
        // Provider-specific by design: Warp animates while its first remote refresh is still in flight.
        if provider == .warp, self.store.refreshingProviders.contains(provider.instanceID) {
            return true
        }
        return !self.store.isStale(provider: provider)
    }

    func updateAnimationState() {
        let needsAnimation = self.needsMenuBarIconAnimation()
        if self.animationStartedAt == .distantPast {
            let stillLoading = UsageProvider.allCases
                .contains { self.isEnabled($0) && self.shouldAnimate(provider: $0) }
            if !stillLoading {
                self.animationStartedAt = nil
            }
            if !needsAnimation {
                self.stopLoadingAnimation()
            }
            return
        }
        if !needsAnimation {
            self.animationStartedAt = nil
            self.stopLoadingAnimation()
            return
        }
        if self.animationDriver == nil {
            if let forced = self.settings.debugLoadingPattern {
                self.animationPattern = forced
            }
            self.animationPhase = 0
            self.animationStartedAt = Date()
            let driver = DisplayLinkDriver(onTick: { [weak self] in
                self?.updateAnimationFrame()
            })
            self.animationDriver = driver
            driver.start(fps: Self.loadingAnimationFPS)
        } else if let forced = self.settings.debugLoadingPattern,
                  forced != self.animationPattern
        {
            self.animationPattern = forced
            self.animationPhase = 0
        }
    }

    private func stopLoadingAnimation() {
        guard let driver = self.animationDriver else { return }
        driver.stop()
        self.animationDriver = nil
        self.animationPhase = 0
        self.applyAnimationFrame(phase: nil)
    }

    private func updateAnimationFrame() {
        #if DEBUG
        guard !self.isReleasedForTesting else { return }
        #endif
        if Self.loadingAnimationHasExceededContinuousCap(startedAt: self.animationStartedAt, now: Date()) {
            self.animationStartedAt = .distantPast
            self.stopLoadingAnimation()
            return
        }
        self.animationPhase += Self.loadingAnimationPhaseIncrement
        self.applyAnimationFrame(phase: self.animationPhase)
    }

    nonisolated static func loadingAnimationHasExceededContinuousCap(
        startedAt: Date?,
        now: Date) -> Bool
    {
        guard let startedAt, startedAt != .distantPast else { return false }
        return now.timeIntervalSince(startedAt) > Self.loadingAnimationMaxContinuousDuration
    }

    private func advanceAnimationPattern() {
        let patterns = LoadingPattern.allCases
        guard let index = patterns.firstIndex(of: self.animationPattern) else { return }
        self.animationPattern = patterns[(index + 1) % patterns.count]
    }

    @objc func handleDebugReplayNotification(_ notification: Notification) {
        #if DEBUG
        guard !self.isReleasedForTesting else { return }
        #endif
        if let raw = notification.userInfo?["pattern"] as? String,
           let selected = LoadingPattern(rawValue: raw)
        {
            self.animationPattern = selected
        } else if let forced = self.settings.debugLoadingPattern {
            self.animationPattern = forced
        } else {
            self.advanceAnimationPattern()
        }
        self.animationPhase = 0
        self.updateAnimationState()
    }
}
