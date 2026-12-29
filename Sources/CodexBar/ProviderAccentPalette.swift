import CodexBarCore
import Foundation

/// Resolved provider accent colors for the running app.
///
/// The helpers that color menu cards, charts, and switcher tabs are static and only receive a
/// provider, so the resolved map lives here instead of threading `SettingsStore` into each of them.
/// Some of those helpers are `nonisolated`, so a lock guards the map instead of an actor.
///
/// `SettingsStore` refreshes the palette whenever the config changes, from any origin: a settings
/// edit, an external edit to `~/.codexbar/config.json`, or an inbound iCloud sync.
enum ProviderAccentPalette {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var overrides: [ProviderInstanceID: ProviderColor] = [:]

    /// Refreshes the palette from the config and mirrors it to the App Group for the widget.
    /// Returns true when the mirrored copy changed, so the caller can reload widget timelines.
    ///
    /// The mirror always runs, never only when the in-memory map moves. The in-memory map starts
    /// empty at launch, so gating on it would leave a stale color in the App Group after someone
    /// edits the config file while the app is closed.
    @MainActor
    @discardableResult
    static func apply(config: CodexBarConfig) -> Bool {
        let resolved = ProviderAccentColors.overrides(in: config)
        self.lock.lock()
        self.overrides = resolved
        self.lock.unlock()
        // A test process can open the real App Group suite on a developer's Mac, so a test config
        // would otherwise overwrite the colors that developer actually uses.
        guard !SettingsStore.isRunningTests else { return false }
        return ProviderAccentColors.mirrorToSharedDefaults(resolved)
    }

    /// The user override for a provider, or nil when the provider keeps its shipped color.
    static func override(for provider: UsageProvider) -> ProviderColor? {
        self.override(for: provider.instanceID)
    }

    private static func override(for instanceID: ProviderInstanceID) -> ProviderColor? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.overrides[instanceID]
    }

    /// The color to paint with: the user override when one exists, otherwise the shipped brand color.
    static func color(for provider: UsageProvider) -> ProviderColor {
        self.override(for: provider) ?? ProviderDescriptorRegistry.descriptor(for: provider).branding.color
    }

    /// The manifest icon tint for a user plugin, or the neutral fallback when unparsable.
    static func manifestColor(for plugin: UserProviderPlugin) -> ProviderColor {
        ProviderColor(hexString: plugin.manifest.icon.tint) ?? ProviderColor(hex: 0x6B7280)
    }

    /// The accent for a user plugin: the config override when set, otherwise the manifest icon tint.
    static func color(for plugin: UserProviderPlugin) -> ProviderColor {
        self.color(forPluginID: plugin.manifest.id, manifestTint: self.manifestColor(for: plugin))
    }

    /// The accent for a plugin ID: the config override when set, otherwise the manifest tint.
    static func color(forPluginID id: ProviderInstanceID, manifestTint: ProviderColor) -> ProviderColor {
        self.override(for: id) ?? manifestTint
    }

    static func _test_reset() {
        self.lock.lock()
        self.overrides = [:]
        self.lock.unlock()
    }
}
