import AppKit
import CodexBarCore
import SwiftUI
import Testing
import WidgetKit
@testable import CodexBar
@testable import CodexBarWidget

@MainActor
@Suite(.serialized)
struct AntigravityMenuBarVisualParityTests {
    @Test
    func `branding colors use audited hex palette with accessible burn down contrast`() {
        let branding = AntigravityProviderDescriptor.descriptor.branding
        #expect(branding.color == ProviderColor(hex: 0x60BA7E))
        #expect(branding.widgetColor == ProviderColor(hex: 0x60BA7E))
        #expect(branding.burnDownWidgetColor == ProviderColor(hex: 0x269253))

        let whiteContrast = Self.wcagContrastRatio(branding.burnDownWidgetColor, ProviderColor(hex: 0xFFFFFF))
        let darkCardContrast = Self.wcagContrastRatio(branding.burnDownWidgetColor, ProviderColor(hex: 0x222222))
        #expect(whiteContrast >= 3.0)
        #expect(darkCardContrast >= 3.0)
    }

    @Test
    func `icon decorations isolate standalone antigravity critter and respect hide critters`() throws {
        let decorations = AntigravityProviderDescriptor.descriptor.presentation.iconDecorations
        #expect(decorations == [.antigravity])
        #expect(!decorations.contains(.gemini))

        let antigravityIcon = IconRenderer.makeIcon(
            primaryRemaining: 65,
            weeklyRemaining: 45,
            creditsRemaining: nil,
            stale: false,
            style: .antigravity,
            hideCritters: false)
        let geminiIcon = IconRenderer.makeIcon(
            primaryRemaining: 65,
            weeklyRemaining: 45,
            creditsRemaining: nil,
            stale: false,
            style: .gemini,
            hideCritters: false)
        let antigravityPlain = IconRenderer.makeIcon(
            primaryRemaining: 65,
            weeklyRemaining: 45,
            creditsRemaining: nil,
            stale: false,
            style: .antigravity,
            hideCritters: true)
        let cursorPlain = IconRenderer.makeIcon(
            primaryRemaining: 65,
            weeklyRemaining: 45,
            creditsRemaining: nil,
            stale: false,
            style: .cursor,
            hideCritters: true)
        let antigravityBlinking = IconRenderer.makeIcon(
            primaryRemaining: 65,
            weeklyRemaining: 45,
            creditsRemaining: nil,
            stale: false,
            style: .antigravity,
            blink: 0.85,
            hideCritters: false)

        let agPixels = try #require(antigravityIcon.tiffRepresentation)
        let gemPixels = try #require(geminiIcon.tiffRepresentation)
        let agPlainPixels = try #require(antigravityPlain.tiffRepresentation)
        let cursorPlainPixels = try #require(cursorPlain.tiffRepresentation)
        let agBlinkPixels = try #require(antigravityBlinking.tiffRepresentation)

        #expect(agPixels != gemPixels)
        #expect(agPixels != agPlainPixels)
        #expect(agPlainPixels == cursorPlainPixels)
        #expect(agPixels != agBlinkPixels)
    }

    @Test
    func `antigravity critter pixels stay inside 36x36 bounds and clear badge region`() throws {
        let cases: [(primary: Double?, weekly: Double?, blink: CGFloat)] = [
            (65, 45, 0),
            (65, nil, 0),
            (65, 45, 0.5),
            (100, 100, 0),
        ]

        for item in cases {
            let critter = IconRenderer.makeIcon(
                primaryRemaining: item.primary,
                weeklyRemaining: item.weekly,
                creditsRemaining: nil,
                stale: false,
                style: .antigravity,
                blink: item.blink,
                statusIndicator: .none,
                hideCritters: false)
            let plain = IconRenderer.makeIcon(
                primaryRemaining: item.primary,
                weeklyRemaining: item.weekly,
                creditsRemaining: nil,
                stale: false,
                style: .antigravity,
                blink: item.blink,
                statusIndicator: .none,
                hideCritters: true)

            let critterBitmap = try Self.bitmap36(from: critter)
            let plainBitmap = try Self.bitmap36(from: plain)
            #expect(critterBitmap.pixelsWide == 36)
            #expect(critterBitmap.pixelsHigh == 36)

            var litBounds = (minX: Int.max, maxX: Int.min, minY: Int.max, maxY: Int.min)
            var decorationMinAppKitY = Int.max
            var decorationInBadgeRegion = 0
            for row in 0..<36 {
                let appKitY = 35 - row
                for col in 0..<36 {
                    let cAlpha = Self.alphaByte(in: critterBitmap, x: col, row: row)
                    let pAlpha = Self.alphaByte(in: plainBitmap, x: col, row: row)
                    if cAlpha > 0 {
                        litBounds.minX = min(litBounds.minX, col)
                        litBounds.maxX = max(litBounds.maxX, col)
                        litBounds.minY = min(litBounds.minY, appKitY)
                        litBounds.maxY = max(litBounds.maxY, appKitY)
                    }
                    if cAlpha != pAlpha {
                        decorationMinAppKitY = min(decorationMinAppKitY, appKitY)
                        if col >= 22, appKitY < 19 {
                            decorationInBadgeRegion += 1
                        }
                    }
                }
            }

            #expect(litBounds.minX >= 0 && litBounds.maxX < 36)
            #expect(litBounds.minY >= 0 && litBounds.maxY < 36)
            #expect(decorationMinAppKitY >= 19)
            #expect(decorationInBadgeRegion == 0)
        }
    }

    @Test
    func `menu bar layout renders antigravity combined session and weekly lanes`() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let (store, settings) = Self.makeAntigravityStore(
            suiteName: "AntigravityMenuBarVisualParityTests-layout",
            now: now)
        let layout = MenuBarLayout(lines: [[
            .icon, .percent(window: .session), .separatorDot, .percent(window: .weekly),
        ]])
        settings.setMenuBarLayout(layout, for: .antigravity)
        #expect(settings.menuBarLayout(for: .antigravity) == layout)

        let quotaSummarySnapshot = Self.quotaSummarySnapshot(
            now: now,
            gemini5hUsed: 27,
            geminiWeeklyUsed: 18,
            thirdParty5hUsed: 12,
            thirdPartyWeeklyUsed: 36)
        let icon = IconRenderer.makeIcon(
            primaryRemaining: 73,
            weeklyRemaining: 64,
            creditsRemaining: nil,
            stale: false,
            style: .antigravity)
        let data = store.menuBarLayoutRenderData(
            provider: .antigravity,
            snapshot: quotaSummarySnapshot,
            iconKey: "antigravity",
            accountLabel: nil,
            costs: MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil),
            includeLocalDerivedData: false,
            now: now)
        #expect(data.session?.usedPercent == 27)
        #expect(data.weekly?.usedPercent == 36)

        let renderer = MenuBarLayoutRenderer()
        let usedRendered = renderer.render(
            layout: settings.menuBarLayout(for: .antigravity),
            data: data,
            icon: icon,
            options: MenuBarLayoutRenderOptions(
                size: .regular,
                highContrast: false,
                showUsed: true,
                conditionals: [],
                appearanceName: NSAppearance.Name.aqua.rawValue,
                isDebugApp: false,
                now: now))
        #expect(usedRendered.leadingIcon != nil)
        #expect(usedRendered.attributedTitle.string
            .trimmingCharacters(in: .whitespaces) == "5h 27%\u{2009}·\u{2009}W 36%")

        let remainingRendered = renderer.render(
            layout: settings.menuBarLayout(for: .antigravity),
            data: data,
            icon: icon,
            options: MenuBarLayoutRenderOptions(
                size: .regular,
                highContrast: false,
                showUsed: false,
                conditionals: [],
                appearanceName: NSAppearance.Name.darkAqua.rawValue,
                isDebugApp: false,
                now: now))
        #expect(remainingRendered.leadingIcon != nil)
        #expect(
            remainingRendered.attributedTitle.string.trimmingCharacters(in: .whitespaces)
                == "5h 73%\u{2009}·\u{2009}W 64%")

        // Partial weekly-only quota summary leaves session unavailable while rendering weekly lane.
        let weeklyOnly = UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-weekly",
                    title: "Claude and GPT models Weekly Limit",
                    window: RateWindow(
                        usedPercent: 42,
                        windowMinutes: 10080,
                        resetsAt: now.addingTimeInterval(86400),
                        resetDescription: nil),
                    usageKnown: true),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))
        let weeklyOnlyData = store.menuBarLayoutRenderData(
            provider: .antigravity,
            snapshot: weeklyOnly,
            iconKey: "antigravity",
            accountLabel: nil,
            costs: MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil),
            includeLocalDerivedData: false,
            now: now)
        let weeklyOnlyRendered = renderer.render(
            layout: settings.menuBarLayout(for: .antigravity),
            data: weeklyOnlyData,
            icon: icon,
            options: MenuBarLayoutRenderOptions(
                size: .regular,
                highContrast: false,
                showUsed: true,
                conditionals: [],
                appearanceName: NSAppearance.Name.aqua.rawValue,
                isDebugApp: false,
                now: now))
        #expect(weeklyOnlyRendered.attributedTitle.string
            .trimmingCharacters(in: .whitespaces) == "S \u{2013}\u{2009}·\u{2009}W 42%")
    }

    @Test
    func `menu card antigravity metrics populate warning and workday markers and leave unavailable empty`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])
        let thresholds: [QuotaWarningWindow: [Int]] = [.session: [60], .weekly: [75]]

        // 1. Quota summary extra windows (300m + 10080m, plus an unknown usage row).
        let quotaSnapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-5h",
                    title: "Gemini Models Five Hour Limit",
                    window: RateWindow(
                        usedPercent: 25,
                        windowMinutes: 300,
                        resetsAt: now.addingTimeInterval(3600),
                        resetDescription: nil),
                    usageKnown: true),
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-weekly",
                    title: "Gemini Models Weekly Limit",
                    window: RateWindow(
                        usedPercent: 45,
                        windowMinutes: 10080,
                        resetsAt: now.addingTimeInterval(86400),
                        resetDescription: nil),
                    usageKnown: true),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-weekly",
                    title: "Claude and GPT models Weekly Limit",
                    window: RateWindow(
                        usedPercent: 0,
                        windowMinutes: 10080,
                        resetsAt: nil,
                        resetDescription: nil),
                    usageKnown: false),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))

        let summaryModel = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: quotaSnapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            quotaWarningThresholds: thresholds,
            workDaysPerWeek: 5,
            workdayTickAppearance: .subtle,
            now: now))

        #expect(summaryModel.metrics.count == 3)
        #expect(summaryModel.metrics[0].warningMarkerPercents == [40])
        #expect(summaryModel.metrics[0].workdayMarkerPercents.isEmpty)
        #expect(summaryModel.metrics[1].warningMarkerPercents == [25])
        #expect(summaryModel.metrics[1].workdayMarkerPercents == [20, 40, 60, 80])
        #expect(summaryModel.metrics[1].workdayTickAppearance == WorkdayTickAppearance.subtle)
        #expect(summaryModel.metrics[2].warningMarkerPercents.isEmpty)
        #expect(summaryModel.metrics[2].workdayMarkerPercents.isEmpty)

        // Workday tick appearance == .hidden suppresses workdayMarkerPercents on weekly rows.
        let hiddenModel = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: quotaSnapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            quotaWarningThresholds: thresholds,
            workDaysPerWeek: 5,
            workdayTickAppearance: .hidden,
            now: now))
        #expect(hiddenModel.metrics[1].warningMarkerPercents == [25])
        #expect(hiddenModel.metrics[1].workdayMarkerPercents.isEmpty)
        #expect(hiddenModel.metrics[1].workdayTickAppearance == WorkdayTickAppearance.hidden)

        // Remaining mode (usageBarsShowUsed == false) keeps thresholds uninverted on quota summary rows.
        let remainingModel = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: quotaSnapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            quotaWarningThresholds: thresholds,
            workDaysPerWeek: 5,
            workdayTickAppearance: .subtle,
            now: now))
        #expect(remainingModel.metrics[0].warningMarkerPercents == [60])
        #expect(remainingModel.metrics[1].warningMarkerPercents == [75])
        #expect(remainingModel.metrics[2].warningMarkerPercents.isEmpty)
    }

    @Test
    func `menu card legacy antigravity metric populates markers and leaves nil window empty`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])
        let thresholds: [QuotaWarningWindow: [Int]] = [.session: [60], .weekly: [75]]

        // Legacy primary/secondary path via antigravityMetric (and window == nil guard).
        let legacySnapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 30,
                windowMinutes: 300,
                resetsAt: now.addingTimeInterval(3600),
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 50,
                windowMinutes: 10080,
                resetsAt: now.addingTimeInterval(86400),
                resetDescription: nil),
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))
        let legacyModel = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: legacySnapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            quotaWarningThresholds: thresholds,
            workDaysPerWeek: 5,
            workdayTickAppearance: .highContrast,
            now: now))
        #expect(legacyModel.metrics.count == 2)
        #expect(legacyModel.metrics[0].warningMarkerPercents == [60])
        #expect(legacyModel.metrics[0].workdayMarkerPercents.isEmpty)
        #expect(legacyModel.metrics[1].warningMarkerPercents == [75])
        #expect(legacyModel.metrics[1].workdayMarkerPercents == [20, 40, 60, 80])
        #expect(legacyModel.metrics[1].workdayTickAppearance == WorkdayTickAppearance.highContrast)

        let nilWindowInput = UsageMenuCardView.Model.Input(
            provider: .antigravity,
            metadata: metadata,
            snapshot: legacySnapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            quotaWarningThresholds: thresholds,
            workDaysPerWeek: 5,
            workdayTickAppearance: .subtle,
            now: now)
        let nilMetric = UsageMenuCardView.Model.antigravityMetric(
            id: "secondary",
            title: "Claude and GPT",
            window: nil,
            input: nilWindowInput,
            percentStyle: .left)
        #expect(nilMetric.warningMarkerPercents.isEmpty)
        #expect(nilMetric.workdayMarkerPercents.isEmpty)

        // Nil-duration legacy family windows (primary = Gemini, secondary = Claude/GPT) are session quotas.
        let nilDurationLegacySnapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 30,
                windowMinutes: nil,
                resetsAt: now.addingTimeInterval(3600),
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 50,
                windowMinutes: nil,
                resetsAt: now.addingTimeInterval(7200),
                resetDescription: nil),
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))
        let nilDurationModel = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: nilDurationLegacySnapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            quotaWarningThresholds: thresholds,
            workDaysPerWeek: 5,
            workdayTickAppearance: .highContrast,
            now: now))
        #expect(nilDurationModel.metrics.count == 2)
        #expect(nilDurationModel.metrics[0].warningMarkerPercents == [60])
        #expect(nilDurationModel.metrics[0].workdayMarkerPercents.isEmpty)
        #expect(nilDurationModel.metrics[1].warningMarkerPercents == [60])
        #expect(nilDurationModel.metrics[1].workdayMarkerPercents.isEmpty)
    }

    @Test
    func `renders light and dark visual proof PNGs when env var is set`() throws {
        guard let outputDir = ProcessInfo.processInfo.environment["CODEXBAR_ANTIGRAVITY_VISUAL_PROOF_DIR"],
              !outputDir.isEmpty
        else { return }
        let directory = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let now = Date()
            let metadata = try #require(ProviderDefaults.metadata[.antigravity])
            let quotaSnapshot = Self.quotaSummarySnapshot(
                now: now,
                gemini5hUsed: 27,
                gemini5hResetsAt: now.addingTimeInterval(3 * 3600),
                geminiWeeklyUsed: 18,
                geminiWeeklyResetsAt: now.addingTimeInterval(5 * 86400),
                thirdParty5hUsed: 12,
                thirdParty5hResetsAt: now.addingTimeInterval(2 * 3600),
                thirdPartyWeeklyUsed: 36,
                thirdPartyWeeklyResetsAt: now.addingTimeInterval(6 * 86400))

            let cardModel = UsageMenuCardView.Model.make(.init(
                provider: .antigravity,
                metadata: metadata,
                snapshot: quotaSnapshot,
                credits: nil,
                creditsError: nil,
                dashboardError: nil,
                tokenSnapshot: nil,
                tokenError: nil,
                account: AccountInfo(email: "demo@example.com", plan: "Pro"),
                isRefreshing: false,
                lastError: nil,
                usageBarsShowUsed: false,
                resetTimeDisplayStyle: .countdown,
                tokenCostUsageEnabled: false,
                showOptionalCreditsAndExtraUsage: false,
                hidePersonalInfo: false,
                quotaWarningThresholds: [.session: [60], .weekly: [75]],
                workDaysPerWeek: 5,
                workdayTickAppearance: .highContrast,
                now: now))

            let widgetSnapshot = WidgetSnapshot(
                entries: [.init(
                    provider: .antigravity,
                    updatedAt: now,
                    primary: RateWindow(
                        usedPercent: 27,
                        windowMinutes: 300,
                        resetsAt: now.addingTimeInterval(3 * 3600),
                        resetDescription: nil),
                    secondary: RateWindow(
                        usedPercent: 18,
                        windowMinutes: 10080,
                        resetsAt: now.addingTimeInterval(5 * 86400),
                        resetDescription: nil),
                    tertiary: nil,
                    creditsRemaining: nil,
                    codeReviewRemainingPercent: nil,
                    tokenUsage: nil,
                    dailyUsage: [])],
                enabledProviders: [.antigravity],
                generatedAt: now)

            let (proofStore, proofSettings) = Self.makeAntigravityStore(
                suiteName: "AntigravityMenuBarVisualParityTests-proof",
                now: now)
            let combinedLayout = MenuBarLayout(lines: [[
                .icon, .percent(window: .session), .separatorDot, .percent(window: .weekly),
            ]])
            proofSettings.setMenuBarLayout(combinedLayout, for: .antigravity)
            let layoutData = proofStore.menuBarLayoutRenderData(
                provider: .antigravity,
                snapshot: quotaSnapshot,
                iconKey: "antigravity",
                accountLabel: nil,
                costs: MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil),
                includeLocalDerivedData: false,
                now: now)
            let renderer = MenuBarLayoutRenderer()
            let proofIcon = IconRenderer.makeIcon(
                primaryRemaining: 73,
                weeklyRemaining: 64,
                creditsRemaining: nil,
                stale: false,
                style: .antigravity,
                hideCritters: false)

            for isDark in [false, true] {
                let renderedTitle = renderer.render(
                    layout: proofSettings.menuBarLayout(for: .antigravity),
                    data: layoutData,
                    icon: proofIcon,
                    options: MenuBarLayoutRenderOptions(
                        size: .regular,
                        highContrast: false,
                        showUsed: true,
                        conditionals: [],
                        appearanceName: (isDark ? NSAppearance.Name.darkAqua : .aqua).rawValue,
                        isDebugApp: false,
                        now: now))
                let combinedPillText = renderedTitle.attributedTitle.string
                    .trimmingCharacters(in: .whitespaces)
                let png = try Self.renderProofSheet(
                    isDark: isDark,
                    combinedPillText: combinedPillText,
                    cardModel: cardModel,
                    widgetSnapshot: widgetSnapshot,
                    now: now)
                let filename = isDark ? "antigravity-visual-proof-dark.png" : "antigravity-visual-proof-light.png"
                try png.write(to: directory.appendingPathComponent(filename), options: .atomic)
            }
        }
    }
}

extension AntigravityMenuBarVisualParityTests {
    private static func renderProofSheet(
        isDark: Bool,
        combinedPillText: String,
        cardModel: UsageMenuCardView.Model,
        widgetSnapshot: WidgetSnapshot,
        now: Date) throws -> Data
    {
        let appearance: NSAppearance.Name = isDark ? .darkAqua : .aqua
        let colorScheme: ColorScheme = isDark ? .dark : .light
        let bg = isDark ? Color(white: 0.12) : Color(white: 0.96)
        let surface = isDark ? Color(white: 0.17) : Color.white
        let fg = isDark ? Color.white : Color.black

        let agIcon = Self.tintedTemplate(
            IconRenderer.makeIcon(
                primaryRemaining: 73,
                weeklyRemaining: 64,
                creditsRemaining: nil,
                stale: false,
                style: .antigravity,
                hideCritters: false),
            isDark: isDark)
        let gemIcon = Self.tintedTemplate(
            IconRenderer.makeIcon(
                primaryRemaining: 73,
                weeklyRemaining: 64,
                creditsRemaining: nil,
                stale: false,
                style: .gemini,
                hideCritters: false),
            isDark: isDark)
        let claudeIcon = Self.tintedTemplate(
            IconRenderer.makeIcon(
                primaryRemaining: 73,
                weeklyRemaining: 64,
                creditsRemaining: nil,
                stale: false,
                style: .claude,
                hideCritters: false),
            isDark: isDark)
        let codexIcon = Self.tintedTemplate(
            IconRenderer.makeIcon(
                primaryRemaining: 73,
                weeklyRemaining: 64,
                creditsRemaining: nil,
                stale: false,
                style: .codex,
                hideCritters: false),
            isDark: isDark)
        let plainIcon = Self.tintedTemplate(
            IconRenderer.makeIcon(
                primaryRemaining: 73,
                weeklyRemaining: 64,
                creditsRemaining: nil,
                stale: false,
                style: .antigravity,
                hideCritters: true),
            isDark: isDark)

        let view = VStack(alignment: .leading, spacing: 16) {
            Text(isDark ? "Antigravity Visual Parity (Dark)" : "Antigravity Visual Parity (Light)")
                .font(.headline)
                .foregroundStyle(fg)

            HStack(spacing: 18) {
                Self.iconTile(title: "Antigravity", image: agIcon, fg: fg, surface: surface)
                Self.iconTile(title: "Gemini", image: gemIcon, fg: fg, surface: surface)
                Self.iconTile(title: "Claude", image: claudeIcon, fg: fg, surface: surface)
                Self.iconTile(title: "Codex", image: codexIcon, fg: fg, surface: surface)
                Self.iconTile(title: "Hide Critters", image: plainIcon, fg: fg, surface: surface)

                HStack(spacing: 6) {
                    Image(nsImage: agIcon)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 24, height: 24)
                    Text(combinedPillText)
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(fg)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(surface, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(alignment: .top, spacing: 16) {
                UsageMenuCardView(model: cardModel, width: 310)
                    .background(surface, in: RoundedRectangle(cornerRadius: 10))

                BurnDownWidgetView(entry: BurnDownEntry(
                    date: now,
                    provider: .antigravity,
                    window: .session,
                    snapshot: widgetSnapshot))
                    .environment(\.widgetRenderingMode, .fullColor)
                    .frame(width: 360, height: 170)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
        .padding(20)
        .background(bg)
        .environment(\.colorScheme, colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))

        let hosting = NSHostingView(rootView: view)
        let fitting = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: fitting)
        hosting.appearance = NSAppearance(named: appearance)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private static func iconTile(title: String, image: NSImage, fg: Color, surface: Color) -> some View {
        VStack(spacing: 6) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .frame(width: 36, height: 36)
            Text(title)
                .font(.caption2)
                .foregroundStyle(fg.opacity(0.8))
        }
        .padding(8)
        .background(surface, in: RoundedRectangle(cornerRadius: 8))
    }

    private static func tintedTemplate(_ source: NSImage, isDark: Bool) -> NSImage {
        let copy = NSImage(size: source.size)
        copy.lockFocus()
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.interpolationQuality = .none
        }
        source.draw(
            in: NSRect(origin: .zero, size: source.size),
            from: NSRect(origin: .zero, size: source.size),
            operation: .sourceOver,
            fraction: 1)
        (isDark ? NSColor.white : NSColor.black).setFill()
        NSRect(origin: .zero, size: source.size).fill(using: .sourceIn)
        copy.unlockFocus()
        copy.isTemplate = false
        return copy
    }

    private static func quotaSummarySnapshot(
        now: Date,
        gemini5hUsed: Double,
        gemini5hResetsAt: Date? = nil,
        geminiWeeklyUsed: Double,
        geminiWeeklyResetsAt: Date? = nil,
        thirdParty5hUsed: Double,
        thirdParty5hResetsAt: Date? = nil,
        thirdPartyWeeklyUsed: Double,
        thirdPartyWeeklyResetsAt: Date? = nil) -> UsageSnapshot
    {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: gemini5hUsed,
                windowMinutes: 300,
                resetsAt: gemini5hResetsAt,
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: thirdPartyWeeklyUsed,
                windowMinutes: 10080,
                resetsAt: thirdPartyWeeklyResetsAt,
                resetDescription: nil),
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-5h",
                    title: "Gemini Models Five Hour Limit",
                    window: RateWindow(
                        usedPercent: gemini5hUsed,
                        windowMinutes: 300,
                        resetsAt: gemini5hResetsAt,
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-weekly",
                    title: "Gemini Models Weekly Limit",
                    window: RateWindow(
                        usedPercent: geminiWeeklyUsed,
                        windowMinutes: 10080,
                        resetsAt: geminiWeeklyResetsAt,
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-5h",
                    title: "Claude and GPT models Five Hour Limit",
                    window: RateWindow(
                        usedPercent: thirdParty5hUsed,
                        windowMinutes: 300,
                        resetsAt: thirdParty5hResetsAt,
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-weekly",
                    title: "Claude and GPT models Weekly Limit",
                    window: RateWindow(
                        usedPercent: thirdPartyWeeklyUsed,
                        windowMinutes: 10080,
                        resetsAt: thirdPartyWeeklyResetsAt,
                        resetDescription: nil)),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))
    }

    private static func makeAntigravityStore(
        suiteName: String,
        now: Date) -> (store: UsageStore, settings: SettingsStore)
    {
        let settings = testSettingsStore(
            suiteName: suiteName,
            userDefaults: InMemoryUserDefaults(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true }))
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = .antigravity

        if let metadata = ProviderRegistry.shared.metadata[.antigravity] {
            settings.setProviderEnabled(provider: .antigravity, metadata: metadata, enabled: true)
        }

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(
                homeDirectory: "/synthetic-antigravity-visual-parity",
                cacheTTL: 0,
                now: { now },
                fileExists: { _ in false },
                directoryContents: { _ in [] }),
            settings: settings)
        return (store, settings)
    }

    private static func wcagContrastRatio(_ lhs: ProviderColor, _ rhs: ProviderColor) -> Double {
        let l1 = Self.relativeLuminance(lhs)
        let l2 = Self.relativeLuminance(rhs)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func relativeLuminance(_ color: ProviderColor) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(color.red) + 0.7152 * linearize(color.green) + 0.0722 * linearize(color.blue)
    }

    private static func bitmap36(from image: NSImage) throws -> NSBitmapImageRep {
        try #require(image.representations.compactMap { $0 as? NSBitmapImageRep }.first)
    }

    private static func alphaByte(in bitmap: NSBitmapImageRep, x: Int, row: Int) -> UInt8 {
        var pixel: [Int] = [0, 0, 0, 0]
        bitmap.getPixel(&pixel, atX: x, y: row)
        return UInt8(clamping: pixel[3])
    }
}
