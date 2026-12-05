import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct GrokBuildCLIAliasTests {
    @Test
    func `menu adopts Grok Build while retaining Cursor plan and quota names`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let metadata = try #require(ProviderDefaults.metadata[.cursor])
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 42,
                windowMinutes: 10080,
                resetsAt: now.addingTimeInterval(172_800),
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 35,
                windowMinutes: 10080,
                resetsAt: now.addingTimeInterval(172_800),
                resetDescription: nil),
            tertiary: RateWindow(
                usedPercent: 58,
                windowMinutes: 10080,
                resetsAt: now.addingTimeInterval(172_800),
                resetDescription: nil),
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .cursor, accountEmail: nil, accountOrganization: nil, loginMethod: "Cursor Pro"))
        let model = UsageMenuCardView.Model.make(.init(
            provider: .cursor,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: "Cursor Pro"),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            now: now))
        #expect(model.providerName == "Grok Build")
        #expect(model.planText == "Cursor Pro")
        #expect(model.metrics.map(\.title) == ["Total", "Cursor", "Third Party"])
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_GROK_BUILD_PROOF_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for before in [true, false] {
            var rendered = model
            if before { rendered.providerName = "Cursor" }
            for dark in [false, true] {
                let hosting = NSHostingView(rootView: VStack(alignment: .leading, spacing: 8) {
                    Text(before ? "Before (reconstructed synthetic baseline)" : "After (synthetic fixture)")
                        .font(.caption)
                    UsageMenuCardView(model: rendered, width: 360)
                }
                .padding(12)
                .background(dark ? Color.black : Color.white)
                .environment(\.colorScheme, dark ? .dark : .light))
                let appAppearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
                hosting.appearance = appAppearance
                var bitmap: NSBitmapImageRep?
                appAppearance.performAsCurrentDrawingAppearance {
                    hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
                    hosting.layoutSubtreeIfNeeded()
                    bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
                    if let bitmap { hosting.cacheDisplay(in: hosting.bounds, to: bitmap) }
                }
                let png = try #require(bitmap?.representation(using: .png, properties: [:]))
                let phase = before ? "before" : "after"
                let appearance = dark ? "dark" : "light"
                try png.write(to: directory.appendingPathComponent("5294-\(phase)-\(appearance).png"))
            }
        }
    }

    @Test(arguments: ["cursor", "grok-build", "grokbuild", "GROK-BUILD", "GrokBuild"])
    func `Grok Build CLI names select the cursor provider`(name: String) {
        #expect(ProviderSelection(argument: name)?.asList == [.cursor])
    }

    @Test
    func `Grok Build aliases do not change the provider id or CLI name`() {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .cursor)
        #expect(UsageProvider.cursor.rawValue == "cursor")
        #expect(descriptor.cli.name == "cursor")
        #expect(descriptor.cli.aliases == ["grok-build", "grokbuild"])
        #expect(ProviderDescriptorRegistry.cliNameMap["grok-build"] == .cursor)
        #expect(ProviderDescriptorRegistry.cliNameMap["grokbuild"] == .cursor)
    }

    @Test
    func `Grok Build aliases stay separate from the Grok provider`() {
        #expect(ProviderSelection(argument: "grok")?.asList == [.grok])
        #expect(ProviderSelection(argument: "grok-build")?.asList != [.grok])
    }

    @Test(arguments: ["grok-build", "Grok Build", "cursor"])
    func `provider search finds Grok Build by alias, name, and id`(query: String) {
        #expect(ProvidersPane.filteredProviders(
            [.codex, .cursor],
            query: query,
            displayName: { ProviderDescriptorRegistry.descriptor(for: $0).metadata.displayName }) == [.cursor])
    }
}
