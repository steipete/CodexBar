import AppKit
import SwiftUI
import XCTest
@testable import CodexBar
@testable import CodexBarCore

@MainActor
final class MenuLayoutScreenshotRenderTests: XCTestCase {
    private static let width: CGFloat = 320
    private static let now = Date(timeIntervalSince1970: 1_782_000_000)
    static func accessibilityText(_ element: Any, depth: Int = 0) -> String {
        guard depth < 30, let accessible = element as? NSObject else { return "" }
        // SwiftUI nodes implement these public selectors without adopting the full NSAccessibility protocol.
        let fields = [
            #selector(NSAccessibilityProtocol.accessibilityRole),
            #selector(NSAccessibilityProtocol.accessibilityLabel),
            #selector(NSAccessibilityProtocol.accessibilityValue),
            #selector(NSAccessibilityProtocol.accessibilityValueDescription),
            #selector(NSAccessibilityProtocol.accessibilityHelp),
        ].compactMap { selector in
            self.accessibilityProperty(accessible, selector: selector).map { String(describing: $0) }
        }.joined(separator: " | ")
        let children = self.accessibilityProperty(
            accessible, selector: #selector(NSAccessibilityProtocol.accessibilityChildren)) as? [Any] ?? []
        return ([fields] + children.map {
            self.accessibilityText($0, depth: depth + 1)
        }).joined(separator: "\n")
    }

    private static func accessibilityProperty(_ element: NSObject, selector: Selector) -> Any? {
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue()
    }

    private static func cardModel(for account: ProviderAccountUsageSnapshot) -> UsageMenuCardView.Model? {
        guard let metadata = ProviderDefaults.metadata[.claude] else { return nil }
        return UsageMenuCardView.Model.make(.init(
            provider: .claude,
            metadata: metadata,
            snapshot: account.snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: account.displayLabel, plan: nil),
            planOverride: .label(account.isActive ? L("Active") : L("Switch Account...")),
            isRefreshing: false,
            lastError: account.error,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            now: self.now))
    }

    @ViewBuilder
    private static func compactPreview(
        accounts: [ProviderAccountUsageSnapshot], healthyTailExpanded: Bool = false) -> some View
    {
        let plan = AccountMenuLayoutPlanner.plan(accounts: accounts, healthyTailExpanded: healthyTailExpanded)
        let accountsByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let progressColor = UsageMenuCardView.Model.progressColor(for: .claude)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(plan.rows.enumerated()), id: \.offset) { index, row in
                switch row {
                case let .card(accountID):
                    if let account = accountsByID[accountID], let model = self.cardModel(for: account) {
                        UsageMenuCardView(model: model, width: self.width)
                        if index < plan.rows.count - 1 {
                            Divider().padding(.horizontal, 10)
                        }
                    }
                case let .compact(compactRow):
                    MenuCardCompactAccountRowView(
                        model: MenuCardCompactAccountRowView.Model(
                            row: compactRow,
                            resetTimeDisplayStyle: .countdown,
                            now: Self.now),
                        progressColor: progressColor,
                        width: self.width)
                case let .collapsedHealthy(count):
                    MenuCardCollapsedAccountsRowView(count: count, width: self.width)
                case .collapseHealthy:
                    MenuCardCollapsedAccountsRowView(count: 0, width: self.width, isExpanded: true)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private static func pngData(for view: AnyView) -> Data? {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .darkAqua)
        return self.pngData(hosting: hosting)
    }

    static func pngData(hosting: NSHostingView<AnyView>) -> Data? {
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return nil }
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0)
        else { return nil }
        representation.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: representation) else { return nil }
        hosting.displayIgnoringOpacity(hosting.bounds, in: context)
        return representation.representation(using: .png, properties: [:])
    }

    func test_ampTierPaceMatchesSharedPresentation() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-20T12:00:00Z"))
        for showUsed in [false, true] {
            for (remaining, expectedDetail, orbHours, orbDetail) in [
                (18, "15% in reserve", 450, "15% in deficit"),
                (10, "25% in deficit", 675, "15% in reserve"),
            ] {
                let output = """
                Amp Example Tier: agent usage $\(remaining) of $20 remaining, \
                orb usage \(orbHours)h of 750h a1.small orb hours remaining - \
                period 2026-09-13 to 2026-10-13, resets upon renewal in 22 days
                Individual credits: $11 remaining
                """
                let snapshot = try AmpUsageParser.parse(displayText: output, now: now).toUsageSnapshot()
                let model = try UsageMenuCardView.Model.make(.init(
                    provider: .amp,
                    metadata: XCTUnwrap(ProviderDefaults.metadata[.amp]),
                    snapshot: snapshot,
                    credits: nil,
                    creditsError: nil,
                    dashboardError: nil,
                    tokenSnapshot: nil,
                    tokenError: nil,
                    account: AccountInfo(email: nil, plan: nil),
                    isRefreshing: false,
                    lastError: nil,
                    usageBarsShowUsed: showUsed,
                    resetTimeDisplayStyle: .countdown,
                    tokenCostUsageEnabled: false,
                    showOptionalCreditsAndExtraUsage: true,
                    hidePersonalInfo: true,
                    paceVisible: true,
                    usesLiveSubtitle: false,
                    now: now))
                let agent = try XCTUnwrap(model.metrics.first)
                XCTAssertEqual(agent.title, "Agent usage")
                XCTAssertEqual(agent.detailLeftText, expectedDetail)
                XCTAssertEqual(agent.pacePercent, showUsed ? 25 : 75)
                XCTAssertEqual(agent.paceOnTop, remaining == 18)
                XCTAssertEqual(agent.percent, showUsed ? Double(20 - remaining) * 5 : Double(remaining) * 5)
                let orb = try XCTUnwrap(model.metrics.last)
                XCTAssertEqual(model.metrics.count, 2)
                XCTAssertEqual(orb.title, "Orb usage")
                XCTAssertEqual(orb.detailLeftText, orbDetail)
                XCTAssertEqual(orb.pacePercent, showUsed ? 25 : 75)
                XCTAssertEqual(orb.paceOnTop, orbHours == 675)
                XCTAssertEqual(orb.percent, showUsed ? (orbHours == 675 ? 10 : 40) : (orbHours == 675 ? 90 : 60))
            }
        }
    }

    func test_ampAllowanceDisplayCleanup() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-16T12:00:00Z"))
        for (name, orbHours, expectedHours) in [
            ("sample", "732.8", "732h"), ("subhour", "0.75", "< 1h"), ("zero", "0", "0h"),
            ("agent-only", "", ""), ("legacy", "", ""),
        ] {
            let orbText = orbHours.isEmpty ? "" : "orb usage \(orbHours)h of 750h a1.small orb hours remaining"
            let tier = name == "legacy"
                ? "Amp Megawatt Subscription: 68% other usage and 97% orb usage remaining"
                : "Amp Megawatt Tier: agent usage $18.57 of $20 remaining, \(orbText)"
            let period = name == "legacy" ? "" : "period 2026-09-13 to 2026-10-13, "
            let output = """
            \(tier) - \(period)resets upon renewal in 27 days
            Individual credits: $20 remaining
            """
            let snapshot = try AmpUsageParser.parse(displayText: output, now: now).toUsageSnapshot()
            for showUsed in [false, true] {
                let model = try UsageMenuCardView.Model.make(.init(
                    provider: .amp,
                    metadata: XCTUnwrap(ProviderDefaults.metadata[.amp]),
                    snapshot: snapshot,
                    credits: nil,
                    creditsError: nil,
                    dashboardError: nil,
                    tokenSnapshot: nil,
                    tokenError: nil,
                    account: AccountInfo(email: nil, plan: nil),
                    isRefreshing: false,
                    lastError: nil,
                    usageBarsShowUsed: showUsed,
                    resetTimeDisplayStyle: .countdown,
                    tokenCostUsageEnabled: false,
                    showOptionalCreditsAndExtraUsage: true,
                    hidePersonalInfo: true,
                    paceVisible: true,
                    usesLiveSubtitle: false,
                    now: now))
                XCTAssertEqual(model.metrics.first?.title, name == "legacy" ? "Other usage" : "Agent usage")
                XCTAssertEqual(
                    model.providerDetails.map(\.title),
                    name == "legacy" ? ["Credits"] : ["Monthly allowances", "Credits"])
                XCTAssertEqual(model.providerDetails.last?.rows.first?.label, "Individual")
                XCTAssertEqual(model.providerDetails.last?.rows.first?.value, "$20.00")
                XCTAssertEqual(model.providerDetails.last?.rows.first?.secondaryValue, "For agent and orb usage")
                if !orbHours.isEmpty {
                    XCTAssertEqual(model.providerDetails.first?.rows.last?.value, expectedHours)
                }
            }
        }
    }

    static func pngDataWithWindow(hosting: NSView) -> Data? {
        // Native List rows need a window to materialize, but it never needs to be ordered onscreen.
        let size = hosting.fittingSize
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = hosting.appearance
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)
        return representation.representation(using: .png, properties: [:])
    }
}

extension MenuLayoutScreenshotRenderTests {
    func test_renderRememberedAccountRevealProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_ACCOUNT_REVEAL_PROOF_DIR"] else {
            throw XCTSkip("Set CODEXBAR_ACCOUNT_REVEAL_PROOF_DIR for synthetic account reveal proof.")
        }
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let accounts = (1...6).map { (slot: Int) -> ProviderAccountUsageSnapshot in
            let window = RateWindow(
                usedPercent: slot == 5 ? 95 : Double(slot),
                windowMinutes: 300,
                resetsAt: Self.now.addingTimeInterval(3600),
                resetDescription: nil)
            let snapshot = UsageSnapshot(primary: window, secondary: nil, updatedAt: Self.now)
            return ProviderAccountUsageSnapshot(
                id: ProviderAccountIdentity(source: "synthetic", opaqueID: String(slot)),
                provider: .claude,
                displayLabel: "Account \(slot)",
                isActive: slot == 1,
                canActivate: slot != 1,
                snapshot: snapshot,
                error: nil,
                sourceLabel: "synthetic")
        }
        var session = MenuSessionCoordinator<String>()
        session.toggleHealthyTail(for: .claude)
        session.beginTrackingSession("menu")
        session.endTrackingSession("menu")
        let reopened = session.expandedHealthyTailProviders.contains(.claude)
        XCTAssertTrue(reopened)
        session.toggleHealthyTail(for: .claude)
        let collapsed = session.expandedHealthyTailProviders.contains(.claude)
        XCTAssertFalse(collapsed)
        for (name, expanded) in [("before", false), ("after", reopened), ("collapsed", collapsed)] {
            let view = AnyView(Self.compactPreview(
                accounts: accounts, healthyTailExpanded: expanded))
            let png = try XCTUnwrap(Self.pngData(for: view))
            try png.write(to: directory.appendingPathComponent("account-reveal-\(name).png"))
        }
    }

    func test_renderQuotaWarningEditorProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_LAYOUT_OVERRIDE_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_LAYOUT_OVERRIDE_SCREENSHOT_DIR to render the quota editor proof.")
        }
        let settings = testSettingsStore(
            suiteName: "MenuLayoutScreenshotRenderTests-quota-editor",
            userDefaults: InMemoryUserDefaults(),
            config: testConfigWithAllProvidersDisabled())
        settings.quotaWarningNotificationsEnabled = true
        settings.setQuotaWarningOverride(provider: .claude, window: .session, thresholds: [70, 30], enabled: true)
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            for dark in [false, true] {
                let view = Form {
                    Section {
                        GlobalQuotaWarningSettingsView(settings: settings)
                    }
                    ProviderQuotaWarningSettingsView(provider: .claude, settings: settings)
                }
                .formStyle(.grouped)
                .frame(width: 560, height: 390)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.accessibilityEnabled, true)
                .background(Color(nsColor: .windowBackgroundColor))
                let hosting = NSHostingView(rootView: view)
                hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let png = try XCTUnwrap(Self.pngDataWithWindow(hosting: hosting))
                XCTAssertFalse(png.isEmpty)
                let appearance = dark ? "dark" : "light"
                try png.write(to: directory.appendingPathComponent("quota-editor-\(appearance).png"))
            }
        }
        XCTAssertEqual(settings.explicitQuotaWarningThresholds(provider: .claude, window: .session), [70, 30])
    }
}

extension MenuLayoutScreenshotRenderTests {
    func test_renderBalanceOnlySwitcherProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_BALANCE_SWITCHER_PROOF_DIR"] else {
            throw XCTSkip("Set CODEXBAR_BALANCE_SWITCHER_PROOF_DIR for synthetic switcher proof.")
        }
        let balance = UsageSnapshot(
            primary: RateWindow(usedPercent: 0, windowMinutes: nil, resetsAt: nil, resetDescription: "$12.00"),
            secondary: nil,
            updatedAt: Self.now)
        let quota = UsageSnapshot(
            primary: RateWindow(usedPercent: 26, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Self.now)
        let empty = UsageSnapshot(primary: nil, secondary: nil, updatedAt: Self.now)
        let snapshots: [UsageProvider: UsageSnapshot] = [.codex: quota, .moonshot: empty, .deepseek: balance]
        let switcher = ProviderSwitcherView(
            providers: [.codex, .moonshot, .deepseek],
            selected: .overview,
            includesOverview: true,
            width: Self.width,
            showsIcons: true,
            iconProvider: { ProviderBrandIcon.image(for: $0) ?? NSImage() },
            weeklyRemainingProvider: { id in
                guard let provider = id.firstPartyProvider else { return nil }
                return StatusItemController.switcherWeeklyMetricPercent(
                    for: provider, snapshot: snapshots[provider], showUsed: false)
            },
            onSelect: { _ in })
        switcher.appearance = NSAppearance(named: .aqua)
        switcher.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try XCTUnwrap(Self.pngDataWithWindow(hosting: switcher))
        try png.write(to: directory.appendingPathComponent("balance-switcher.png"))
    }

    func test_renderPluginWindowPaceProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_PLUGIN_PACE_PROOF_DIR"] else {
            throw XCTSkip("Set CODEXBAR_PLUGIN_PACE_PROOF_DIR for synthetic plugin pace proof.")
        }
        let fixture = try UserProviderPluginTests.Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let file = try fixture.write(name: "boat.js", source: """
        defineProvider({
          id: "boat", name: "Boat", endpoints: ["https://fixture.example"], settings: [],
          icon: { monogram: "BT", tint: "#336699" },
          fetchUsage() { return { primary: { usedPercent: 26 } }; },
        });
        """)
        let plugin = try fixture.loader(transport: UserProviderPluginTests.RecordingTransport(responseJSON: "{}"))
            .load(fileURL: file)
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 26,
                windowMinutes: 43200,
                resetsAt: Date().addingTimeInterval(43200 * 60 * 0.9),
                resetDescription: nil,
                title: "Monthly hours"),
            secondary: nil,
            updatedAt: Self.now)
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for showUsed in [false, true] {
            let card = UserPluginMenuCardView(
                plugin: plugin,
                snapshot: snapshot,
                error: nil,
                isRefreshing: false,
                showUsed: showUsed,
                resetStyle: .countdown,
                width: Self.width,
                onRefresh: {})
            let hosting = NSHostingView(rootView: AnyView(card
                    .tint(.blue)
                    .environment(\.colorScheme, .light)
                    .environment(\.displayScale, 2)
                    .background(Color(nsColor: .windowBackgroundColor))))
            hosting.appearance = NSAppearance(named: .aqua)
            let png = try XCTUnwrap(Self.pngDataWithWindow(hosting: hosting))
            try png.write(to: directory.appendingPathComponent("plugin-\(showUsed ? "used" : "left").png"))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
            let hasDeficitMarker = (0..<bitmap.pixelsHigh).contains { y in
                (0..<bitmap.pixelsWide).contains { x in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    return color.alphaComponent > 0.5 && color.redComponent > 0.6
                        && color.redComponent > color.greenComponent * 1.5
                        && color.redComponent > color.blueComponent * 1.5
                }
            }
            XCTAssertTrue(hasDeficitMarker, "26% consumed after 10% of the window needs a red pace marker")
        }
    }
}
