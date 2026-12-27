import AppKit
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct HetznerProviderTests {
    @Test
    func `menu card and CLI make next invoice and key caps prominent`() throws {
        let metadata = HetznerProviderDescriptor.descriptor.metadata
        #expect(metadata.displayName == "Hetzner")
        #expect(metadata.sessionLabel == "API key limit")
        #expect(HetznerProviderDescriptor.descriptor.menuBarMetrics.supported == [.automatic, .primary])
        #expect(HetznerProviderDescriptor.descriptor.presentation.automaticMenuBarShowsBalance)
        #expect(!HetznerProviderDescriptor.descriptor.presentation.legacyMenuBarShowsBalance)
        #expect(HetznerProviderDescriptor.descriptor.presentation.menuBarBalanceDetailLabels == nil)
        #expect(!ProviderDescriptorRegistry.descriptor(for: .openrouter).presentation.automaticMenuBarShowsBalance)
        #expect(!ProviderDescriptorRegistry.descriptor(for: .claude).presentation.automaticMenuBarShowsBalance)
        let now = Date(timeIntervalSince1970: 1_798_085_000)
        let snapshot = try Self.cappedSnapshot(now: now)
        let model = ProviderMenuCardTestFixture.make(
            provider: .hetzner,
            metadata: metadata,
            snapshot: snapshot,
            usageBarsShowUsed: true,
            costSummaryInlineEnabled: false,
            hidePersonalInfo: false,
            now: now)

        #expect(model.planText == "Est. invoice: €7.07")
        #expect(model.metrics.map(\.title) == ["API key limit"])
        #expect(model.metrics.first?.percent == 25)
        #expect(model.metrics.first?.detailText == "€2.50 / €10.00")
        #expect(model.providerCost?.spendLine == "Est. project invoice (excl. VAT): €7.07")
        #expect(model.providerCost?.percentUsed == nil)
        #expect(model.providerDetails.map(\.title) == ["Spend", "Inference tokens"])
        #expect(model.providerDetails[0].rows.map(\.label) == [
            "Consumed this month",
            "Carried over",
            "Estimate timing",
        ])
        #expect(model.providerDetails[1].rows.map(\.label) == ["prod-key"])
        #expect(model.providerDetails[1].rows.first?.progress?.usedPercent == 25)

        let text = CLIRenderer.renderText(
            provider: .hetzner,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(header: metadata.displayName, status: nil, useColor: false, resetStyle: .countdown),
            now: now)
        #expect(text.contains("API key limit:"))
        #expect(text.contains("Est. project invoice (excl. VAT): €7.07"))
        #expect(text.contains("Consumed this month: €2.50"))
        #expect(text.contains("prod-key: €2.50 / €10.00"))
        #expect(text.contains("Plan: Est. invoice: €7.07"))
    }

    @Test
    func `automatic toolbar text shows the next invoice while primary shows cap percent`() throws {
        let settings = self.makeSettings(suiteName: "HetznerProviderTests-toolbar-text")
        settings.menuBarDisplayMode = .both
        settings.usageBarsShowUsed = true
        let snapshot = try Self.cappedSnapshot(now: Date())
        let uncapped = try Self.uncappedSnapshot(now: Date())

        settings.setMenuBarMetricPreference(.automatic, for: .hetzner)
        let automatic = self.makeStoreAndController(settings: settings)
        defer { automatic.1.releaseStatusItemsForTesting() }
        #expect(automatic.1.menuBarDisplayText(for: .hetzner, snapshot: snapshot) == "€7.07")
        #expect(automatic.1.menuBarDisplayText(for: .hetzner, snapshot: uncapped) == "€2.50")
        #expect(MenuBarLayoutBalanceResolver.balance(provider: .hetzner, snapshot: snapshot) == nil)
        #expect(MenuBarLayoutBalanceResolver.legacyBalance(provider: .hetzner, snapshot: snapshot) == "€7.07")
        #expect(StatusItemController.menuBarLayoutAutomaticText(
            provider: .hetzner, snapshot: snapshot, automatic: nil) == "€7.07")

        settings.setMenuBarMetricPreference(.primary, for: .hetzner)
        let primary = self.makeStoreAndController(settings: settings)
        defer { primary.1.releaseStatusItemsForTesting() }
        #expect(snapshot.dataConfidence == .exact)
        #expect(primary.1.menuBarDisplayText(for: .hetzner, snapshot: snapshot) == "25%")
        #expect(primary.1.menuBarDisplayText(for: .hetzner, snapshot: uncapped) == nil)
        #expect(MenuBarLayout.migrated(
            displayMode: .percent,
            metricPreference: .automatic,
            resetTimeDisplayStyle: .countdown,
            provider: .hetzner) == MenuBarLayout(lines: [[.icon, .percent(window: .automatic)]]))
        #expect(MenuBarLayout.migrated(
            displayMode: .percent,
            metricPreference: .primary,
            resetTimeDisplayStyle: .countdown,
            provider: .hetzner) == MenuBarLayout(lines: [[.icon, .percent(window: .session)]]))
    }

    @Test
    func `stored layouts and settings picker switch between next invoice and api key limit`() throws {
        let settings = self.makeSettings(suiteName: "HetznerProviderTests-stored-layouts")
        let automaticLayout = MenuBarLayout(lines: [[.icon, .percent(window: .automatic)]])
        let primaryLayout = MenuBarLayout(lines: [[.icon, .percent(window: .session)]])
        settings.setMenuBarLayout(automaticLayout, for: nil)
        let (store, controller) = self.makeStoreAndController(settings: settings)
        defer { controller.releaseStatusItemsForTesting() }

        let available = MenuBarPercentWindowPreference.available(for: .hetzner, layout: automaticLayout)
        #expect(available == [.automatic, .session])
        #expect(available.map { $0.label(for: .hetzner) } == [
            L("menu_bar_layout_token_auto"),
            L("API key limit"),
        ])
        #expect(MenuBarPercentWindowPreference.isVisible(
            iconStyle: .iconAndPercent,
            layout: automaticLayout,
            available: available))

        let capped = try Self.cappedSnapshot(now: Date())
        store._setSnapshotForTesting(capped, provider: .hetzner)
        store._setErrorForTesting(nil, provider: .hetzner)

        for data in Self.layoutData(
            provider: .hetzner, snapshot: capped, layout: automaticLayout, controller: controller)
        {
            let rendered = Self.render(layout: automaticLayout, data: data)
            #expect(data.automatic == nil)
            #expect(data.automaticText == "€7.07")
            #expect(rendered.attributedTitle.string.hasSuffix("€7.07"))
            #expect(rendered.accessibilityLabel.contains("€7.07"))
        }

        settings.setMenuBarLayout(primaryLayout, for: .hetzner)
        for data in Self.layoutData(
            provider: .hetzner, snapshot: capped, layout: primaryLayout, controller: controller)
        {
            let rendered = Self.render(layout: primaryLayout, data: data)
            #expect(data.session?.usedPercent == 25)
            #expect(rendered.attributedTitle.string.hasSuffix("25%"))
            #expect(!rendered.attributedTitle.string.contains("~"))
            #expect(rendered.accessibilityLabel.contains("25%"))
            #expect(!rendered.accessibilityLabel.contains("~"))
        }

        let uncapped = try Self.uncappedSnapshot(now: Date())
        store._setSnapshotForTesting(uncapped, provider: .hetzner)
        for data in Self.layoutData(
            provider: .hetzner, snapshot: uncapped, layout: primaryLayout, controller: controller)
        {
            let rendered = Self.render(layout: primaryLayout, data: data)
            #expect(data.session == nil)
            #expect(rendered.attributedTitle.string.hasSuffix("–"))
        }
    }

    @Test
    func `stored automatic layouts redraw when the estimated invoice amount changes`() throws {
        let settings = self.makeSettings(suiteName: "HetznerProviderTests-automatic-signature")
        settings.setMenuBarLayout(MenuBarLayout(lines: [[.icon, .percent(window: .automatic)]]), for: nil)
        let (_, controller) = self.makeStoreAndController(settings: settings)
        defer { controller.releaseStatusItemsForTesting() }
        let first = try Self.cappedSnapshot(now: Date())
        let second = try UsageSnapshot(
            primary: first.primary,
            secondary: nil,
            providerCost: ProviderCostSnapshot(
                used: 7.08,
                limit: 0,
                currencyCode: "EUR",
                period: "Est. project invoice (excl. VAT)",
                updatedAt: first.updatedAt),
            details: first.details,
            updatedAt: first.updatedAt,
            identity: first.identity,
            dataConfidence: .exact)
        let firstSignature = controller.storedMenuBarLayoutSignature(
            for: .hetzner, snapshot: first, scopedWeekly: nil, isFleet: false)
        {
            controller.menuBarLayoutWindows(provider: .hetzner, snapshot: first, now: Date())
        }
        let secondSignature = controller.storedMenuBarLayoutSignature(
            for: .hetzner, snapshot: second, scopedWeekly: nil, isFleet: false)
        {
            controller.menuBarLayoutWindows(provider: .hetzner, snapshot: second, now: Date())
        }
        #expect(firstSignature != secondSignature)
        #expect(firstSignature.contains("€7.07"))
        #expect(secondSignature.contains("€7.08"))
    }

    @Test
    func `provider availability requires a configured project token`() throws {
        let settings = self.makeSettings(suiteName: "HetznerProviderTests-availability")
        let implementation = try #require(ProviderCatalog.implementation(for: .hetzner))
        settings[providerConfig: .hetzner, field: .apiKey] = ""
        #expect(implementation.isAvailable(context: .init(
            provider: .hetzner, settings: settings, environment: [:])) == false)

        settings[providerConfig: .hetzner, field: .apiKey] = "fixture-key"
        #expect(implementation.isAvailable(context: .init(
            provider: .hetzner, settings: settings, environment: [:])) == true)

        settings[providerConfig: .hetzner, field: .apiKey] = ""
        #expect(implementation.isAvailable(context: .init(
            provider: .hetzner,
            settings: settings,
            environment: ["HETZNER_PROJECT_API_TOKEN": "fixture-key"])) == true)
        #expect(
            HetznerProviderDescriptor.descriptor.fetchPlan.unavailableMessage
                == "Set a read-only Hetzner project API token in Settings or HETZNER_PROJECT_API_TOKEN.")
        #expect(
            ProviderFetchError.noAvailableStrategy(.hetzner).errorDescription
                == "Set a read-only Hetzner project API token in Settings or HETZNER_PROJECT_API_TOKEN.")
    }

    @Test
    func `menu card localizes estimate timing and keeps token names canonical`() throws {
        let details = try [ProviderDetailSection(title: "Spend", rows: [
            .init(label: "Estimate timing", value: "Deferred under €10"),
            .init(label: "prod-key", value: "€2.50 / €10.00", secondaryValue: "No cap"),
        ])]
        CodexBarLocalizationOverride.$appLanguage.withValue("de") {
            let localized = UsageMenuCardView.Model.localizedProviderDetails(details, provider: .hetzner)[0]
            #expect(localized.rows[0].label == "Zeitpunkt der Schätzung")
            #expect(localized.rows[0].value == "Zurückgestellt unter 10 €")
            #expect(localized.rows[1].label == "prod-key")
            #expect(localized.rows[1].value == "€2.50 / €10.00")
            #expect(localized.rows[1].secondaryValue == "Kein Limit")
        }
        try CodexBarLocalizationOverride.$appLanguage.withValue("de") {
            let localized = try UsageMenuCardView.Model.localizedProviderDetails(
                [ProviderDetailSection(title: "Spend", rows: [
                    .init(label: "Carried over", value: "Unavailable"),
                ])],
                provider: .hetzner)[0]
            #expect(localized.rows[0].label == "Übertrag")
            #expect(localized.rows[0].value == "Nicht verfügbar")
        }
    }

    @Test
    func `capped keys fill the meter icon and uncapped keys keep a dim track`() throws {
        let settings = self.makeSettings(suiteName: "HetznerProviderTests-meter-icon")
        settings.menuBarShowsBrandIconWithPercent = false
        let (store, controller) = self.makeStoreAndController(settings: settings)
        defer { controller.releaseStatusItemsForTesting() }

        try store._setSnapshotForTesting(Self.cappedSnapshot(now: Date()), provider: .hetzner)
        store._setErrorForTesting(nil, provider: .hetzner)
        controller.applyIcon(for: .hetzner, phase: nil)
        let capped = try #require(controller.statusItems[.hetzner]?.button?.image)
        #expect(capped.size.width == 18)
        #expect(capped.size.height == 18)
        let cappedRep = try #require(capped.representations.compactMap { $0 as? NSBitmapImageRep }.first {
            $0.pixelsWide == 36 && $0.pixelsHigh == 36
        })
        #expect(Self.maxAlpha(cappedRep) > 0.8)
        #expect(Self.opaquePixelCount(cappedRep) > 0)

        try store._setSnapshotForTesting(Self.uncappedSnapshot(now: Date()), provider: .hetzner)
        controller.applyIcon(for: .hetzner, phase: nil)
        let uncapped = try #require(controller.statusItems[.hetzner]?.button?.image)
        let uncappedRep = try #require(uncapped.representations.compactMap { $0 as? NSBitmapImageRep }.first {
            $0.pixelsWide == 36 && $0.pixelsHigh == 36
        })
        #expect(Self.maxAlpha(uncappedRep) < Self.maxAlpha(cappedRep))
        #expect(Self.opaquePixelCount(uncappedRep) == 0)
    }

    private static func maxAlpha(_ rep: NSBitmapImageRep) -> CGFloat {
        var peak: CGFloat = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                peak = max(peak, (rep.colorAt(x: x, y: y) ?? .clear).alphaComponent)
            }
        }
        return peak
    }

    private static func opaquePixelCount(_ rep: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y) ?? .clear).alphaComponent > 0.8 {
                count += 1
            }
        }
        return count
    }

    private static func cappedSnapshot(now: Date) throws -> UsageSnapshot {
        try UsageSnapshot(
            primary: RateWindow(
                usedPercent: 25,
                windowMinutes: nil,
                resetsAt: now.addingTimeInterval(86400),
                resetDescription: "€2.50 / €10.00",
                quotaLimit: 10,
                quotaUnit: "EUR"),
            secondary: nil,
            providerCost: ProviderCostSnapshot(
                used: 7.07, limit: 0, currencyCode: "EUR", period: "Est. project invoice (excl. VAT)", updatedAt: now),
            details: [
                ProviderDetailSection(title: "Spend", rows: [
                    .init(label: "Est. project invoice (excl. VAT)", value: "€7.07"),
                    .init(label: "Consumed this month", value: "€2.50"),
                    .init(label: "Carried over", value: "€4.57"),
                    .init(
                        label: "Estimate timing",
                        value: "Deferred under €10",
                        progress: .init(used: 0.707, total: 1)),
                ]),
                ProviderDetailSection(title: "Inference tokens", rows: [
                    .init(label: "prod-key", value: "€2.50 / €10.00", progress: .init(used: 0.25, total: 1)),
                ]),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .hetzner,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Est. invoice: €7.07"),
            dataConfidence: .exact)
    }

    private static func uncappedSnapshot(now: Date) throws -> UsageSnapshot {
        try UsageSnapshot(
            primary: nil,
            secondary: nil,
            providerCost: ProviderCostSnapshot(
                used: 2.50, limit: 0, currencyCode: "EUR", period: "Est. project invoice (excl. VAT)", updatedAt: now),
            details: [
                ProviderDetailSection(title: "Spend", rows: [
                    .init(label: "Est. project invoice (excl. VAT)", value: "€2.50"),
                ]),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .hetzner,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Est. invoice: €2.50"),
            dataConfidence: .exact)
    }

    private func makeSettings(suiteName: String) -> SettingsStore {
        let settings = testSettingsStore(suiteName: suiteName, userDefaults: InMemoryUserDefaults())
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = false
        if let metadata = ProviderRegistry.shared.metadata[.hetzner] {
            settings.setProviderEnabled(provider: .hetzner, metadata: metadata, enabled: true)
        }
        settings[providerConfig: .hetzner, field: .apiKey] = "fixture-key"
        return settings
    }

    private func makeStoreAndController(settings: SettingsStore) -> (UsageStore, StatusItemController) {
        let fetcher = UsageFetcher()
        let store = UsageStore(fetcher: fetcher, browserDetection: BrowserDetection(cacheTTL: 0), settings: settings)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: fetcher.loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar())
        return (store, controller)
    }

    private static func layoutData(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        layout: MenuBarLayout,
        controller: StatusItemController) -> [MenuBarLayoutRenderData]
    {
        [
            controller.menuBarLayoutRenderData(provider: provider, snapshot: snapshot, warningFlash: false),
            MenuBarLayoutPreview(
                layout: layout, provider: provider, settings: controller.settings, store: controller.store)
                .liveData(provider: provider, snapshot: snapshot),
        ]
    }

    private static func render(layout: MenuBarLayout, data: MenuBarLayoutRenderData) -> MenuBarLayoutRenderedTitle {
        MenuBarLayoutRenderer().render(
            layout: layout,
            data: data,
            icon: NSImage(size: NSSize(width: 16, height: 16)),
            options: MenuBarLayoutRenderOptions(
                size: .regular,
                highContrast: false,
                showUsed: true,
                conditionals: [],
                appearanceName: "aqua",
                isDebugApp: false,
                now: Date()))
    }
}
