import AppKit
import CodexBarCore

enum IconRenderer {
    struct QuotaLayoutPolicy: Hashable {
        let reservesMissingSecondaryLane: Bool
        let treatsExhaustedSecondaryAsMissing: Bool

        static func provider(_ provider: UsageProvider, snapshot: UsageSnapshot? = nil) -> Self {
            let presentation = ProviderDescriptorRegistry.descriptor(for: provider).presentation
            let windows = snapshot.map { presentation.iconWindows(context: .init(
                snapshot: $0,
                secondaryOverrideWindowID: nil,
                now: $0.updatedAt)) }
            let projectedSingleWindow = snapshot?.primary?.measured == nil && windows?.primary != nil &&
                windows?.secondary == nil
            return Self(
                reservesMissingSecondaryLane: presentation.reservesMissingSecondaryIconLane && !projectedSingleWindow,
                treatsExhaustedSecondaryAsMissing: presentation.treatsExhaustedSecondaryIconWindowAsMissing)
        }

        static func style(_ style: IconStyle) -> Self {
            UsageProvider(rawValue: style.rawValue).map { self.provider($0) }
                ?? Self(reservesMissingSecondaryLane: false, treatsExhaustedSecondaryAsMissing: false)
        }
    }

    private static let creditsCap: Double = 1000
    // Render to an 18×18 pt template (36×36 px at 2×) to match the system menu bar size.
    private static let outputSize = NSSize(width: 18, height: 18)
    private static let outputScale: CGFloat = 2
    private static let canvasPx = Int(outputSize.width * outputScale)

    private struct PixelGrid {
        let scale: CGFloat

        func pt(_ px: Int) -> CGFloat {
            CGFloat(px) / self.scale
        }

        func rect(x: Int, y: Int, w: Int, h: Int) -> CGRect {
            CGRect(x: self.pt(x), y: self.pt(y), width: self.pt(w), height: self.pt(h))
        }

        func snapDelta(_ value: CGFloat) -> CGFloat {
            (value * self.scale).rounded() / self.scale
        }
    }

    private static let grid = PixelGrid(scale: outputScale)

    static func fillWidthPixels(remaining: Double, rectWidth: Int) -> Int {
        let clamped = max(0, min(remaining / 100, 1))
        return max(0, min(rectWidth, Int((CGFloat(rectWidth) * CGFloat(clamped)).rounded())))
    }

    private struct IconCacheKey: Hashable {
        let primary: Int
        let weekly: Int
        let credits: Int
        let stale: Bool
        let style: IconStyle
        let indicator: ProviderStatusIndicator
        let hideCritters: Bool
        let quotaLayoutPolicy: QuotaLayoutPolicy
    }

    private final class IconCacheStore: @unchecked Sendable {
        private var cache: [IconCacheKey: NSImage] = [:]
        private var order: [IconCacheKey] = []
        private let lock = NSLock()

        func cachedIcon(for key: IconCacheKey) -> NSImage? {
            self.lock.lock()
            defer { self.lock.unlock() }
            guard let image = self.cache[key] else { return nil }
            if let idx = self.order.firstIndex(of: key) {
                self.order.remove(at: idx)
                self.order.append(key)
            }
            return image
        }

        func storeIcon(_ image: NSImage, for key: IconCacheKey) {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.cache[key] = image
            self.order.removeAll { $0 == key }
            self.order.append(key)
            while self.order.count > IconRenderer.iconCacheLimit {
                let oldest = self.order.removeFirst()
                self.cache.removeValue(forKey: oldest)
            }
        }
    }

    private static let iconCacheStore = IconCacheStore()
    private static let iconCacheLimit = 64
    private static let morphBucketCount = 200
    private static let morphCache = MorphCache(limit: 512)

    private final class MorphCache: @unchecked Sendable {
        private let cache = NSCache<NSNumber, NSImage>()

        init(limit: Int) {
            self.cache.countLimit = limit
        }

        func image(for key: NSNumber) -> NSImage? {
            self.cache.object(forKey: key)
        }

        func set(_ image: NSImage, for key: NSNumber) {
            self.cache.setObject(image, forKey: key)
        }
    }

    private struct RectPx: Hashable {
        let x: Int
        let y: Int
        let w: Int
        let h: Int

        var midXPx: Int {
            self.x + self.w / 2
        }

        func rect() -> CGRect {
            Self.grid.rect(x: self.x, y: self.y, w: self.w, h: self.h)
        }

        private static let grid = IconRenderer.grid
    }

    // swiftlint:disable function_body_length
    static func makeIcon(
        primaryRemaining: Double?,
        weeklyRemaining: Double?,
        creditsRemaining: Double?,
        stale: Bool,
        style: IconStyle,
        blink: CGFloat = 0,
        wiggle: CGFloat = 0,
        tilt: CGFloat = 0,
        statusIndicator: ProviderStatusIndicator = .none,
        hideCritters: Bool = false,
        quotaLayoutPolicy: QuotaLayoutPolicy? = nil) -> NSImage
    {
        let quotaLayoutPolicy = quotaLayoutPolicy ?? .style(style)
        let shouldCache = blink <= 0.0001 && wiggle <= 0.0001 && tilt <= 0.0001
        let render = {
            self.renderImage {
                // Keep monochrome template icons; Claude uses subtle shape cues only.
                let baseFill = NSColor.labelColor
                let trackFillAlpha: CGFloat = stale ? 0.18 : 0.28
                let trackStrokeAlpha: CGFloat = stale ? 0.28 : 0.44
                let fillColor = baseFill.withAlphaComponent(stale ? 0.55 : 1.0)

                let barWidthPx = 30 // 15 pt at 2×, uses the slot better without touching edges.
                let barXPx = (Self.canvasPx - barWidthPx) / 2

                func drawBar(
                    rectPx: RectPx,
                    remaining: Double?,
                    alpha: CGFloat = 1.0,
                    decorations: ProviderIconDecorations = [])
                {
                    let rect = rectPx.rect()
                    let color = fillColor.withAlphaComponent(alpha)
                    let addNotches = decorations.contains(.notches)
                    let addFace = decorations.contains(.face)
                    let addGeminiTwist = decorations.contains(.gemini)
                    let addAntigravityTwist = decorations.contains(.antigravity)
                    let addFactoryTwist = decorations.contains(.factory)
                    let addWarpTwist = decorations.contains(.warp)
                    let addGrokTwist = decorations.contains(.grok)
                    // Claude reads better as a blockier critter; Codex stays as a capsule.
                    // Warp uses small corner radius for rounded rectangle (matching logo style)
                    let cornerRadiusPx = addNotches ? 0 : (addWarpTwist ? 3 : rectPx.h / 2)
                    let radius = Self.grid.pt(cornerRadiusPx)

                    let trackPath = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                    baseFill.withAlphaComponent(trackFillAlpha * alpha).setFill()
                    trackPath.fill()

                    // Crisp outline: stroke an inset path so the stroke stays within pixel bounds.
                    let strokeWidthPx = 2 // 1 pt == 2 px at 2×
                    let insetPx = strokeWidthPx / 2
                    let strokeRect = Self.grid.rect(
                        x: rectPx.x + insetPx,
                        y: rectPx.y + insetPx,
                        w: max(0, rectPx.w - insetPx * 2),
                        h: max(0, rectPx.h - insetPx * 2))
                    let strokePath = NSBezierPath(
                        roundedRect: strokeRect,
                        xRadius: Self.grid.pt(max(0, cornerRadiusPx - insetPx)),
                        yRadius: Self.grid.pt(max(0, cornerRadiusPx - insetPx)))
                    strokePath.lineWidth = CGFloat(strokeWidthPx) / Self.outputScale
                    baseFill.withAlphaComponent(trackStrokeAlpha * alpha).setStroke()
                    strokePath.stroke()

                    // Fill: clip to the capsule and paint a left-to-right rect so the progress edge is straight.
                    if let remaining {
                        let fillWidthPx = Self.fillWidthPixels(remaining: remaining, rectWidth: rectPx.w)
                        if fillWidthPx > 0 {
                            NSGraphicsContext.current?.cgContext.saveGState()
                            trackPath.addClip()
                            color.setFill()
                            NSBezierPath(
                                rect: Self.grid.rect(
                                    x: rectPx.x,
                                    y: rectPx.y,
                                    w: fillWidthPx,
                                    h: rectPx.h)).fill()
                            NSGraphicsContext.current?.cgContext.restoreGState()
                        }
                    }

                    let ctx = NSGraphicsContext.current?.cgContext
                    let centerXPx = rectPx.midXPx
                    let eyeCenterYPx = rectPx.y + rectPx.h / 2

                    // Clear both eyes on the pixel grid, then refill from the top as they blink.
                    func drawBlockEyes(offset: Int, y: Int, width: Int, height: Int) {
                        let origins = [centerXPx - offset - width / 2, centerXPx + offset - width / 2]
                        ctx?.saveGState()
                        ctx?.setShouldAntialias(false)
                        for x in origins {
                            ctx?.clear(Self.grid.rect(x: x, y: y, w: width, h: height))
                        }
                        ctx?.restoreGState()

                        guard blink > 0.001 else { return }
                        let closed = Int((CGFloat(height) * min(blink, 1)).rounded())
                        color.setFill()
                        for x in origins {
                            NSBezierPath(rect: Self.grid.rect(x: x, y: y + height - closed, w: width, h: closed)).fill()
                        }
                    }

                    if addFace {
                        drawBlockEyes(offset: 7, y: eyeCenterYPx - 2, width: 4, height: 4)

                        // Hat: a tiny cap hovering above the eyes to give the face more character.
                        let hatWidthPx = 18
                        let hatHeightPx = 4
                        let hatRect = Self.grid.rect(
                            x: centerXPx - hatWidthPx / 2,
                            y: rectPx.y + rectPx.h - hatHeightPx,
                            w: hatWidthPx,
                            h: hatHeightPx)
                        ctx?.saveGState()
                        if abs(tilt) > 0.0001 {
                            // Tilt only the hat; keep eyes pixel-crisp and axis-aligned.
                            let faceCenter = CGPoint(x: Self.grid.pt(centerXPx), y: Self.grid.pt(eyeCenterYPx))
                            ctx?.translateBy(x: faceCenter.x, y: faceCenter.y)
                            ctx?.rotate(by: tilt)
                            ctx?.translateBy(x: -faceCenter.x, y: -faceCenter.y - abs(tilt) * 1.2)
                        }
                        color.setFill()
                        NSBezierPath(rect: hatRect).fill()
                        ctx?.restoreGState()
                    }

                    // Claude twist: blocky crab-style critter (arms + legs + vertical eyes).
                    if addNotches {
                        let wiggleOffset = Self.grid.snapDelta(wiggle * 0.6)
                        let wigglePx = Int((wiggleOffset * Self.outputScale).rounded())

                        color.setFill()

                        // Arms/claws: mid-height side protrusions.
                        // Keep within the 18×18pt canvas: barX is 3px, so 3px arms reach the edge without clipping.
                        let armWidthPx = 3
                        let armHeightPx = max(0, rectPx.h - 6)
                        let armYPx = rectPx.y + 3 + wigglePx / 6
                        for x in [rectPx.x - armWidthPx, rectPx.x + rectPx.w] {
                            NSBezierPath(rect: Self.grid.rect(x: x, y: armYPx, w: armWidthPx, h: armHeightPx)).fill()
                        }

                        // Legs: 4 little pixels underneath, like a tiny crab.
                        let legCount = 4
                        let legWidthPx = 2
                        let legHeightPx = 3
                        let legYPx = rectPx.y - legHeightPx + wigglePx / 6
                        let stepPx = max(1, rectPx.w / (legCount + 1))
                        for idx in 0..<legCount {
                            let cx = rectPx.x + stepPx * (idx + 1)
                            let leg = Self.grid.rect(
                                x: cx - legWidthPx / 2,
                                y: legYPx,
                                w: legWidthPx,
                                h: legHeightPx)
                            NSBezierPath(rect: leg).fill()
                        }

                        // Tall eyes sit two pixels below the top edge.
                        drawBlockEyes(offset: 6, y: rectPx.y + rectPx.h - 7 + wigglePx / 8, width: 2, height: 5)
                    }

                    // Gemini sparkles and Factory gears share the same cutout and blink geometry.
                    func drawStarEyes(points: Int, radius: CGFloat, innerRatio: CGFloat, accents: () -> Void) {
                        func drawPair(radius: CGFloat) {
                            let y = Self.grid.pt(eyeCenterYPx)
                            for x in [Self.grid.pt(centerXPx - 8), Self.grid.pt(centerXPx + 8)] {
                                let path = NSBezierPath()
                                for i in 0..<(2 * points) {
                                    let angle = CGFloat(i) * .pi / CGFloat(points) - .pi / 2
                                    let r = i.isMultiple(of: 2) ? radius : radius * innerRatio
                                    let point = NSPoint(x: x + cos(angle) * r, y: y + sin(angle) * r)
                                    if i == 0 {
                                        path.move(to: point)
                                    } else {
                                        path.line(to: point)
                                    }
                                }
                                path.close()
                                path.fill()
                            }
                        }

                        ctx?.saveGState()
                        ctx?.setShouldAntialias(true)
                        ctx?.setBlendMode(.clear)
                        drawPair(radius: radius)
                        ctx?.setBlendMode(.normal)
                        color.setFill()
                        accents()
                        ctx?.restoreGState()
                        if blink > 0.001 {
                            color.setFill()
                            drawPair(radius: radius * min(blink, 1))
                        }
                    }

                    if addGeminiTwist {
                        drawStarEyes(points: 4, radius: Self.grid.pt(4), innerRatio: 0.25) {
                            func triangle(_ base: (Int, Int), _ peak: (Int, Int), _ end: (Int, Int)) {
                                let path = NSBezierPath()
                                path.move(to: NSPoint(x: Self.grid.pt(base.0), y: Self.grid.pt(base.1)))
                                path.line(to: NSPoint(x: Self.grid.pt(peak.0), y: Self.grid.pt(peak.1)))
                                path.line(to: NSPoint(x: Self.grid.pt(end.0), y: Self.grid.pt(end.1)))
                                path.close()
                                path.fill()
                            }

                            // Side points have just three pixels of clearance on the 36px canvas.
                            let top = rectPx.y + rectPx.h
                            let bottom = rectPx.y
                            let left = rectPx.x
                            let right = left + rectPx.w
                            let x = centerXPx
                            let y = eyeCenterYPx
                            triangle((x - 2, top), (x, top + 4), (x + 2, top))
                            triangle((x - 2, bottom), (x, bottom - 4), (x + 2, bottom))
                            triangle((left, y - 1), (left - 3, y), (left, y + 1))
                            triangle((right, y - 1), (right + 3, y), (right, y + 1))
                        }
                    }

                    if addAntigravityTwist {
                        let dotSizePx = 3
                        let dotOffsetXPx = rectPx.x + rectPx.w + 2
                        let dotOffsetYPx = rectPx.y + rectPx.h - 2
                        color.setFill()
                        let dotRect = Self.grid.rect(
                            x: dotOffsetXPx - dotSizePx / 2,
                            y: dotOffsetYPx - dotSizePx / 2,
                            w: dotSizePx,
                            h: dotSizePx)
                        NSBezierPath(ovalIn: dotRect).fill()
                    }

                    if addFactoryTwist {
                        drawStarEyes(points: 8, radius: Self.grid.pt(3), innerRatio: 0.3) {
                            // Two gear teeth above and below the bar.
                            for y in [rectPx.y + rectPx.h, rectPx.y - 2] {
                                for x in [centerXPx - 5, centerXPx + 5] {
                                    NSBezierPath(rect: Self.grid.rect(x: x - 1, y: y, w: 3, h: 2)).fill()
                                }
                            }
                        }
                    }

                    // Warp twist: "Warp" style face with tilted-eye cutouts.
                    if addWarpTwist {
                        ctx?.saveGState()
                        ctx?.setShouldAntialias(true) // Smooth edges for tilted ellipse eyes

                        // 1. Draw Eyes (Tilted ellipse cutouts - "fox eye" / "cat eye" style)
                        // Keep sizes in integer pixels so grid conversion stays exact.
                        let eyeWidthPx = 5
                        let eyeHeightPx = 8
                        let eyeOffsetPx = 7
                        let eyeTiltAngle: CGFloat = .pi / 3 // 60 degrees tilt

                        let leftEyeCx = Self.grid.pt(centerXPx) - Self.grid.pt(eyeOffsetPx)
                        let rightEyeCx = Self.grid.pt(centerXPx) + Self.grid.pt(eyeOffsetPx)
                        let eyeCy = Self.grid.pt(eyeCenterYPx)
                        let eyeW = Self.grid.pt(eyeWidthPx)
                        let eyeH = Self.grid.pt(eyeHeightPx)

                        // Draw a tilted ellipse eye at the given center.
                        func drawTiltedEyeCutout(cx: CGFloat, cy: CGFloat, tiltAngle: CGFloat) {
                            guard let ctx else { return }
                            let eyeRect = CGRect(x: -eyeW / 2, y: -eyeH / 2, width: eyeW, height: eyeH)

                            // Use CGContext transforms instead of AffineTransform-on-path so the rotation origin
                            // is unambiguous and the current blend mode is consistently respected.
                            ctx.saveGState()
                            ctx.translateBy(x: cx, y: cy)
                            ctx.rotate(by: tiltAngle)
                            ctx.addEllipse(in: eyeRect)
                            ctx.fillPath()
                            ctx.restoreGState()
                        }

                        // Clear eyes using blend mode
                        ctx?.setBlendMode(.clear)
                        drawTiltedEyeCutout(cx: leftEyeCx, cy: eyeCy, tiltAngle: eyeTiltAngle)
                        drawTiltedEyeCutout(cx: rightEyeCx, cy: eyeCy, tiltAngle: -eyeTiltAngle)
                        ctx?.setBlendMode(.normal)
                        ctx?.restoreGState() // Restore graphics state
                    }

                    // Grok twist: a compact visor creature with twin antennae.
                    if addGrokTwist {
                        color.setFill()
                        for x in [centerXPx - 8, centerXPx + 8] {
                            NSBezierPath(rect: Self.grid.rect(x: x - 2, y: rectPx.y + rectPx.h, w: 4, h: 3)).fill()
                        }

                        let visorWidthPx = 14
                        let visorHeightPx = 3
                        let visorRect = Self.grid.rect(
                            x: centerXPx - visorWidthPx / 2,
                            y: rectPx.y + rectPx.h / 2 - visorHeightPx / 2,
                            w: visorWidthPx,
                            h: visorHeightPx)
                        let visorPath = NSBezierPath(
                            roundedRect: visorRect,
                            xRadius: Self.grid.pt(visorHeightPx) / 2,
                            yRadius: Self.grid.pt(visorHeightPx) / 2)

                        ctx?.saveGState()
                        ctx?.setShouldAntialias(true)
                        ctx?.setBlendMode(.clear)
                        visorPath.fill()
                        ctx?.restoreGState()
                    }
                }

                let providerPresentation = UsageProvider(rawValue: style.rawValue)
                    .map { ProviderDescriptorRegistry.descriptor(for: $0).presentation }
                let usesMissingSecondaryLayout = quotaLayoutPolicy.treatsExhaustedSecondaryAsMissing
                let creditsRatio = creditsRemaining.map { min($0 / Self.creditsCap * 100, 100) }
                let weeklyAvailable = (weeklyRemaining ?? 0) > 0
                let topRectPx = RectPx(x: barXPx, y: 19, w: barWidthPx, h: 12)
                let bottomRectPx = RectPx(x: barXPx, y: 5, w: barWidthPx, h: 8)
                let creditsRectPx = RectPx(x: barXPx, y: 14, w: barWidthPx, h: 16)
                let creditsBottomRectPx = RectPx(x: barXPx, y: 4, w: barWidthPx, h: 6)

                let decorations = hideCritters ? ProviderIconDecorations() : providerPresentation?.iconDecorations ?? []
                let singleLane = !quotaLayoutPolicy.reservesMissingSecondaryLane && !usesMissingSecondaryLayout
                let prominent: Double? = if singleLane, primaryRemaining == nil, weeklyAvailable {
                    weeklyRemaining
                } else if singleLane, weeklyRemaining == nil {
                    primaryRemaining
                } else {
                    nil
                }

                if let prominent {
                    // A single meaningful quota uses one tall meter, whichever slot supplied it.
                    drawBar(rectPx: creditsRectPx, remaining: prominent, decorations: decorations)
                } else if weeklyAvailable {
                    drawBar(rectPx: topRectPx, remaining: primaryRemaining, decorations: decorations)
                    drawBar(rectPx: bottomRectPx, remaining: weeklyRemaining)
                } else if usesMissingSecondaryLayout {
                    // Provider-specific by design: Warp retains its logo shape with missing or exhausted bonus.
                    drawBar(
                        rectPx: topRectPx,
                        remaining: primaryRemaining,
                        decorations: decorations.intersection(.warp))
                    drawBar(rectPx: bottomRectPx, remaining: nil, alpha: 0.45)
                } else {
                    // Credits replace an exhausted pair or stand alone before usage arrives.
                    let credits = weeklyRemaining != nil || primaryRemaining == nil ? creditsRatio : nil
                    drawBar(
                        rectPx: credits == nil ? topRectPx : creditsRectPx,
                        remaining: credits ?? primaryRemaining,
                        decorations: decorations)
                    drawBar(
                        rectPx: credits == nil ? bottomRectPx : creditsBottomRectPx,
                        remaining: weeklyRemaining,
                        alpha: weeklyRemaining == nil ? 0.45 : 1)
                }

                Self.drawStatusOverlay(
                    indicator: statusIndicator,
                    attachesToProminentMeter: prominent != nil)
            }
        }

        if shouldCache {
            let key = IconCacheKey(
                primary: self.quantizedPercent(primaryRemaining),
                weekly: self.quantizedPercent(weeklyRemaining),
                credits: self.quantizedCredits(creditsRemaining),
                stale: stale,
                style: style,
                indicator: statusIndicator,
                hideCritters: hideCritters,
                quotaLayoutPolicy: quotaLayoutPolicy)
            if let cached = self.iconCacheStore.cachedIcon(for: key) {
                return cached
            }
            let image = render()
            self.iconCacheStore.storeIcon(image, for: key)
            return image
        }

        return render()
    }

    // swiftlint:enable function_body_length

    /// Morph helper: unbraids a simplified knot into our bar icon.
    static func makeMorphIcon(progress: Double, style: IconStyle, hideCritters: Bool = false) -> NSImage {
        let clamped = max(0, min(progress, 1))
        let key = self.morphCacheKey(progress: clamped, style: style, hideCritters: hideCritters)
        if let cached = self.morphCache.image(for: key) {
            return cached
        }
        let image = self.renderImage {
            self.drawUnbraidMorph(t: clamped, style: style, hideCritters: hideCritters)
        }
        self.morphCache.set(image, for: key)
        return image
    }

    private static func quantizedPercent(_ value: Double?) -> Int {
        guard let value else { return -1 }
        return Int((value * 10).rounded())
    }

    private static func quantizedCredits(_ value: Double?) -> Int {
        guard let value else { return -1 }
        let clamped = max(0, min(value, self.creditsCap))
        return Int((clamped * 10).rounded())
    }

    private static let styleKeyLookup: [IconStyle: Int] = {
        var lookup: [IconStyle: Int] = [:]
        for (index, style) in IconStyle.allCases.enumerated() {
            lookup[style] = index
        }
        return lookup
    }()

    private static func styleKey(_ style: IconStyle) -> Int {
        self.styleKeyLookup[style] ?? 0
    }

    private static func morphCacheKey(progress: Double, style: IconStyle, hideCritters: Bool) -> NSNumber {
        let bucket = Int((progress * Double(self.morphBucketCount)).rounded())
        let key = (hideCritters ? 1_000_000 : 0) + self.styleKey(style) * 1000 + bucket
        return NSNumber(value: key)
    }

    private static func drawUnbraidMorph(t: Double, style: IconStyle, hideCritters: Bool) {
        let t = CGFloat(t)
        let size = Self.outputSize
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let baseColor = NSColor.labelColor

        func ribbon(
            from startY: CGFloat,
            angle: CGFloat,
            to endY: CGFloat,
            length: CGFloat,
            thickness: CGFloat,
            fadeOut: Bool = false)
        {
            let p = fadeOut ? t * 1.1 : t
            self.drawRoundedRibbon(
                center: CGPoint(x: center.x, y: startY.lerp(to: endY, p: p)),
                length: CGFloat(16).lerp(to: length, p: p),
                thickness: CGFloat(3.4).lerp(to: thickness, p: p),
                angle: angle.lerp(to: 0, p: p),
                color: baseColor.withAlphaComponent(fadeOut ? 1 - p : 1))
        }

        ribbon(from: center.y + 2, angle: -30, to: 9, length: 14, thickness: 3)
        ribbon(from: center.y - 2, angle: 210, to: 4, length: 12, thickness: 2.4)
        ribbon(from: center.y, angle: 90, to: center.y + 6, length: 8, thickness: 1.8, fadeOut: true)

        // Cross-fade in bar fill emphasis near the end of the morph.
        if t > 0.55 {
            let barT = (t - 0.55) / 0.45
            let bars = self.makeIcon(
                primaryRemaining: 100,
                weeklyRemaining: 100,
                creditsRemaining: nil,
                stale: false,
                style: style,
                hideCritters: hideCritters)
            bars.draw(in: CGRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: barT)
        }
    }

    private static func drawRoundedRibbon(
        center: CGPoint,
        length: CGFloat,
        thickness: CGFloat,
        angle: CGFloat,
        color: NSColor)
    {
        var transform = AffineTransform.identity
        transform.translate(x: center.x, y: center.y)
        transform.rotate(byDegrees: angle)
        transform.translate(x: -center.x, y: -center.y)

        let rect = CGRect(
            x: center.x - length / 2,
            y: center.y - thickness / 2,
            width: length,
            height: thickness)

        let path = NSBezierPath(roundedRect: rect, xRadius: thickness / 2, yRadius: thickness / 2)
        path.transform(using: transform)
        color.setFill()
        path.fill()
    }

    private static func drawStatusOverlay(
        indicator: ProviderStatusIndicator,
        attachesToProminentMeter: Bool)
    {
        guard indicator.hasIssue else { return }
        let x = Self.outputSize.width - 6
        NSColor.labelColor.setFill()
        switch indicator {
        case .minor, .maintenance:
            let rect = CGRect(x: x, y: attachesToProminentMeter ? 5 : 2, width: 4, height: 4)
            Self.clearStatusOverlayHalo(
                NSBezierPath(ovalIn: rect.insetBy(dx: -1, dy: -1)))
            NSBezierPath(ovalIn: rect).fill()
        case .major, .critical, .unknown:
            let lineRect = CGRect(x: x, y: 4, width: 2, height: 6)
            let dotRect = CGRect(x: x, y: 2, width: 2, height: 2)
            let haloRect = lineRect.union(dotRect).insetBy(dx: -1, dy: -1)
            Self.clearStatusOverlayHalo(
                NSBezierPath(roundedRect: haloRect, xRadius: 2, yRadius: 2))

            NSBezierPath(roundedRect: lineRect, xRadius: 1, yRadius: 1).fill()
            NSBezierPath(ovalIn: dotRect).fill()
        case .none:
            break
        }
    }

    private static func clearStatusOverlayHalo(_ path: NSBezierPath) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        // The fill color is ignored by .clear; it only drives the path fill operation.
        NSColor.black.setFill()
        path.fill()
        ctx.restoreGState()
    }

    private static func withScaledContext(_ draw: () -> Void) {
        guard let ctx = NSGraphicsContext.current?.cgContext else {
            draw()
            return
        }
        ctx.saveGState()
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .none
        draw()
        ctx.restoreGState()
    }

    private static func renderImage(_ draw: () -> Void) -> NSImage {
        let image = NSImage(size: Self.outputSize)

        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(Self.outputSize.width * Self.outputScale),
            pixelsHigh: Int(Self.outputSize.height * Self.outputScale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0)
        {
            rep.size = Self.outputSize // points
            image.addRepresentation(rep)

            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                Self.withScaledContext(draw)
            }
            NSGraphicsContext.restoreGraphicsState()
        } else {
            // Fallback to legacy focus if the bitmap rep fails for any reason.
            image.lockFocus()
            Self.withScaledContext(draw)
            image.unlockFocus()
        }

        image.isTemplate = true
        return image
    }
}

extension CGFloat {
    fileprivate func lerp(to other: CGFloat, p: CGFloat) -> CGFloat {
        self + (other - self) * p
    }
}
