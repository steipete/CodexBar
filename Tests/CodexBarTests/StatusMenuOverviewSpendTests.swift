import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

extension StatusMenuTests {
    @Test
    func `native overview share menu opens filtered preview`() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directoryPath = environment["CODEXBAR_OVERVIEW_SHARE_PROOF_DIR"] else { return }
        let language = environment["CODEXBAR_OVERVIEW_SHARE_PROOF_LANGUAGE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "en"
        guard ["en", "de"].contains(language) else {
            Issue.record("CODEXBAR_OVERVIEW_SHARE_PROOF_LANGUAGE must be en or de")
            return
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
        let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).standardizedFileURL
        let outputDirectory = URL(fileURLWithPath: directoryPath, isDirectory: true).standardizedFileURL
        let testProcess = SettingsStore.isRunningTests
        let flags = environment["CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS"] == "1" &&
            environment[CodexCredentialFileAccess.isolationEnvironmentKey] == "1" &&
            environment["CODEXBAR_TEST_SESSION_FILE_ISOLATION"] == "1" &&
            environment["CODEXBAR_ALLOW_TEST_KEYCHAIN_ACCESS"] != "1"
        let homeBelowTmp = self.isStrictDescendant(home, of: temporaryDirectory)
        let outputBelowHome = self.isStrictDescendant(outputDirectory, of: home)
        let noDelegate = NSApplication.shared.delegate == nil
        guard testProcess, flags, homeBelowTmp, outputBelowHome, noDelegate
        else {
            Issue.record("""
            Native share proof requires isolated standalone test application:
            testprocess=\(testProcess) flags=\(flags) homeBelowTmp=\(homeBelowTmp)
            outputBelowHome=\(outputBelowHome) noDelegate=\(noDelegate)
            """)
            return
        }

        let application = NSApplication.shared
        let previousApplication = NSWorkspace.shared.frontmostApplication
        let previousPolicy = application.activationPolicy()
        try #require(application.setActivationPolicy(.regular))
        application.finishLaunching()
        defer {
            _ = application.setActivationPolicy(previousPolicy)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                previousApplication?.activate()
            }
        }

        let settings = testSettingsStore(
            suiteName: "StatusMenuOverviewSpendTests-native-share",
            userDefaults: InMemoryUserDefaults(),
            tokenAccountStore: InMemoryTokenAccountStore())
        settings.providerDetectionCompleted = true
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = .codex
        settings.mergedMenuLastSelectedWasOverview = true
        settings.costUsageEnabled = true
        settings.spendDashboardHiddenSourceIDs = ["claude:hidden"]
        enableTestProviders([.codex, .claude], settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let now = Date()
        let components = settings.costUsageBucketCalendar.dateComponents([.year, .month, .day], from: now)
        let year = try #require(components.year)
        let month = try #require(components.month)
        let dayOfMonth = try #require(components.day)
        let date = String(format: "%04d-%02d-%02d", year, month, dayOfMonth)
        func input(id: String, provider: UsageProvider, cost: Double) -> SpendDashboardModel.ProviderInput {
            SpendDashboardModel.ProviderInput(
                id: id,
                provider: provider,
                displayName: id,
                snapshot: CostUsageTokenSnapshot(
                    sessionTokens: nil,
                    sessionCostUSD: nil,
                    last30DaysTokens: 10,
                    last30DaysCostUSD: cost,
                    daily: [CostUsageDailyReport.Entry(
                        date: date,
                        inputTokens: 5,
                        outputTokens: 5,
                        totalTokens: 10,
                        costUSD: cost,
                        modelsUsed: nil,
                        modelBreakdowns: nil)],
                    updatedAt: now))
        }
        let inputs = [
            input(id: "codex:visible", provider: .codex, cost: 2),
            input(id: "claude:hidden", provider: .claude, cost: 900),
        ]
        store.spendDashboardPublication = SpendDashboardPublication(
            revision: 1,
            generation: 1,
            configuration: SpendDashboardSource.configuration(settings: settings, store: store),
            loadedAt: now,
            isRefreshing: false,
            inputs: inputs,
            sources: inputs.map {
                SpendSourcePublication(
                    id: $0.id,
                    provider: $0.provider,
                    displayName: $0.displayName,
                    role: .subscription,
                    state: .available)
            })
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }
        try CodexBarLocalizationOverride.$appLanguage.withValue(language) {
            try self.openOverviewPreviewAndCapture(
                controller: controller,
                outputDirectory: outputDirectory,
                environment: environment,
                language: language)
        }
    }

    private func openOverviewPreviewAndCapture(
        controller: StatusItemController,
        outputDirectory: URL,
        environment: [String: String],
        language: String) throws
    {
        let menu = controller.makeMenu()
        controller.menuWillOpen(menu)
        defer { controller.menuDidClose(menu) }
        let item = try #require(menu.items.first {
            ($0.representedObject as? String) == "overviewShareStats"
        })
        #expect(item.title == L("Share Usage Snapshot…", language: language))
        let target = try #require(item.target)
        let action = try #require(item.action)
        #expect(NSApplication.shared.sendAction(action, to: target, from: item))

        let preview = try #require(NSApplication.shared.windows.compactMap {
            $0.windowController as? ShareStatsWindowController
        }.first { $0.window?.isVisible == true })
        defer { preview.close() }
        let payload = try #require(preview.payload)
        #expect(payload.providers.map(\.providerName) == ["codex:visible"])
        #expect(payload.currencies.first?.estimatedCost == 2)
        try self.capturePreviewAndOptionallyCopy(
            preview,
            outputDirectory: outputDirectory,
            environment: environment,
            language: language)
    }

    private func capturePreviewAndOptionallyCopy(
        _ preview: ShareStatsWindowController,
        outputDirectory: URL,
        environment: [String: String],
        language: String) throws
    {
        let window = try #require(preview.window)
        #expect(window.isVisible)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        window.layoutIfNeeded()
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        #expect(content.bounds.width > 0)
        #expect(content.bounds.height > 0)
        if environment["CODEXBAR_OVERVIEW_EXTERNAL_PROOF"] == "1" {
            try self.waitForOverviewShareInspection(
                window: window,
                outputDirectory: outputDirectory,
                language: language)
        }
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try png.write(
            to: outputDirectory.appendingPathComponent("overview-share-preview\(Self.localeSuffix(language)).png"),
            options: .atomic)

        let windowCaptureEnabled = environment["CODEXBAR_OVERVIEW_WINDOW_CAPTURE"] == "1"
        if windowCaptureEnabled {
            guard environment["CI"] == "true" else {
                Issue.record("CODEXBAR_OVERVIEW_WINDOW_CAPTURE=1 requires CI=true")
                return
            }
            Self.captureWindow(
                window,
                to: outputDirectory.appendingPathComponent("overview-share-window\(Self.localeSuffix(language)).png"))
        }

        guard environment["CODEXBAR_OVERVIEW_COPY_BUTTON_PROOF"] == "1" else { return }
        guard environment["CI"] == "true" else {
            Issue
                .record(
                    "CODEXBAR_OVERVIEW_COPY_BUTTON_PROOF=1 requires CI=true before writing to the general pasteboard")
            return
        }
        let pasteboard = NSPasteboard.general
        let changeCountBeforeCopy = pasteboard.changeCount
        let returnKey = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36))
        #expect(window.performKeyEquivalent(with: returnKey))
        #expect(pasteboard.changeCount > changeCountBeforeCopy)
        let copiedPNG = try #require(pasteboard.data(forType: .png))
        let copiedTIFF = try #require(pasteboard.data(forType: .tiff))
        let copiedBitmap = try #require(NSBitmapImageRep(data: copiedPNG))
        #expect(copiedPNG.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(!copiedTIFF.isEmpty)
        #expect(copiedBitmap.pixelsWide == 1200)
        #expect(copiedBitmap.pixelsHigh == 630)

        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        window.layoutIfNeeded()
        content.layoutSubtreeIfNeeded()
        let copiedPreview = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: copiedPreview)
        let copiedPreviewPNG = try #require(copiedPreview.representation(using: .png, properties: [:]))
        try copiedPreviewPNG.write(
            to: outputDirectory
                .appendingPathComponent("overview-share-preview-copied\(Self.localeSuffix(language)).png"),
            options: .atomic)
        if windowCaptureEnabled {
            Self.captureWindow(
                window,
                to: outputDirectory
                    .appendingPathComponent("overview-share-window-copied\(Self.localeSuffix(language)).png"))
        }
    }

    private static func captureWindow(_ window: NSWindow, to output: URL) {
        var captured = false
        defer {
            if !captured, FileManager.default.fileExists(atPath: output.path) {
                do {
                    try FileManager.default.removeItem(at: output)
                } catch {
                    print("Overview share window capture unavailable: output cleanup failed")
                }
            }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), output.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let completed = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in completed.signal() }
        do {
            try process.run()
        } catch {
            print("Overview share window capture unavailable: spawn failed")
            return
        }
        guard completed.wait(timeout: .now() + 5) == .success else {
            process.terminate()
            _ = completed.wait(timeout: .now() + 1)
            print("Overview share window capture unavailable: timed out")
            return
        }
        guard process.terminationStatus == 0 else {
            print("Overview share window capture unavailable: exit \(process.terminationStatus)")
            return
        }
        guard let data = try? Data(contentsOf: output), data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
            print("Overview share window capture unavailable: invalid PNG")
            return
        }
        captured = true
        print("Overview share window capture succeeded")
    }

    private static func localeSuffix(_ language: String) -> String {
        language == "en" ? "" : "-\(language)"
    }

    private func waitForOverviewShareInspection(
        window: NSWindow,
        outputDirectory: URL,
        language: String) throws
    {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let state = ["pid": ProcessInfo.processInfo.processIdentifier, "window": Int32(window.windowNumber)]
        try JSONEncoder().encode(state).write(
            to: outputDirectory.appendingPathComponent("state.json"),
            options: .atomic)
        let receipt = outputDirectory.appendingPathComponent("accessibility-labels.json")
        let deadline = Date().addingTimeInterval(300)
        let application = NSApplication.shared
        while !FileManager.default.fileExists(atPath: receipt.path), Date() < deadline {
            if let event = application.nextEvent(
                matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true)
            { application.sendEvent(event) }
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        // SwiftUI's accessibility tree is lazy; inspect through the external AX client that builds it.
        let labels = try JSONDecoder().decode([String].self, from: Data(contentsOf: receipt))
        #expect(labels.contains(L("Copy Image", language: language)))
        #expect(labels.contains(L("Copy Stats", language: language)))
    }

    @Test
    func `overview share proof paths require strict containment`() {
        #expect(self.isStrictDescendant(
            URL(fileURLWithPath: "/tmp/proof-home/output"),
            of: URL(fileURLWithPath: "/tmp/proof-home")))
        #expect(!self.isStrictDescendant(
            URL(fileURLWithPath: "/tmp/proof-home-other/output"),
            of: URL(fileURLWithPath: "/tmp/proof-home")))
        #expect(!self.isStrictDescendant(
            URL(fileURLWithPath: "/private/var/tmp/proof"),
            of: URL(fileURLWithPath: "/tmp/proof-home")))
        #expect(self.isStrictDescendant(URL(fileURLWithPath: "/tmp/proof"), of: URL(fileURLWithPath: "/")))
    }

    private func isStrictDescendant(_ child: URL, of parent: URL) -> Bool {
        let childComponents = child.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let parentComponents = parent.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        return childComponents.count > parentComponents.count && childComponents.starts(with: parentComponents)
    }

    @Test
    func `overview spend uses the configured dashboard bucket calendar`() throws {
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.costUsageEnabled = true
        settings.costUsageHistoryDays = 1
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        let currentOffset = Calendar.current.timeZone.secondsFromGMT(for: now)
        let bucketIdentifier = currentOffset == 14 * 60 * 60
            ? "Etc/GMT+12"
            : "Pacific/Kiritimati"
        settings.costUsageBucketTimeZoneIdentifier = bucketIdentifier
        let bucketCalendar = settings.costUsageBucketCalendar
        let dayComponents = bucketCalendar.dateComponents([.year, .month, .day], from: now)
        let year = try #require(dayComponents.year)
        let month = try #require(dayComponents.month)
        let dayOfMonth = try #require(dayComponents.day)
        let day = String(format: "%04d-%02d-%02d", year, month, dayOfMonth)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        store._setTokenSnapshotForTesting(CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 100,
            last30DaysCostUSD: 1,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                CostUsageDailyReport.Entry(
                    date: day,
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now), provider: .codex)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        let model = controller.overviewSpendDashboardModel(providers: [.codex], now: now)
        let group = try #require(model.groups.first)
        let bucketStart = bucketCalendar.startOfDay(for: now)

        #expect(bucketStart != Calendar.current.startOfDay(for: now))
        #expect(group.chartDomain.lowerBound == bucketStart)
        #expect(group.timeZone.identifier == bucketCalendar.timeZone.identifier)
        #expect(group.totalCost == 1)
        #expect(group.totalTokens == 100)
        #expect(group.dailyPoints.map(\.day) == [bucketStart])
        let sharePayload = try #require(ShareStatsPayloadFactory.make(model: model, store: store))
        #expect(sharePayload.providers.map(\.provider) == [.codex])
        #expect(sharePayload.providers.first?.estimatedCost == 1)
    }

    @Test
    func `shared overview keeps Codex local ledger when global cost tracking is off`() async {
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.costUsageEnabled = false
        settings.codexLocalSessionCostLedgerEnabled = true
        enableTestProviders([.codex], settings: settings)
        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        let configuration = SpendDashboardSource.configuration(settings: settings, store: store)
        let request = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly,
            now: now)
        let input = SpendDashboardModel.ProviderInput(
            id: "codex:local",
            provider: .codex,
            displayName: "Codex",
            snapshot: CostUsageTokenSnapshot(
                sessionTokens: 10,
                sessionCostUSD: 4,
                last30DaysTokens: 10,
                last30DaysCostUSD: 4,
                daily: [
                    CostUsageDailyReport.Entry(
                        date: "2026-08-17",
                        inputTokens: 5,
                        outputTokens: 5,
                        totalTokens: 10,
                        costUSD: 4,
                        modelsUsed: nil,
                        modelBreakdowns: nil),
                ],
                updatedAt: now))
        store.spendDashboardPublication = SpendDashboardPublication(
            revision: 1,
            generation: 1,
            configuration: configuration,
            loadedAt: now,
            isRefreshing: false,
            inputs: [input],
            sources: [
                SpendSourcePublication(
                    id: input.id,
                    provider: .codex,
                    displayName: input.displayName,
                    role: .subscription,
                    state: .available),
            ])
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        #expect(configuration.costUsageEnabled)
        #expect(configuration.providerIDs == [UsageProvider.codex.rawValue])
        #expect(request.configuration.costUsageEnabled)
        #expect(request.configuration.providerIDs == [UsageProvider.codex.rawValue])
        #expect(controller.overviewSpendDashboardModel(providers: [.codex], now: now).groups.first?.totalCost == 4)
    }

    @Test(arguments: ["codex", "codex:account", "claude:hidden"])
    func `initial overview waits for source filtering before sharing`(hiddenSource: String) {
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.costUsageEnabled = true
        settings.costSummaryDisplayStyle = .both
        enableTestProviders([.codex], settings: settings)
        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        store._setTokenSnapshotForTesting(CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 2,
            last30DaysTokens: 10,
            last30DaysCostUSD: 2,
            daily: [.init(
                date: "2026-08-17",
                inputTokens: 5,
                outputTokens: 5,
                totalTokens: 10,
                costUSD: 2,
                modelsUsed: nil,
                modelBreakdowns: nil)],
            updatedAt: now), provider: .codex)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        #expect(store.spendDashboardPublication.configuration == nil)
        #expect(controller.overviewShareStatsPayload(now: now)?.currencies.first?.estimatedCost == 2)
        settings.spendDashboardHiddenSourceIDs = [hiddenSource]

        #expect(controller.overviewShareStatsPayload(now: now) == nil)
        let model = controller.overviewSpendDashboardModel(providers: [.codex], now: now)
        #expect(model.groups.isEmpty)
        #expect(controller.makeOverviewShareStatsMenuItem(model: model) == nil)
    }

    @Test
    func `overview consumes shared publication without starting a loader`() throws {
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.costUsageEnabled = true
        let providers: [UsageProvider] = [.codex, .claude]
        enableTestProviders(Set(providers), settings: settings)
        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        func input(id: String, provider: UsageProvider, cost: Double) -> SpendDashboardModel.ProviderInput {
            SpendDashboardModel.ProviderInput(
                id: id,
                provider: provider,
                displayName: id,
                snapshot: CostUsageTokenSnapshot(
                    sessionTokens: nil,
                    sessionCostUSD: nil,
                    last30DaysTokens: 10,
                    last30DaysCostUSD: cost,
                    daily: [
                        CostUsageDailyReport.Entry(
                            date: "2026-08-17",
                            inputTokens: 5,
                            outputTokens: 5,
                            totalTokens: 10,
                            costUSD: cost,
                            modelsUsed: nil,
                            modelBreakdowns: nil),
                    ],
                    updatedAt: now))
        }
        let inputs = [
            input(id: "codex:first", provider: .codex, cost: 2),
            input(id: "codex:second", provider: .codex, cost: 3),
            input(id: "claude", provider: .claude, cost: 7),
        ]
        let configuration = SpendDashboardConfiguration(
            costUsageEnabled: true,
            providerIDs: providers.map(\.rawValue),
            codexAccountIdentities: ["first|cache-a", "second|cache-b"],
            menuOwnershipFingerprint: SpendDashboardSource.currentMenuOwnershipFingerprint(
                settings: settings,
                store: store))
        store.spendDashboardPublication = SpendDashboardPublication(
            revision: 1,
            generation: 1,
            configuration: configuration,
            loadedAt: now,
            isRefreshing: false,
            inputs: inputs,
            sources: inputs.map {
                SpendSourcePublication(
                    id: $0.id,
                    provider: $0.provider,
                    displayName: $0.displayName,
                    role: .subscription,
                    state: .available)
            })
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        #expect(store.sharedSpendDashboardControllerStorage == nil)
        let model = controller.overviewSpendDashboardModel(providers: providers, now: now)
        #expect(store.sharedSpendDashboardControllerStorage == nil)
        #expect(Set(model.groups.flatMap(\.providers).map(\.id)) == ["codex:first", "codex:second", "claude"])
        #expect(model.groups.first?.totalCost == 12)
        #expect(controller.overviewSpendSubscriptionCount(providers: providers) == 3)

        settings.spendDashboardHiddenSourceIDs = ["codex:second"]
        let sharePayload = try #require(controller.overviewShareStatsPayload(now: now))
        #expect(Set(sharePayload.providers.map(\.providerName)) == ["codex:first", "claude"])
        #expect(sharePayload.currencies.first?.estimatedCost == 9)

        guard let claudeMetadata = ProviderRegistry.shared.metadata[.claude] else {
            Issue.record("Claude metadata missing")
            return
        }
        settings.setProviderEnabled(provider: .claude, metadata: claudeMetadata, enabled: false)
        let staleOwnerModel = controller.overviewSpendDashboardModel(providers: providers, now: now)
        #expect(staleOwnerModel.groups.isEmpty)
    }

    @Test
    func `overview fallback excludes pi local history from subscription count`() {
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.costUsageEnabled = true
        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        #expect(store.spendDashboardPublication.configuration == nil)
        #expect(controller.overviewSpendSubscriptionCount(providers: [.claude, .pi]) == 1)
    }

    @Test
    func `overview accounts for all six selected providers while summing only available spend`() {
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.costUsageEnabled = true
        settings.costSummaryDisplayStyle = .both
        let selected: [UsageProvider] = [.openai, .claude, .gemini, .antigravity, .openrouter, .grok]
        settings.mergedOverviewSelectedProviders = selected.map(\.instanceID)
        enableTestProviders(Set(selected), settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        func snapshot(cost: Double) -> CostUsageTokenSnapshot {
            CostUsageTokenSnapshot(
                sessionTokens: nil,
                sessionCostUSD: nil,
                last30DaysTokens: 0,
                last30DaysCostUSD: cost,
                costProvenance: .vendorMetered,
                daily: [
                    CostUsageDailyReport.Entry(
                        date: "2026-08-17",
                        inputTokens: 0,
                        outputTokens: 0,
                        totalTokens: 0,
                        requestCount: 1,
                        costUSD: cost,
                        modelsUsed: nil,
                        modelBreakdowns: nil),
                ],
                updatedAt: now)
        }
        store._setTokenSnapshotForTesting(snapshot(cost: 35.09), provider: .claude)
        store._setTokenSnapshotForTesting(snapshot(cost: 39.79), provider: .openrouter)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        let overviewProviders = settings.reconcileMergedOverviewSelectedProviders(
            activeProviders: selected.map(\.instanceID))
        let model = controller.overviewSpendDashboardModel(
            providers: overviewProviders.compactMap(\.firstPartyProvider), now: now)
        let summary = OverviewSpendSummary(model: model, providerCount: overviewProviders.count)

        #expect(overviewProviders == selected.map(\.instanceID))
        #expect(model.groups.first?.providers.map(\.provider).sorted { $0.rawValue < $1.rawValue } == [
            .claude,
            .openrouter,
        ])
        #expect(abs((model.groups.first?.totalCost ?? -1) - 74.88) < 1e-9)
        #expect(summary.providerCoverageText == "2 of 6 subscriptions have spend")
        #expect(summary.isPartial)
    }

    @Test
    func `overview keeps six visible providers while accounting for all seven connected providers`() throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = .claude
        settings.mergedMenuLastSelectedWasOverview = true
        settings.costUsageEnabled = true
        settings.costSummaryDisplayStyle = .both
        let connected: [UsageProvider] = [
            .openai,
            .claude,
            .gemini,
            .antigravity,
            .openrouter,
            .grok,
            .codex,
        ]
        enableTestProviders(Set(connected), settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let enabledRoster = store.enabledFirstPartyProvidersForDisplay()
        #expect(Set(enabledRoster) == Set(connected))
        let now = Date()
        let components = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let year = try #require(components.year)
        let month = try #require(components.month)
        let dayOfMonth = try #require(components.day)
        let day = String(format: "%04d-%02d-%02d", year, month, dayOfMonth)
        for provider in enabledRoster {
            store._setSnapshotForTesting(
                UsageSnapshot(
                    primary: RateWindow(
                        usedPercent: 25,
                        windowMinutes: 300,
                        resetsAt: now.addingTimeInterval(3600),
                        resetDescription: nil),
                    secondary: nil,
                    updatedAt: now),
                provider: provider)
        }
        func snapshot(cost: Double) -> CostUsageTokenSnapshot {
            CostUsageTokenSnapshot(
                sessionTokens: nil,
                sessionCostUSD: nil,
                last30DaysTokens: 0,
                last30DaysCostUSD: cost,
                costProvenance: .vendorMetered,
                daily: [
                    CostUsageDailyReport.Entry(
                        date: day,
                        inputTokens: 0,
                        outputTokens: 0,
                        totalTokens: 0,
                        requestCount: 1,
                        costUSD: cost,
                        modelsUsed: nil,
                        modelBreakdowns: nil),
                ],
                updatedAt: now)
        }
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        let scopes = controller.overviewProviderScopes(enabledProviders: enabledRoster)
        let hiddenProvider = try #require(scopes.spend.first { !scopes.visible.contains($0.instanceID) })
        let pricedProviders = try [scopes.visible[0], scopes.visible[1]]
            .map { try #require($0.firstPartyProvider) } + [hiddenProvider]
        store._setTokenSnapshotForTesting(snapshot(cost: 35.09), provider: pricedProviders[0])
        store._setTokenSnapshotForTesting(snapshot(cost: 39.79), provider: pricedProviders[1])
        store._setTokenSnapshotForTesting(snapshot(cost: 10.12), provider: pricedProviders[2])
        store._setTokenSnapshotForTesting(snapshot(cost: 1000), provider: .cursor)

        let duplicateScopes = controller.overviewProviderScopes(
            enabledProviders: enabledRoster + [enabledRoster[0]])
        let model = controller.overviewSpendDashboardModel(providers: scopes.spend, now: now)
        let summary = OverviewSpendSummary(model: model, providerCount: scopes.spend.count)
        let menu = controller.makeMenu()
        controller.menuWillOpen(menu)
        defer { controller.menuDidClose(menu) }
        let ids = menu.items.compactMap { $0.representedObject as? String }
        let overviewRows = ids.filter { $0.hasPrefix("overviewRow-") }

        #expect(scopes.visible.count == 6)
        #expect(!scopes.visible.contains(hiddenProvider.instanceID))
        #expect(scopes.spend == enabledRoster)
        #expect(duplicateScopes.spend == enabledRoster)
        #expect(Set(overviewRows) == Set(scopes.visible.map { "overviewRow-\($0.rawValue)" }))
        #expect(overviewRows.count == 6)
        let chartIndex = try #require(ids.firstIndex(of: "overviewTokenTrend"))
        let summaryIndex = try #require(ids.firstIndex(of: "overviewSpendSummary"))
        #expect(chartIndex < summaryIndex)
        #expect(ids[chartIndex..<summaryIndex].filter { $0.hasPrefix("overviewRow-") } == overviewRows)
        #expect(ids.contains("overviewShareStats"))
        let shareItem = try #require(menu.items.first {
            ($0.representedObject as? String) == "overviewShareStats"
        })
        #expect(shareItem.title == "Share Usage Snapshot…")
        #expect(shareItem.image != nil)
        #expect(shareItem.action == #selector(StatusItemController.presentOverviewShareStats))
        #expect(Set(model.groups.first?.providers.map(\.provider) ?? []) == Set(pricedProviders.map(\.instanceID)))
        #expect(abs((model.groups.first?.totalCost ?? -1) - 85) < 1e-9)
        #expect(summary.primarySpendText == "~$85.00")
        #expect(summary.providerCoverageText == "3 of 7 subscriptions have spend")
        #expect(summary.isPartial)
    }

    @Test
    func `overview spend follows the inline display preference`() throws {
        for (style, enabled) in [
            (CostSummaryDisplayStyle.inlineSummary, true),
            (.both, true),
            (.costSubmenu, false),
        ] {
            let result = try self.overviewSpendSummaryIsPresent(style: style, costUsageEnabled: true)
            #expect(result == enabled, "Unexpected Overview spend visibility for \(style.rawValue)")
        }

        #expect(try !self.overviewSpendSummaryIsPresent(style: .both, costUsageEnabled: false))
    }

    @Test
    func `pre-publication overview trend qualifies visible pi while respecting hidden sources`() throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.costUsageEnabled = true
        enableTestProviders([.codex, .pi], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date()
        let components = settings.costUsageBucketCalendar.dateComponents([.year, .month, .day], from: now)
        let day = try String(
            format: "%04d-%02d-%02d",
            #require(components.year),
            #require(components.month),
            #require(components.day))
        store._setTokenSnapshotForTesting(CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 1,
            last30DaysTokens: 100,
            last30DaysCostUSD: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                CostUsageDailyReport.Entry(
                    date: day,
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now), provider: .codex)

        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        #expect(controller.overviewSpendSubscriptionCount(providers: [.codex, .pi]) == 1)
        let visibleModel = controller.overviewSpendDashboardModel(
            providers: [.codex, .pi],
            includeOverviewTrend: true,
            now: now)
        let visibleTrend = try #require(visibleModel.overviewTrend)
        #expect(visibleTrend.providers == [.codex, .pi])
        #expect(visibleTrend.week.total == .init(value: 100, isPartial: true))

        settings.spendDashboardHiddenSourceIDs = ["pi"]
        let hiddenModel = controller.overviewSpendDashboardModel(
            providers: [.codex, .pi],
            includeOverviewTrend: true,
            now: now)
        #expect(hiddenModel.overviewTrend == nil)
    }

    @Test
    func `overview shows token chart when pi is the only included source`() throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = .codex
        settings.mergedMenuLastSelectedWasOverview = true
        settings.costSummaryDisplayStyle = .both
        settings.costUsageEnabled = true
        settings.spendDashboardHiddenSourceIDs = ["codex"]
        enableTestProviders([.codex, .pi], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date()
        let components = settings.costUsageBucketCalendar.dateComponents([.year, .month, .day], from: now)
        let day = try String(
            format: "%04d-%02d-%02d",
            #require(components.year),
            #require(components.month),
            #require(components.day))
        let piSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 150,
            sessionCostUSD: 1.5,
            last30DaysTokens: 150,
            last30DaysCostUSD: 1.5,
            costProvenance: .listPriceEstimate,
            daily: [
                CostUsageDailyReport.Entry(
                    date: day,
                    inputTokens: 100,
                    outputTokens: 50,
                    totalTokens: 150,
                    requestCount: 1,
                    costUSD: 1.5,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        let piInput = SpendDashboardModel.ProviderInput(
            id: "pi",
            provider: .pi,
            displayName: "Pi",
            snapshot: piSnapshot,
            sourceKind: .localHistory)
        store.spendDashboardPublication = SpendDashboardPublication(
            revision: 1,
            generation: 1,
            configuration: SpendDashboardSource.configuration(settings: settings, store: store),
            loadedAt: now,
            isRefreshing: false,
            inputs: [piInput],
            sources: [
                SpendSourcePublication(
                    id: "codex",
                    provider: .codex,
                    displayName: "Codex",
                    role: .subscription,
                    state: .available),
                SpendSourcePublication(
                    id: "pi",
                    provider: .pi,
                    displayName: "Pi",
                    role: .localHistory,
                    state: .available),
            ])

        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        #expect(controller.overviewSpendSubscriptionCount(providers: [.codex, .pi]) == 0)
        let menu = controller.makeMenu()
        controller.menuWillOpen(menu)
        defer { controller.menuDidClose(menu) }
        let ids = menu.items.compactMap { $0.representedObject as? String }
        #expect(ids.contains("overviewTokenTrend"))
        #expect(!ids.contains("overviewSpendSummary"))
        #expect(!ids.contains("overviewShareStats"))
    }

    @Test
    func `published unavailable pi history qualifies overview totals while honoring hidden and empty states`()
        throws
    {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.costUsageEnabled = true
        enableTestProviders([.codex, .pi], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date()
        let components = settings.costUsageBucketCalendar.dateComponents([.year, .month, .day], from: now)
        let day = try String(
            format: "%04d-%02d-%02d",
            #require(components.year),
            #require(components.month),
            #require(components.day))
        let codexInput = SpendDashboardModel.ProviderInput(
            id: "codex",
            provider: .codex,
            displayName: "Codex",
            snapshot: CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 1,
                last30DaysTokens: 100,
                last30DaysCostUSD: 1,
                costProvenance: .listPriceEstimate,
                daily: [
                    .init(
                        date: day,
                        inputTokens: 60,
                        outputTokens: 40,
                        totalTokens: 100,
                        requestCount: 1,
                        costUSD: 1,
                        modelsUsed: ["test-model"],
                        modelBreakdowns: nil),
                ],
                updatedAt: now))
        let config = SpendDashboardSource.configuration(settings: settings, store: store)

        // Unavailable visible Pi qualifies Codex's 100 as ~100 and surfaces Pi in the legend.
        let unavailablePub = SpendDashboardPublication(
            revision: 1,
            generation: 1,
            configuration: config,
            loadedAt: now,
            isRefreshing: false,
            inputs: [codexInput],
            sources: [
                SpendSourcePublication(
                    id: "codex", provider: .codex, displayName: "Codex", role: .subscription, state: .available),
                SpendSourcePublication(
                    id: "pi", provider: .pi, displayName: "Pi", role: .localHistory, state: .unavailable),
            ])
        let unavailableTrend = try #require(unavailablePub.model(
            requestedDays: 30,
            now: now,
            calendar: settings.costUsageBucketCalendar,
            preferredCurrencyCode: settings.preferredCurrencyCode,
            includeOverviewTrend: true,
            providerScope: [.codex, .pi]).overviewTrend)
        #expect(unavailableTrend.providers == [.codex, .pi])
        #expect(unavailableTrend.week.total == .init(value: 100, isPartial: true))

        // Hidden Pi stays excluded and keeps Codex exact.
        let hiddenTrend = try #require(unavailablePub.model(
            requestedDays: 30,
            now: now,
            calendar: settings.costUsageBucketCalendar,
            preferredCurrencyCode: settings.preferredCurrencyCode,
            hiddenSourceIDs: ["pi"],
            includeOverviewTrend: true,
            providerScope: [.codex, .pi]).overviewTrend)
        #expect(hiddenTrend.providers == [.codex])
        #expect(hiddenTrend.week.total == .init(value: 100, isPartial: false))

        // Confirmed-empty Pi stays excluded and keeps Codex exact.
        let emptyPub = SpendDashboardPublication(
            revision: 2,
            generation: 2,
            configuration: config,
            loadedAt: now,
            isRefreshing: false,
            inputs: [codexInput],
            sources: [
                SpendSourcePublication(
                    id: "codex", provider: .codex, displayName: "Codex", role: .subscription, state: .available),
                SpendSourcePublication(
                    id: "pi", provider: .pi, displayName: "Pi", role: .localHistory, state: .confirmedEmpty),
            ])
        let emptyTrend = try #require(emptyPub.model(
            requestedDays: 30,
            now: now,
            calendar: settings.costUsageBucketCalendar,
            preferredCurrencyCode: settings.preferredCurrencyCode,
            includeOverviewTrend: true,
            providerScope: [.codex, .pi]).overviewTrend)
        #expect(emptyTrend.providers == [.codex])
        #expect(emptyTrend.week.total == .init(value: 100, isPartial: false))
    }

    @Test
    func `overview shows cached token chart when visible quota rows are error-only`() throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = .codex
        settings.mergedMenuLastSelectedWasOverview = true
        settings.mergedOverviewSelectedProviders = [.claude]
        settings.costSummaryDisplayStyle = .both
        settings.costUsageEnabled = true
        enableTestProviders([.codex, .claude], settings: settings)

        let now = Date()
        let components = settings.costUsageBucketCalendar.dateComponents([.year, .month, .day], from: now)
        let day = try String(
            format: "%04d-%02d-%02d",
            #require(components.year),
            #require(components.month),
            #require(components.day))
        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        store._setErrorForTesting("Claude unavailable", provider: .claude)
        store._setTokenSnapshotForTesting(CostUsageTokenSnapshot(
            sessionTokens: 300,
            sessionCostUSD: 1.5,
            last30DaysTokens: 300,
            last30DaysCostUSD: 1.5,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: day,
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    requestCount: 2,
                    costUSD: 1.5,
                    modelsUsed: ["gpt-5"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now), provider: .codex)

        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        let menu = try #require(controller.mergedMenu)
        controller.menuWillOpen(menu)
        defer { controller.menuDidClose(menu) }

        let ids = menu.items.compactMap { $0.representedObject as? String }
        #expect(ids.contains("overviewTokenTrend"))
        #expect(!menu.items.contains { $0.title == L("No overview data available.") })
    }

    @Test
    func `cached overview menu and switcher tab refresh when reporting midnight crosses`() throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = .codex
        settings.mergedMenuLastSelectedWasOverview = true
        settings.costSummaryDisplayStyle = .both
        settings.costUsageEnabled = true
        settings.costUsageBucketTimeZoneIdentifier = "UTC"
        enableTestProviders([.codex, .claude], settings: settings)

        let iso = ISO8601DateFormatter()
        let dec27 = try #require(iso.date(from: "2026-12-27T23:55:00Z"))
        let dec28 = try #require(iso.date(from: "2026-12-28T00:05:00Z"))
        var currentNow = dec27

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        // Only Dec 28 is covered (1-day scan), so on Dec 27 Overview renders with no token chart.
        store._setTokenSnapshotForTesting(CostUsageTokenSnapshot(
            sessionTokens: 200,
            sessionCostUSD: 1,
            last30DaysTokens: 200,
            last30DaysCostUSD: 1,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-12-28",
                    inputTokens: 120,
                    outputTokens: 80,
                    totalTokens: 200,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: dec28), provider: .codex)

        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }
        controller.overviewNow = { currentNow }

        let menu = try #require(controller.mergedMenu)
        controller.menuWillOpen(menu)
        #expect(!menu.items.contains { ($0.representedObject as? String) == "overviewTokenTrend" })
        #expect(!controller.overviewReportingDayChanged(in: menu))

        // Warm sibling tabs and switch to Codex so the chart-less Dec 27 Overview stays parked in cache.
        controller.warmMergedSwitcherSiblingContent(in: menu)
        let enabled = store.enabledFirstPartyProvidersForDisplay()
        let codexContext = controller.menuUpdateContext(
            selection: .provider(.codex),
            enabledProviders: enabled,
            liveMenu: menu)
        controller.updateMenuContentPreservingSwitcher(menu, context: codexContext)
        let cachedOverview = try #require(controller.mergedSwitcherContentCaches[ObjectIdentifier(menu)]?[.overview])

        currentNow = dec28
        #expect(controller.reusableMergedSwitcherContent(
            for: .overview,
            in: menu,
            menuWidth: cachedOverview.menuWidth,
            codexAccountDisplay: cachedOverview.codexAccountDisplay,
            tokenAccountDisplay: cachedOverview.tokenAccountDisplay) == nil)

        // Switching back to Overview on Dec 28 rebuilds and renders the Dec 28 chart.
        let overviewContext = controller.menuUpdateContext(
            selection: .overview,
            enabledProviders: enabled,
            liveMenu: menu)
        controller.updateMenuContentPreservingSwitcher(menu, context: overviewContext)
        #expect(menu.items.contains { ($0.representedObject as? String) == "overviewTokenTrend" })
        controller.menuDidClose(menu)

        // Closing on Dec 28 and reopening on Dec 29 refreshes the cached menu via reporting-day change.
        currentNow = try #require(iso.date(from: "2026-12-29T00:05:00Z"))
        #expect(!controller.menuNeedsRefresh(menu))
        #expect(controller.overviewReportingDayChanged(in: menu))
        controller.menuWillOpen(menu)
        controller.menuDidClose(menu)
        #expect(!controller.overviewReportingDayChanged(in: menu))

        // Under Los Angeles reporting, crossing UTC midnight (16:00 PST, same LA date) also marks
        // cached Overview stale so UTC-feed tooltips (e.g. OpenRouter) refresh cleanly.
        settings.costUsageBucketTimeZoneIdentifier = "America/Los_Angeles"
        currentNow = try #require(iso.date(from: "2026-12-29T23:55:00Z"))
        controller.menuWillOpen(menu)
        controller.menuDidClose(menu)
        #expect(!controller.overviewReportingDayChanged(in: menu))

        currentNow = try #require(iso.date(from: "2026-12-30T00:05:00Z"))
        #expect(controller.overviewReportingDayChanged(in: menu))
    }

    private func overviewSpendSummaryIsPresent(
        style: CostSummaryDisplayStyle,
        costUsageEnabled: Bool) throws -> Bool
    {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = .codex
        settings.mergedMenuLastSelectedWasOverview = true
        settings.costSummaryDisplayStyle = style
        settings.costUsageEnabled = costUsageEnabled

        enableTestProviders([.codex, .claude], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date()
        let components = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let year = try #require(components.year)
        let month = try #require(components.month)
        let dayOfMonth = try #require(components.day)
        let day = String(format: "%04d-%02d-%02d", year, month, dayOfMonth)
        store._setTokenSnapshotForTesting(CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 1,
            last30DaysTokens: 100,
            last30DaysCostUSD: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                CostUsageDailyReport.Entry(
                    date: day,
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now), provider: .codex)

        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        let menu = controller.makeMenu()
        controller.menuWillOpen(menu)
        let hasSpendSummary = menu.items.contains {
            ($0.representedObject as? String) == "overviewSpendSummary"
        }
        let hasShareAction = menu.items.contains {
            ($0.representedObject as? String) == "overviewShareStats"
        }
        #expect(hasShareAction == hasSpendSummary)
        return hasSpendSummary
    }
}
