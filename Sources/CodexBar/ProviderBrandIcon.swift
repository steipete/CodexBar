import AppKit
import CodexBarCore

@MainActor
enum ProviderBrandIcon {
    enum Style: Hashable {
        case monochrome
        case brand
    }

    private static let size = NSSize(width: 18, height: 18)
    private static var cache: [Style: [UsageProvider: NSImage]] = [:]
    private static var pluginCache: [String: NSImage] = [:]

    static func image(for provider: UsageProvider, style: Style = .monochrome) -> NSImage? {
        if let cached = self.cache[style]?[provider] {
            return cached
        }

        // Only curated assets have reliable colors. Otherwise reuse the adaptive template.
        let image: NSImage
        if style == .brand {
            guard let resolved = self.brandImage(for: provider) ?? self.image(for: provider) else { return nil }
            image = resolved
        } else {
            let name = ProviderDescriptorRegistry.descriptor(for: provider).branding.iconResourceName
            guard let url = codexBarResourceBundle.url(forResource: name, withExtension: "svg"),
                  let template = NSImage(contentsOf: url) else { return nil }
            template.size = self.size
            template.isTemplate = true
            image = template
        }
        self.cache[style, default: [:]][provider] = image
        return image
    }

    private static func brandImage(for provider: UsageProvider) -> NSImage? {
        let name = "Brand-ProviderIcon-" + provider.rawValue
        for ext in ["svg", "png"] {
            if let url = codexBarResourceBundle.url(forResource: name, withExtension: ext),
               let image = NSImage(contentsOf: url)
            {
                image.size = self.size
                image.isTemplate = false
                return image
            }
        }
        return nil
    }

    /// The plugin's validated SVG as a template image, or nil when it has none or it does not decode.
    static func image(for plugin: UserProviderPlugin) -> NSImage? {
        guard let svg = plugin.manifest.icon.svg else { return nil }
        if let cached = self.pluginCache[svg] { return cached }
        guard let source = NSImage(data: Data(svg.utf8)),
              source.size.width.isFinite, source.size.height.isFinite,
              source.size.width > 0, source.size.height > 0,
              source.size.width <= CGFloat(ProviderPluginIconSVG.maximumCanvasDimension),
              source.size.height <= CGFloat(ProviderPluginIconSVG.maximumCanvasDimension),
              let bitmap = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: 32,
                  pixelsHigh: 32,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        let scale = 32 / max(source.size.width, source.size.height)
        guard scale.isFinite else { return nil }
        source.size = NSSize(width: source.size.width * scale, height: source.size.height * scale)
        let rect = NSRect(
            x: (32 - source.size.width) / 2,
            y: (32 - source.size.height) / 2,
            width: source.size.width,
            height: source.size.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.clear(NSRect(x: 0, y: 0, width: 32, height: 32))
        source.draw(in: rect)
        bitmap.size = NSSize(width: 16, height: 16)
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        image.isTemplate = true
        // Every plugin raster is a fixed 16pt/32px template; key the evaluated SVG, which may vary by engine.
        if self.pluginCache.count >= 64 { self.pluginCache.removeAll(keepingCapacity: true) }
        self.pluginCache[svg] = image
        return image
    }

    static func resetCacheForTesting() {
        self.cache.removeAll()
        self.pluginCache.removeAll()
    }
}
