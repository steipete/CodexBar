#if canImport(JavaScriptCore)
import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
@Suite(.serialized, UserPluginRegistryFixtures())
struct PluginSwitcherGaugeColorTests {
    private static let pluginSource = """
    defineProvider({
      id: "accent-meter",
      name: "Accent Meter",
      icon: { monogram: "AM", tint: "#336699" },
      endpoints: ["https://accent.example"],
      settings: [],
      fetchUsage() { return { primary: { usedPercent: 12 } }; },
    });
    """

    @Test
    func `plugin switcher gauge uses the manifest tint and config accent override`() throws {
        defer { ProviderAccentPalette._test_reset() }
        let fixture = try UserProviderPluginTests.Fixture()
        defer { fixture.remove() }
        _ = try fixture.write(name: "accent.js", source: Self.pluginSource)
        let plugin = try #require(UserProviderPluginRegistry.refresh(
            loader: fixture.loader(transport: UserProviderPluginTests.RecordingTransport(responseJSON: "{}")))
            .first?.plugin)
        let view = Self.switcher(plugin: plugin)
        let tint = try #require(ProviderColor(hexString: "#336699"))
        let initial = view._test_quotaIndicatorColors()
        #expect(initial.count == 2)
        #expect(initial.last == Self.nsColor(tint))
        #expect(initial.first == Self.nsColor(ProviderAccentPalette.color(for: .codex)))

        ProviderAccentPalette.apply(config: CodexBarConfig(providers: [
            ProviderConfig(id: plugin.manifest.id, accentColor: "#FF0000"),
        ]))
        #expect(ProviderAccentPalette.color(for: plugin) == ProviderColor(hex: 0xFF0000))
        view.updateQuotaIndicators()
        let updated = view._test_quotaIndicatorColors()
        #expect(updated.last == Self.nsColor(ProviderColor(hex: 0xFF0000)))
        #expect(updated.first == Self.nsColor(ProviderAccentPalette.color(for: .codex)))
    }

    @Test
    func `plugin segment uses its manifest tint without a registry lookup`() throws {
        defer { ProviderAccentPalette._test_reset() }
        let fixture = try UserProviderPluginTests.Fixture()
        defer { fixture.remove() }
        let plugin = try fixture.loader(transport: UserProviderPluginTests.RecordingTransport(responseJSON: "{}"))
            .load(fileURL: fixture.write(name: "accent.js", source: Self.pluginSource))
        let view = Self.switcher(plugin: plugin)
        #expect(UserProviderPluginRegistry.plugin(for: plugin.manifest.id) == nil)
        let tint = try #require(ProviderColor(hexString: "#336699"))
        #expect(view._test_quotaIndicatorColors().last == Self.nsColor(tint))
    }

    @Test
    func `plugin switcher does not retain plugin runtime and still honors overrides`() throws {
        defer { ProviderAccentPalette._test_reset() }
        let fixture = try UserProviderPluginTests.Fixture()
        defer { fixture.remove() }
        let pluginID = try #require(ProviderInstanceID(rawValue: "accent-meter"))
        weak var retainedRuntime: ProviderPluginRuntime?
        let view: ProviderSwitcherView
        do {
            let plugin = try fixture.loader(transport: UserProviderPluginTests.RecordingTransport(responseJSON: "{}"))
                .load(fileURL: fixture.write(name: "accent.js", source: Self.pluginSource))
            retainedRuntime = plugin.runtime
            view = Self.switcher(plugin: plugin)
        }
        #expect(retainedRuntime == nil)
        let tint = try #require(ProviderColor(hexString: "#336699"))
        #expect(view._test_quotaIndicatorColors().last == Self.nsColor(tint))

        ProviderAccentPalette.apply(config: CodexBarConfig(providers: [
            ProviderConfig(id: pluginID, accentColor: "#FF0000"),
        ]))
        view.updateQuotaIndicators()
        #expect(view._test_quotaIndicatorColors().last == Self.nsColor(ProviderColor(hex: 0xFF0000)))
    }

    @Test
    func `saved accent is recovered when plugin discovery loads a retained config record`() throws {
        defer { ProviderAccentPalette._test_reset() }
        let fixture = try UserProviderPluginTests.Fixture()
        defer { fixture.remove() }
        let unavailableRaw = Data("""
        {
          "version": 1,
          "providers": [
            { "id": "accent-meter", "enabled": true, "accentColor": "#FF0000" }
          ]
        }
        """.utf8)
        let opaqueRaw = Data("""
        {
          "version": 1,
          "providers": [
            { "id": "accent-meter", "enabled": true, "accentColor": "#FF0000", "futureField": 1 }
          ]
        }
        """.utf8)
        let unavailableConfig = try CodexBarConfig.decode(from: unavailableRaw)
        let opaqueConfig = try CodexBarConfig.decode(from: opaqueRaw)
        let pluginID = try #require(ProviderInstanceID(rawValue: "accent-meter"))
        #expect(unavailableConfig.providers.isEmpty)
        #expect(opaqueConfig.providers.isEmpty)
        #expect(ProviderAccentColors.overrides(in: unavailableConfig).isEmpty)
        #expect(ProviderAccentColors.overrides(in: opaqueConfig).isEmpty)

        _ = try fixture.write(name: "accent.js", source: Self.pluginSource)
        let plugin = try #require(UserProviderPluginRegistry.refresh(
            loader: fixture.loader(transport: UserProviderPluginTests.RecordingTransport(responseJSON: "{}")))
            .first?.plugin)
        #expect(unavailableConfig.providers.isEmpty)
        #expect(opaqueConfig.providers.isEmpty)
        #expect(ProviderAccentColors.overrides(in: unavailableConfig)[pluginID] == ProviderColor(hex: 0xFF0000))
        #expect(ProviderAccentColors.overrides(in: opaqueConfig)[pluginID] == ProviderColor(hex: 0xFF0000))

        ProviderAccentPalette.apply(config: unavailableConfig)
        let view = Self.switcher(plugin: plugin)
        #expect(ProviderAccentPalette.color(for: plugin) == ProviderColor(hex: 0xFF0000))
        #expect(view._test_quotaIndicatorColors().last == Self.nsColor(ProviderColor(hex: 0xFF0000)))
    }

    private static func switcher(plugin: UserProviderPlugin) -> ProviderSwitcherView {
        ProviderSwitcherView(
            providers: [.codex],
            pluginProviders: [plugin],
            selected: .provider(.codex),
            includesOverview: false,
            width: 240,
            showsIcons: false,
            iconProvider: { _ in NSImage(size: NSSize(width: 16, height: 16)) },
            weeklyRemainingProvider: { _ in 75 },
            onSelect: { _ in })
    }

    private static func nsColor(_ color: ProviderColor) -> NSColor {
        NSColor(deviceRed: color.red, green: color.green, blue: color.blue, alpha: 1)
    }
}
#endif
