import AppKit
import CodexBarCore
import CoreText
import Foundation

struct MenuBarLayoutRenderWindow: Hashable {
    let usedPercent: Double
    let windowMinutes: Int?
    let resetsAt: Date?
    let resetDescription: String?

    init?(_ window: RateWindow?) {
        guard let window, !window.isSyntheticPlaceholder else { return nil }
        self.usedPercent = window.usedPercent
        self.windowMinutes = window.windowMinutes
        self.resetsAt = window.resetsAt
        self.resetDescription = window.resetDescription
    }

    var remainingPercent: Double {
        max(0, 100 - self.usedPercent)
    }

    func percent(showUsed: Bool) -> Double {
        showUsed ? self.usedPercent : self.remainingPercent
    }

    func percentText(showUsed: Bool, estimated: Bool) -> String {
        (estimated ? "~" : "") + UsageFormatter.percentString(self.percent(showUsed: showUsed))
    }
}

/// Numeric values behind the display strings on `MenuBarLayoutRenderData`. The strings are formatted
/// for the menu bar and cannot be compared, so conditional predicates read these instead.
///
/// Pace deltas and `runsOutMinutes` are deliberately pre-rounded to the same granularity as the text
/// they mirror (`MenuBarDisplayText.paceText` rounds to whole percentage points): an unrounded value
/// drifts on every clock tick and would defeat `MenuBarLayoutTitleCache`, which keys on this struct.
struct MenuBarLayoutRenderMetrics: Hashable {
    /// Usage-ahead delta in whole percentage points, independent of the display sign preference.
    var sessionPaceDelta: Double?
    var weeklyPaceDelta: Double?
    var automaticPaceDelta: Double?
    /// Whole minutes until the projected run-out (`UsagePace.etaSeconds`).
    var runsOutMinutes: Int?
    /// USD amounts mirroring `balance` / `costToday` / `cost30d`. Provider amounts reported in another
    /// currency are converted to USD so thresholds do not move when the user's display currency does.
    var balanceRemainingUSD: Double?
    var balanceUsedUSD: Double?
    var costTodayUSD: Double?
    var cost30dUSD: Double?
    var spendPaceDelta: Double?
    /// USD-only like the cost amounts: nil for credit-denominated caps and currencies with no exchange rate.
    var spendUsedUSD: Double?
    var spendRemainingUSD: Double?

    static let unavailable = MenuBarLayoutRenderMetrics()
}

struct MenuBarLayoutRenderData: Hashable {
    let provider: ProviderInstanceID
    var quotaIsEstimated = false
    let iconKey: String
    let providerName: String?
    var accountLabel: String?
    let laneLabels: MenuBarLayoutLaneLabels
    let primary: MenuBarLayoutRenderWindow?
    let secondary: MenuBarLayoutRenderWindow?
    let tertiary: MenuBarLayoutRenderWindow?
    var extraRateWindows: [MenuBarLayoutRenderExtra] = []
    let session: MenuBarLayoutRenderWindow?
    var weekly: MenuBarLayoutRenderWindow?
    let scopedWeekly: MenuBarLayoutRenderWindow?
    /// Title of the active scoped weekly window (e.g. "Fable only"), used to label the
    /// `.scopedWeekly` token with the real model rather than assuming Fable.
    let scopedWeeklyTitle: String?
    let automatic: MenuBarLayoutRenderWindow?
    /// Provider-specific text that replaces the automatic percent token: Mistral spend when its
    /// automatic lane has no percentage window, balance-only providers (DeepSeek, DeepInfra) whose
    /// window percent is meaningless, or no-window providers (Moonshot, Poe, OpenCode Go,
    /// OpenRouter) surfacing their balance instead of a missing-value placeholder.
    let automaticText: String?
    /// Signed pace deltas per window, already formatted (`+11%`, `-8%`, `0%`). Pace needs the store's
    /// historical dataset and work-day setting, so it is resolved upstream like `runsOut` rather than
    /// derived from the render windows here.
    let sessionPace: String?
    let weeklyPace: String?
    let automaticPace: String?
    let runsOut: String?
    let balance: String?
    var tokensPerMinute: Int?
    var tokensSparkline: MenuBarTokensSparkline?
    let costToday: String?
    let cost30d: String?
    /// Numeric twins of the display strings above, for conditional predicates.
    let metrics: MenuBarLayoutRenderMetrics
    /// Money is nil for credit-denominated caps, whose percent renders without a currency prefix.
    var spend: MenuBarLayoutRenderWindow?
    var spendPace: String?
    var spendAmount: String?
    var spendBudget: String?
    var spendCurrencySymbol = "$"

    var descriptor: ProviderDescriptor? {
        self.provider.firstPartyProvider.map { ProviderDescriptorRegistry.descriptor(for: $0) }
    }

    func extraTitle(_ id: String) -> String? {
        let title = self.extraRateWindows.first { $0.id == id }?.title
        guard let provider = self.provider.firstPartyProvider else { return title }
        if MenuBarLayoutNamedExtra.isDynamicAntigravityQuota(id: id, provider: provider) {
            return MenuBarLayoutNamedExtra.title(id: id, provider: provider, reportedTitle: title)
        }
        return self.descriptor?.menuBarMetrics.namedExtras[id].map { L(title ?? $0) }
    }

    func extraWindow(_ id: String) -> MenuBarLayoutRenderExtra? {
        guard self.extraTitle(id) != nil else { return nil }
        return self.extraRateWindows.first { $0.id == id && $0.window != nil }
    }
}

struct MenuBarLayoutRenderOptions: Hashable {
    let size: MenuBarLayoutSize
    let highContrast: Bool
    let showUsed: Bool
    let conditionals: [MenuBarLayoutConditional]
    let appearanceName: String
    let isDebugApp: Bool
    /// Whether the provider's latest refresh failed; when true the shown snapshot is stale
    /// and rendered dimmer until a background refresh succeeds again.
    var isStale = false
    /// Whether the status item is currently highlighted (e.g. tracking an open menu).
    var isHighlighted = false
    /// Exact display clock. The cache keys on the resulting reset strings, so animation ticks that keep
    /// the same visible countdown still reuse the cached title.
    let now: Date
    /// User-tunable vertical nudge for the whole title, applied on top of the optical baseline
    /// offset. Positive moves content up, negative moves it down.
    var verticalAdjustment = 0
    var colorPace = false
    var colorByProvider = false
    /// Forces stacked typography (tight line height, inline icon) even when this render call only
    /// produces a single line. Used to render one row of a multi-provider stacked status item, where
    /// each provider is rendered independently and the results are joined afterward.
    var forceStackedStyle = false
    var monospacedDigits = false
    var showWindowLabels = true
}

struct MenuBarLayoutRenderKey: Hashable {
    let layout: MenuBarLayout
    let data: MenuBarLayoutRenderData
    let size: MenuBarLayoutSize
    let monospacedDigits: Bool
    let showWindowLabels: Bool
    let colorPace: Bool
    let highContrast: Bool
    let showUsed: Bool
    let conditionals: [MenuBarLayoutConditional]
    let appearanceName: String
    let isDebugApp: Bool
    let isStale: Bool
    let isHighlighted: Bool
    let verticalAdjustment: Int
    let forceStackedStyle: Bool
    let providerAccentColor: String?
    let resetText: [MenuBarLayoutResetText]
    /// Truth value per conditional id. Predicates can read the clock (time to reset), so two renders
    /// with identical data and reset text can still need different branches; keying on the outcomes
    /// keeps the cache correct without putting `now` — which ticks constantly — into the key.
    let conditionalOutcomes: [UUID: Bool]
}

struct MenuBarLayoutRenderedTitle {
    let attributedTitle: NSAttributedString
    let accessibilityLabel: String
    /// When the layout begins with an icon token, the raw template image is surfaced here so
    /// the status item can assign it to `button.image`. Template images are the only menu bar
    /// content AppKit automatically dims on inactive displays; attributed-title attachments are
    /// pre-rendered bitmaps and do not follow the system's active-state tinting.
    let leadingIcon: NSImage?
    var statusImage: NSImage?
    var verticalAdjustment = 0

    func statusItemWidth(gap: MenuBarLayoutGap) -> CGFloat {
        let bounds = self.attributedTitle.boundingRect(
            with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        return max(18, ceil(bounds.width + (self.leadingIcon?.size.width ?? 0)) + (gap == .tight ? 3 : 10))
    }
}

@MainActor
final class MenuBarLayoutTitleCache {
    private let capacity: Int
    private var storage: [MenuBarLayoutRenderKey: MenuBarLayoutRenderedTitle] = [:]

    init(capacity: Int = 64) {
        self.capacity = max(1, capacity)
    }

    func value(
        for key: MenuBarLayoutRenderKey,
        make: () -> MenuBarLayoutRenderedTitle)
        -> MenuBarLayoutRenderedTitle
    {
        if let cached = self.storage[key] {
            return cached
        }
        let value = make()
        if self.storage.count >= self.capacity, let oldest = self.storage.keys.first {
            self.storage.removeValue(forKey: oldest)
        }
        self.storage[key] = value
        return value
    }

    func removeAll() {
        self.storage.removeAll(keepingCapacity: true)
    }

    var count: Int {
        self.storage.count
    }
}

@MainActor
// swiftlint:disable:next type_body_length
final class MenuBarLayoutRenderer {
    private static let missingValue = "–"
    private static let stackedBaselineOffset: CGFloat = -3 // Center multi-line NSStatusBarButton titles.
    private static let windowPrefixKey = NSAttributedString.Key("CodexBarWindowPrefix")
    private static let attachmentBaselineShiftKey = NSAttributedString.Key("CodexBarAttachmentBaselineShift")
    private static let singleLineBaselineOffset: CGFloat = -1 // Drop single-line titles slightly for optical centering.

    private typealias RenderedToken = (value: NSAttributedString, accessibilityText: String?)

    @MainActor
    private struct TokenStyle {
        let font: NSFont
        let foregroundColor: NSColor
        let iconHeight: CGFloat
        let showsExtraFamilyTags: Bool
        var attributes: [NSAttributedString.Key: Any]
        let resets: [MenuBarLayoutToken: MenuBarLayoutResetText]

        func text(_ value: String, _ accessibility: String? = nil) -> RenderedToken {
            (NSAttributedString(string: value, attributes: self.attributes), accessibility)
        }

        func optionalText(
            _ value: String?,
            unavailable: String,
            prefix: String? = nil,
            accessibility: String? = nil) -> RenderedToken
        {
            guard let value, !value.isEmpty else { return self.text(MenuBarLayoutRenderer.missingValue, unavailable) }
            return self.text(value, accessibility ?? prefix.map { "\($0) \(value)" } ?? value)
        }

        func icon(_ image: NSImage, width: CGFloat, accessibility: String) -> RenderedToken {
            let attachment = NSTextAttachment()
            attachment.image = MenuBarLayoutRenderer.attachmentImage(image, tint: self.foregroundColor)
            attachment.bounds = NSRect(
                x: 0,
                y: ((self.font.capHeight - self.iconHeight) / 2).rounded(),
                width: width,
                height: self.iconHeight)
            let value = NSMutableAttributedString(attachment: attachment)
            value.addAttributes(self.attributes, range: NSRange(location: 0, length: value.length))
            return (value, accessibility)
        }
    }

    private let cache: MenuBarLayoutTitleCache
    let pluginSummary = PluginMenuBarSummaryRenderer()

    init(cache: MenuBarLayoutTitleCache = MenuBarLayoutTitleCache()) {
        self.cache = cache
    }

    func render(
        layout: MenuBarLayout,
        data: MenuBarLayoutRenderData,
        icon: NSImage?,
        options: MenuBarLayoutRenderOptions)
        -> MenuBarLayoutRenderedTitle
    {
        let conditionals = MenuBarLayoutConditional.byID(options.conditionals)
        var resets: [MenuBarLayoutToken: MenuBarLayoutResetText] = [:]
        let resetText = layout.flattenedTokens(byID: conditionals)
            .compactMap { token -> MenuBarLayoutResetText? in
                guard let window = Self.resetWindow(for: token, data: data), resets[token] == nil else { return nil }
                let estimatedReset = data.quotaIsEstimated
                    && (data.descriptor?.presentation.estimatedResetsAreInferred ?? false)
                let text = MenuBarLayoutResetText(
                    window: window,
                    provider: data.provider,
                    now: options.now,
                    absolute: token.resetIsAbsolute,
                    estimated: estimatedReset)
                resets[token] = text
                return text
            }
        // Evaluate each conditional exactly once per render: the outcome is both a cache-key component
        // and what the token resolver needs, so re-testing per placement would only duplicate work.
        let outcomes = conditionals.mapValues { $0.evaluatesTrue(data: data, now: options.now) }
        let accentColor = options.colorByProvider
            ? data.provider.firstPartyProvider.map { ProviderAccentPalette.color(for: $0).hexString } : nil
        let key = MenuBarLayoutRenderKey(
            layout: layout,
            data: data,
            size: options.size,
            monospacedDigits: options.monospacedDigits,
            showWindowLabels: options.showWindowLabels,
            colorPace: options.colorPace,
            highContrast: options.highContrast,
            showUsed: options.showUsed,
            conditionals: options.conditionals,
            appearanceName: options.appearanceName,
            isDebugApp: options.isDebugApp,
            isStale: options.isStale,
            isHighlighted: options.isHighlighted,
            verticalAdjustment: options.verticalAdjustment,
            forceStackedStyle: options.forceStackedStyle,
            providerAccentColor: accentColor,
            resetText: resetText,
            conditionalOutcomes: outcomes)
        return self.cache.value(for: key) {
            Self.renderUncached(key: key, icon: icon, options: options, conditionals: conditionals, resets: resets)
        }
    }

    func removeAll() {
        self.cache.removeAll()
        self.pluginSummary.removeAll()
    }

    /// Joins two rows independently rendered for different providers (each with
    /// `forceStackedStyle: true`) into a single stacked status item title. Used by the "Stacked"
    /// combined-icon style, which shows exactly two providers' own single-line content on top of
    /// each other instead of switching between them.
    static func composeStackedProviderRows(
        top: MenuBarLayoutRenderedTitle,
        bottom: MenuBarLayoutRenderedTitle,
        topProviderName: String,
        bottomProviderName: String)
        -> MenuBarLayoutRenderedTitle
    {
        // A row may omit both provider tokens. Always name its provider for VoiceOver.
        if top.attributedTitle.length == 0 || bottom.attributedTitle.length == 0 {
            let (providerName, row) = top.attributedTitle.length == 0
                ? (bottomProviderName, bottom) : (topProviderName, top)
            return MenuBarLayoutRenderedTitle(
                attributedTitle: row.attributedTitle,
                accessibilityLabel: "\(providerName), \(row.accessibilityLabel)",
                leadingIcon: row.leadingIcon,
                statusImage: row.statusImage,
                verticalAdjustment: row.verticalAdjustment)
        }

        let result = NSMutableAttributedString(attributedString: top.attributedTitle)
        let breakAttributes = top.attributedTitle.attributes(at: top.attributedTitle.length - 1, effectiveRange: nil)
        result.append(NSAttributedString(string: "\n", attributes: breakAttributes))
        result.append(bottom.attributedTitle)
        self.alignWindowPrefixes(in: result)
        let secondLineLabel = L("menu_bar_layout_line", 2)
        let accessibilityLabel = "\(topProviderName), \(top.accessibilityLabel), " +
            "\(secondLineLabel), \(bottomProviderName), \(bottom.accessibilityLabel)"
        return MenuBarLayoutRenderedTitle(
            attributedTitle: result,
            accessibilityLabel: accessibilityLabel,
            leadingIcon: nil,
            statusImage: Self.statusImage(
                title: result, foregroundColor: .controlTextColor, verticalAdjustment: top.verticalAdjustment),
            verticalAdjustment: top.verticalAdjustment)
    }

    private static func renderUncached(
        key: MenuBarLayoutRenderKey,
        icon: NSImage?,
        options: MenuBarLayoutRenderOptions,
        conditionals: [UUID: MenuBarLayoutConditional],
        resets: [MenuBarLayoutToken: MenuBarLayoutResetText])
        -> MenuBarLayoutRenderedTitle
    {
        let data = key.data
        let outcomes = key.conditionalOutcomes
        // Pre-resolve conditionals so .hidden branches vanish and adjacent-space checks see
        // only the tokens that will actually render. A line left with nothing to render is dropped
        // entirely: keeping it would emit a stray newline, hold the title in stacked typography,
        // and announce a blank line to VoiceOver.
        var renderedLines = key.layout.lines.map { line in
            line.map {
                Self.resolvedDisplayToken($0, data: data, conditionals: conditionals, outcomes: outcomes) ?? .hidden
            }
        }
        Self.removeHiddenTokensAndDuplicateResets(from: &renderedLines, data: data)

        let isStacked = options.forceStackedStyle || renderedLines.count == 2
        let fontSize = Self.fontSize(size: options.size, isStacked: isStacked)
        let font = options.monospacedDigits
            ? NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: isStacked ? .medium : .regular)
            : NSFont.systemFont(ofSize: fontSize, weight: isStacked ? .medium : .regular)
        let providerTintColor = Self.effectiveProviderTintColor(for: data.provider.firstPartyProvider, options: options)
        let foregroundColor = providerTintColor ?? Self.neutralForegroundColor(options)
        let isTintActive = providerTintColor != nil
        let renderedIcon = icon.map { image in
            providerTintColor.map { Self.attachmentImage(image, tint: $0, isMonochrome: false) } ?? image
        }
        let paragraphStyle = NSMutableParagraphStyle()
        if isStacked {
            let lineHeight: CGFloat = options.size == .large ? 11 : 9.5
            paragraphStyle.minimumLineHeight = lineHeight
            paragraphStyle.maximumLineHeight = lineHeight
            paragraphStyle.lineSpacing = -1
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: foregroundColor,
            .paragraphStyle: paragraphStyle,
        ]
        // Optical baseline offset keeps the title vertically balanced in the status bar button.
        // A user-tunable nudge is layered on top so the layout can be fine-tuned per display.
        let baseBaselineOffset = isStacked ? Self.stackedBaselineOffset : Self.singleLineBaselineOffset
        attributes[.baselineOffset] = baseBaselineOffset + CGFloat(options.verticalAdjustment)
        let result = NSMutableAttributedString()
        var accessibilityLines: [String] = []

        // A single leading icon can span both text rows. Separate provider rows and layouts with
        // multiple icons or an icon-only first row keep their icons inline to preserve row ownership.
        let canSurfaceStackedIcon = !options.forceStackedStyle && renderedLines.count == 2
            && renderedLines.first?.first == .icon && !renderedLines.joined().dropFirst().contains(.icon)
            && renderedLines[0].contains { $0 != .icon && $0 != .space }
        let spanningIcon = options.highContrast && canSurfaceStackedIcon ? icon : nil
        // High-contrast layouts keep icon + text together for consistent rendering.
        // Colored spanning icons carry their tint in the image; inline icons reuse it.
        // With a missing icon the token still renders its placeholder inside the title.
        let canLead = !options.highContrast && (canSurfaceStackedIcon || (!isStacked && !isTintActive))
        let leadingIcon = canLead && renderedLines.first?.first == .icon
            ? renderedIcon.map { Self.offsetLeadingIcon($0, adjustment: options.verticalAdjustment) } : nil

        let hasPromotedIcon = leadingIcon != nil || spanningIcon != nil
        if isStacked, options.size == .large, !hasPromotedIcon, icon != nil,
           renderedLines.joined().contains(.icon)
        {
            // Inline attachments need less baseline lowering to fit both rows in the 22pt status bar.
            attributes[.baselineOffset] = Self.stackedBaselineOffset + 2 + CGFloat(options.verticalAdjustment)
        }

        let style = TokenStyle(
            font: font,
            foregroundColor: foregroundColor,
            iconHeight: Self.iconHeight(size: options.size, isStacked: isStacked),
            showsExtraFamilyTags: Self.showsExtraFamilyTags(tokens: renderedLines.joined(), data: data),
            attributes: attributes,
            resets: resets)
        lazy var automaticLabel = Self.automaticWindowLabel(data: data)
        for (lineIndex, renderedLine) in renderedLines.enumerated() {
            if lineIndex > 0 {
                result.append(NSAttributedString(string: "\n", attributes: attributes))
            }
            var accessibilityParts: [String] = []
            var lineWindowLabel: String?
            for (tokenIndex, token) in renderedLine.enumerated() {
                // Promoted icons are drawn beside the whole text block, through the native image
                // or the shared high-contrast title. Keep their VoiceOver description in row one.
                if hasPromotedIcon, lineIndex == 0, tokenIndex == 0, token == .icon {
                    accessibilityParts.append(Self.iconAccessibilityText(data: data))
                    continue
                }
                if tokenIndex > 0, token != .space, renderedLine[tokenIndex - 1] != .space {
                    result.append(NSAttributedString(string: "\u{2009}", attributes: attributes))
                }
                var renderedItem = Self.renderItem(
                    token,
                    data: data,
                    icon: renderedIcon,
                    style: style,
                    options: options)
                switch token {
                case .percent(window: .automatic), .pace(window: .automatic), .resetCountdown, .resetAbsolute,
                     .windowResetCountdown(window: .automatic), .windowResetAbsolute(window: .automatic):
                    if let label = automaticLabel {
                        renderedItem.value = Self.prefixedValue(
                            options.showWindowLabels && label.short != lineWindowLabel ? label.short : "",
                            value: renderedItem.value,
                            attributes: attributes)
                        // VoiceOver names every window, even when the visible prefix is shared.
                        renderedItem.accessibilityText = renderedItem.accessibilityText
                            .map { L("%@: %@", label.full, $0) }
                        lineWindowLabel = label.short
                    }
                case .space, .separatorDot: break
                default:
                    lineWindowLabel = renderedItem.value.length > 0
                        ? renderedItem.value
                        .attribute(Self.windowPrefixKey, at: 0, effectiveRange: nil) as? String : nil
                }
                result.append(renderedItem.value)
                if let accessibilityText = renderedItem.accessibilityText {
                    accessibilityParts.append(accessibilityText)
                }
            }
            accessibilityLines.append(accessibilityParts.joined(separator: ", "))
        }

        if isStacked {
            Self.alignWindowPrefixes(in: result, promotedIcon: hasPromotedIcon)
        }
        if options.isDebugApp {
            result.append(NSAttributedString(string: " D", attributes: attributes))
            // Every line can collapse when a conditional hides the only token in the layout.
            if accessibilityLines.isEmpty {
                accessibilityLines.append(L("Debug"))
            } else {
                accessibilityLines[accessibilityLines.count - 1].append(", \(L("Debug"))")
            }
        }
        let accessibilityLabel = accessibilityLines.enumerated().map { index, line in
            index == 0 ? line : "\(L("menu_bar_layout_line", index + 1)), \(line)"
        }.joined(separator: ", ")
        return MenuBarLayoutRenderedTitle(
            attributedTitle: spanningIcon.map {
                Self.spanningIconTitle($0, title: result, font: font, options: options)
            } ?? result,
            accessibilityLabel: accessibilityLabel,
            leadingIcon: leadingIcon,
            statusImage: !options.highContrast && !options.isStale && !isTintActive && leadingIcon == nil
                && result.string.filter(\.isNewline).count == max(0, renderedLines.count - 1)
                ? Self.statusImage(
                    title: result, foregroundColor: foregroundColor, verticalAdjustment: options.verticalAdjustment)
                : nil,
            verticalAdjustment: options.verticalAdjustment)
    }

    private static func removeHiddenTokensAndDuplicateResets(
        from lines: inout [[MenuBarLayoutToken]],
        data: MenuBarLayoutRenderData)
    {
        // A balance fallback is not a second reset value when automatic percent already shows it.
        let duplicateBalanceReset = data.automaticText != nil && data.automatic?.resetsAt == nil
            && data.automatic?.resetDescription == data.automaticText
            && (lines.joined().contains(.percent(window: .automatic))
                || lines.joined().contains(.progressBar(window: .automatic)))
        func shouldRemove(_ token: MenuBarLayoutToken) -> Bool {
            token == .hidden || (duplicateBalanceReset && (token == .resetCountdown || token == .resetAbsolute))
        }
        lines = lines.compactMap { line in
            var tokens = line
            while let index = tokens.firstIndex(where: shouldRemove) {
                tokens.remove(at: index)
                let left = tokens[..<index].lastIndex { !$0.isSpacing }.map { $0 + 1 } ?? 0
                let right = tokens[index...].firstIndex { !$0.isSpacing } ?? tokens.count
                if left == 0 || right == tokens.count {
                    tokens.removeSubrange(left..<right)
                } else if left < index, right > index {
                    // Prefer a visible separator over bare spaces, breaking ties to the right.
                    let keepRight = tokens[index..<right].contains(where: \.isVisibleSeparator)
                        || !tokens[left..<index].contains(where: \.isVisibleSeparator)
                    tokens.removeSubrange(keepRight ? left..<index : index..<right)
                }
            }
            return tokens.isEmpty ? nil : tokens
        }
    }

    static func pluginSummaryTitle(
        _ title: NSAttributedString, accessibilityLabel: String, highContrast: Bool) -> MenuBarLayoutRenderedTitle
    {
        MenuBarLayoutRenderedTitle(
            attributedTitle: title,
            accessibilityLabel: accessibilityLabel,
            leadingIcon: nil,
            statusImage: highContrast ? nil : self.statusImage(title: title, foregroundColor: .labelColor))
    }

    static func statusImage(
        title: NSAttributedString, foregroundColor: NSColor, verticalAdjustment: Int = 0) -> NSImage?
    {
        guard title.length > 0 else { return nil }
        // Preserve colored glyphs and attachments; monochrome attachment masks may join the template.
        let line = CTLineCreateWithAttributedString(title)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return nil }
        for run in runs {
            let runAttributes = CTRunGetAttributes(run) as NSDictionary
            let attributes = title.attributes(at: CTRunGetStringRange(run).location, effectiveRange: nil)
            guard attributes[.foregroundColor] as? NSColor == foregroundColor,
                  (attributes[.attachment] as? NSTextAttachment)?.image?.isTemplate != false,
                  let font = runAttributes[kCTFontAttributeName] as? NSFont,
                  !CTFontGetSymbolicTraits(font as CTFont).contains(.traitColorGlyphs)
            else { return nil }
        }
        let prepared = Self.prepareImageTitle(title, verticalAdjustment: verticalAdjustment)
        let size = NSSize(width: max(1, ceil(prepared.bounds.width)), height: 22)
        // Drawing handlers preserve the destination scale; the template lets AppKit own highlight and inactive tinting.
        // Capture immutable content only: AppKit can call the handler away from the main thread.
        let image = NSImage(size: size, flipped: false) { _ in
            prepared.title.draw(with: prepared.rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            return true
        }
        image.isTemplate = true
        return image
    }

    static func prepareImageTitle(
        _ title: NSAttributedString, x: CGFloat = 0, verticalAdjustment: Int = 0)
        -> (title: NSAttributedString, bounds: NSRect, rect: NSRect)
    {
        let fullRange = NSRange(location: 0, length: title.length)
        let unshifted = NSMutableAttributedString(attributedString: title)
        // Meter/pace runs bake their shift into attachment bounds instead of baselineOffset.
        // Undo each run's recorded shift so mixed rows normalize independently before centering.
        title.enumerateAttributes(in: fullRange) { attributes, range, _ in
            guard let shift = (attributes[Self.attachmentBaselineShiftKey] as? NSNumber)?.doubleValue,
                  shift != 0, let source = attributes[.attachment] as? NSTextAttachment else { return }
            let attachment = NSTextAttachment()
            attachment.image = source.image
            attachment.bounds = source.bounds.offsetBy(dx: 0, dy: -CGFloat(shift))
            unshifted.addAttribute(.attachment, value: attachment, range: range)
        }
        unshifted.removeAttribute(Self.attachmentBaselineShiftKey, range: fullRange)
        unshifted.removeAttribute(.baselineOffset, range: fullRange)
        let immutableTitle = NSAttributedString(attributedString: unshifted)
        let bounds = immutableTitle.boundingRect(
            with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        let y = floor((22 - bounds.height) / 2) - bounds.minY + CGFloat(verticalAdjustment)
        let rect = NSRect(x: x - bounds.minX, y: y, width: bounds.width, height: bounds.height)
        return (immutableTitle, bounds, rect)
    }

    /// nil == resolved to .hidden (render nothing, no separator). A returned .conditional
    /// means the id is dangling or the depth cap was hit; renderItem shows the placeholder.
    static func resolvedDisplayToken(
        _ token: MenuBarLayoutToken,
        data: MenuBarLayoutRenderData,
        conditionals: [UUID: MenuBarLayoutConditional],
        outcomes: [UUID: Bool],
        depth: Int = 0)
        -> MenuBarLayoutToken?
    {
        if data.provider.firstPartyProvider == nil {
            let missing: Bool = switch token {
            case let .percent(window) where window == .session || window == .weekly:
                self.window(window, data: data) == nil
            case .lanePercent(lane: .tertiary): data.tertiary == nil
            case let .extraPercent(id): data.extraWindow(id) == nil
            default: false
            }
            if missing { return .percent(window: .automatic) }
        }
        switch token {
        case .hidden: return nil
        case .extraResetCountdown, .extraResetAbsolute:
            return self.resetWindow(for: token, data: data) == nil ? nil : token
        case let .extraPercent(id), let .extraPace(id): return data.extraTitle(id) == nil ? nil : token
        case let .conditional(id):
            guard depth < MenuBarLayoutToken.maxConditionalDepth,
                  let conditional = conditionals[id],
                  let isTrue = outcomes[id]
            else { return token }
            let branch = isTrue ? conditional.thenToken : conditional.elseToken
            return self.resolvedDisplayToken(
                branch,
                data: data,
                conditionals: conditionals,
                outcomes: outcomes,
                depth: depth + 1)
        default: return token
        }
    }

    private static func automaticWindowLabel(data: MenuBarLayoutRenderData) -> (short: String, full: String)? {
        guard let automatic = data.automatic, data.automaticText == nil else { return nil }
        let semantic: [PercentWindow] = [.session, .weekly, .scopedWeekly]
        let lanes = MenuBarLayoutLane.allCases
        let extras = data.extraRateWindows.filter { data.extraTitle($0.id) != nil }
        // A label needs a match below and at least one distinct quota, ignoring aliases.
        guard [data.session, data.weekly, data.scopedWeekly, data.primary, data.secondary, data.tertiary]
            .contains(where: { $0 != nil && $0 != automatic })
            || extras.contains(where: { $0.window != nil && $0.window != automatic }) else { return nil }
        // Match the complete selected window, never its percentage or formatted pace alone.
        let matches = semantic.filter { self.window($0, data: data) == automatic }
        let laneMatches = lanes.filter { self.laneWindow($0, data: data) == automatic }
        let extraMatches = extras.filter { $0.window == automatic }
        let projectedAlias = laneMatches.count == 1 && extraMatches.count == 1
            && extraMatches[0].projectedLane(for: data.provider.firstPartyProvider) == laneMatches[0]
        guard projectedAlias || laneMatches.count + extraMatches.count <= 1 else { return nil }
        if matches.count == 1, let selected = matches.first {
            return self.windowLabels(selected, data: data)
        }
        guard matches.isEmpty else { return nil }
        if laneMatches.count == 1, let lane = laneMatches.first {
            let title = data.laneLabels.label(for: lane)
            return (self.laneShortLabel(lane, data: data) ?? String(title.prefix(1)).uppercased(), title)
        }
        guard laneMatches.isEmpty, extraMatches.count == 1, let extra = extraMatches.first,
              let title = data.extraTitle(extra.id)
        else { return nil }
        let short = self.namedExtraShortLabel(extra.id, data: data, showsFamilyTag: true) ?? title
        return (short, title)
    }

    private static func showsExtraFamilyTags(
        tokens: some Sequence<MenuBarLayoutToken>,
        data: MenuBarLayoutRenderData) -> Bool
    {
        guard let tags = data.descriptor?.menuBarMetrics.namedExtraFamilyTags, !tags.isEmpty else { return false }
        let families = Set(tokens.compactMap { token -> String? in
            let extra: MenuBarLayoutRenderExtra?
            switch token {
            case let .extraPercent(id): return tags[id]
            case let .percent(window):
                // Generic chips can select a different family. Match the full window, including its reset.
                guard let selected = self.window(window, data: data) else { return nil }
                extra = data.extraRateWindows.first { $0.window == selected }
            case let .lanePercent(lane):
                extra = data.extraRateWindows.first { $0.projectedLane(for: data.provider.firstPartyProvider) == lane }
            default: return nil
            }
            return extra.flatMap { tags[$0.id] }
        })
        return families.count > 1
    }

    private static func namedExtraShortLabel(
        _ id: String,
        data: MenuBarLayoutRenderData,
        showsFamilyTag: Bool) -> String?
    {
        let metrics = data.descriptor?.menuBarMetrics
        guard let label = metrics?.namedExtraShortLabels[id].map(L) else { return nil }
        guard let tag = metrics?.namedExtraFamilyTags[id], label.hasPrefix("\(tag) ") else { return label }
        let cadence = label.dropFirst(tag.count + 1)
        guard showsFamilyTag else { return String(cadence) }
        guard let title = data.extraRateWindows.first(where: { $0.id == id })?.title,
              let short = AntigravityQuotaFamilyVisibility.singleFamily(for: title)?.tag else { return label }
        return "\(short) \(cadence)"
    }

    private static func renderItem(
        _ item: MenuBarLayoutToken,
        data: MenuBarLayoutRenderData,
        icon: NSImage?,
        style: TokenStyle,
        options: MenuBarLayoutRenderOptions)
        -> RenderedToken
    {
        switch item {
        case .icon:
            guard let icon else {
                return style.text(self.missingValue, L("Icon unavailable"))
            }
            let height = style.iconHeight
            let width = icon.size.height > 0 ? icon.size.width * height / icon.size.height : height
            return style.icon(icon, width: width, accessibility: Self.iconAccessibilityText(data: data))
        case let .pace(window):
            let pace = Self.pace(window, data: data)
            return self.paceToken(
                pace.text,
                delta: pace.delta,
                accessibilityPrefix: item.editorLabel(provider: data.provider.firstPartyProvider),
                style: style,
                options: options)
        case let .extraPace(id):
            let extra = data.extraWindow(id)
            return self.paceToken(
                extra?.pace,
                delta: extra?.paceDelta,
                accessibilityPrefix: data.extraTitle(id).map { L("%@ %@", $0, L("display_mode_pace").lowercased()) }
                    ?? item.editorLabel(provider: data.provider.firstPartyProvider),
                style: style,
                options: options)
        case let .extraResetCountdown(id), let .extraResetAbsolute(id):
            let value = style.resets[item]?.value
            return style.text(value ?? "", value.map { L("%@: %@", data.extraTitle(id) ?? L("Usage"), $0) })
        case .resetCountdown, .resetAbsolute, .windowResetCountdown, .windowResetAbsolute:
            let window = item.resetWindow ?? .automatic
            let qualified = item != .resetCountdown && item != .resetAbsolute
            let label = qualified ? Self.windowLabels(window, data: data, showWindowLabels: false).full : L("Resets")
            let value = style.resets[item]?.value
            return style.optionalText(
                value,
                unavailable: qualified ? L(
                    "%@ unavailable",
                    item.editorLabel(provider: data.provider.firstPartyProvider))
                    : (item.resetIsAbsolute ? L("Reset time unavailable") : L("Reset countdown unavailable")),
                accessibility: value.map { qualified ? L("%@: %@", label, $0) : "\(label) \($0)" })
        case .runsOut, .runsOutCompact:
            let isCompact = item == .runsOutCompact
            return style.optionalText(
                isCompact ? data.runsOut.map(self.compactRunsOutText) : data.runsOut,
                unavailable: L("Run-out estimate unavailable"),
                accessibility: isCompact ? data.runsOut : nil)
        case .balance:
            return style.optionalText(data.balance, unavailable: L("%@ unavailable", L("Balance")))
        case .costToday:
            return style.optionalText(data.costToday, unavailable: L("Cost today unavailable"))
        case .costWindow:
            return style.optionalText(
                data.cost30d,
                unavailable: L("%@ unavailable", L("menu_bar_layout_token_cost_window")))
        case .separatorDot:
            return style.text("·")
        case let .separator(separator):
            return style.text(separator.glyph)
        case .space:
            return style.text(" ")
        case .hidden:
            return style.text("")
        case .conditional:
            // Reachable only for dangling id or depth cap; the resolver already expanded known conditionals.
            return style.text(self.missingValue, L("menu_bar_layout_conditional_unavailable"))
        case .providerName, .accountLabel, .percent, .lanePercent, .extraPercent, .tokensPerMinute, .tokensSparkline,
             .spendAmount, .spendBudget:
            return self.renderProviderTextItem(item, data: data, style: style, options: options)
        case .usageBar:
            guard let window = data.automatic else {
                return style.text(self.missingValue, L("Usage bar unavailable"))
            }
            let displayedPercent = window.percent(showUsed: options.showUsed)
            let filled = Int((displayedPercent.clamped(to: 0...100) / 100 * 3).rounded())
            let value = String(repeating: "▮", count: filled) + String(repeating: "▯", count: 3 - filled)
            return style.text(value, L("Usage bar, %d of 3 filled", filled))
        case let .progressBar(window):
            return self.progressBarToken(window, data: data, style: style, options: options)
        }
    }

    private static func prefixedValue(
        _ prefix: String,
        value: NSAttributedString,
        attributes: [NSAttributedString.Key: Any]) -> NSAttributedString
    {
        guard !prefix.isEmpty else { return value }
        let result = NSMutableAttributedString(string: "\(prefix) ", attributes: attributes)
        result.addAttribute(self.windowPrefixKey, value: prefix, range: NSRange(location: 0, length: result.length))
        result.append(value)
        return result
    }

    private static func alignWindowPrefixes(in title: NSMutableAttributedString, promotedIcon: Bool = false) {
        let text = title.string as NSString
        var prefixes: [(range: NSRange, width: CGFloat)] = []
        title.enumerateAttribute(self.windowPrefixKey, in: NSRange(
            location: 0,
            length: title.length))
        { value, range, _ in
            guard value != nil else { return }
            let line = text.lineRange(for: range)
            let leading = text.substring(with: NSRange(
                location: line.location,
                length: range.location - line.location))
            guard leading.isEmpty || (promotedIcon && line.location == 0 && leading == "\u{2009}") else { return }
            let prefix = NSMutableAttributedString(attributedString: title.attributedSubstring(from: NSRange(
                location: line.location, length: NSMaxRange(range) - line.location)))
            // Measure unpadded glyph advances, including whitespace, when composing previously rendered rows.
            prefix.removeAttribute(.kern, range: NSRange(location: 0, length: prefix.length))
            let width = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(prefix), nil, nil, nil)
            prefixes.append((NSRange(location: NSMaxRange(range) - 1, length: 1), CGFloat(width)))
        }
        guard prefixes.count == text.components(separatedBy: "\n").count,
              let width = prefixes.map(\.width).max() else { return }
        for prefix in prefixes {
            title.addAttribute(.kern, value: width - prefix.width, range: prefix.range)
        }
    }

    private static func windowLabels(
        _ window: PercentWindow,
        data: MenuBarLayoutRenderData,
        showWindowLabels: Bool = true) -> (short: String, full: String)
    {
        // Tagged lanes and Spend's currency stay visible even when window labels are hidden.
        if let lane = self.semanticLane(window, data: data), let tag = self.laneShortLabel(lane, data: data) {
            return (tag, data.laneLabels.label(for: lane))
        }
        switch window {
        case .session:
            let title = self.primaryLabel(data: data)
            let short = showWindowLabels
                ? title.flatMap(\.first).map { String($0).uppercased() } ?? self.sessionPrefix(data.session) : ""
            return (short, title ?? L("Session"))
        case .weekly:
            let title = data.provider.firstPartyProvider == nil ? data.laneLabels.secondary
                : window.providerLabel(provider: data.provider.firstPartyProvider)
            let short = showWindowLabels ? title.flatMap(\.first).map { String($0).uppercased() } ?? "W" : ""
            return (short, title ?? L("Weekly"))
        case .scopedWeekly:
            let short = showWindowLabels ? data.scopedWeeklyTitle.map { String($0.prefix(1)).uppercased() }
                ?? (data.provider.firstPartyProvider == nil ? "" : "F") : ""
            return (short, data.scopedWeeklyTitle ?? L("Scoped weekly"))
        case .automatic: return ("", L("Usage"))
        case .spend: return (data.spendCurrencySymbol, L("Spend"))
        }
    }

    private static func iconAccessibilityText(data: MenuBarLayoutRenderData) -> String {
        L("%@ icon", data.providerName ?? L("Provider"))
    }

    private static func renderProviderTextItem(
        _ item: MenuBarLayoutToken,
        data: MenuBarLayoutRenderData,
        style: TokenStyle,
        options: MenuBarLayoutRenderOptions)
        -> RenderedToken
    {
        func percent(
            _ window: MenuBarLayoutRenderWindow?, title: String, override: String? = nil)
            -> (text: String, accessibility: String)
        {
            guard let value = override ?? window?.percentText(
                showUsed: options.showUsed,
                estimated: data.quotaIsEstimated)
            else { return (Self.missingValue, L("%@ unavailable", title)) }
            return (value, L("%@ %@", title, value))
        }

        switch item {
        case let .percent(window):
            let labels = self.windowLabels(window, data: data, showWindowLabels: options.showWindowLabels)
            let value = percent(
                self.window(window, data: data),
                title: labels.full,
                override: window == .automatic ? data.automaticText : nil)
            let text = NSAttributedString(string: value.text, attributes: style.attributes)
            return (self.prefixedValue(labels.short, value: text, attributes: style.attributes), value.accessibility)
        case .providerName:
            return style.optionalText(data.providerName, unavailable: L("Provider name unavailable"))
        case .accountLabel:
            return style.optionalText(data.accountLabel, unavailable: L("Account unavailable"))
        case let .lanePercent(lane):
            let value = percent(self.laneWindow(lane, data: data), title: data.laneLabels.label(for: lane))
            let text = self.laneShortLabel(lane, data: data).map { "\($0) \(value.text)" } ?? value.text
            return style.text(text, value.accessibility)
        case let .extraPercent(id):
            let title = data.extraTitle(id) ?? L("Usage")
            let value = percent(data.extraWindow(id)?.window, title: title)
            let short = Self.namedExtraShortLabel(id, data: data, showsFamilyTag: style.showsExtraFamilyTags)
            return style.text(L("%@ %@", short ?? title, value.text), value.accessibility)
        case .spendAmount, .spendBudget:
            return style.optionalText(
                item == .spendBudget ? data.spendBudget : data.spendAmount,
                unavailable: L("%@ unavailable", item.editorLabel(provider: data.provider.firstPartyProvider)),
                prefix: L("Spend"))
        case .tokensPerMinute:
            return style.optionalText(
                data.tokensPerMinute.map { ProviderThroughputSection.count($0) + "/min" },
                unavailable: L("%@ unavailable", L("Tokens / min")))
        case .tokensSparkline:
            return self.sparklineToken(data: data, style: style, options: options)
        default:
            preconditionFailure("Expected a provider text, throughput, or spend token")
        }
    }

    private static func paceToken(
        _ pace: String?,
        delta: Double?,
        accessibilityPrefix: String,
        style: TokenStyle,
        options: MenuBarLayoutRenderOptions)
        -> RenderedToken
    {
        let neutralColor = Self.neutralForegroundColor(options)
        var neutral = style
        neutral.attributes[.foregroundColor] = neutralColor
        let rendered = neutral.optionalText(
            pace, unavailable: L("%@ unavailable", accessibilityPrefix), prefix: accessibilityPrefix)
        guard options.colorPace, let pace, !pace.isEmpty else { return rendered }

        var indicatorColor = neutralColor
        var isMonochrome = true
        if let delta, delta.isFinite, delta != 0 {
            // Use the same rounded numeric delta as the displayed text, never its localized sign.
            let color: NSColor = delta < 0 ? .systemGreen : .systemRed
            indicatorColor = options.isStale && !options.highContrast ? color
                .withAlphaComponent(0.5) : color
            isMonochrome = false
        }
        let result = Self.paceIndicator(color: indicatorColor, style: style, isMonochrome: isMonochrome)
        result.append(NSAttributedString(string: "\u{2009}", attributes: neutral.attributes))
        result.append(rendered.value)
        return (result, rendered.accessibilityText)
    }

    private static func compactRunsOutText(_ text: String) -> String {
        let nowLabel = L("Runs out now")
        if text.hasPrefix(nowLabel) {
            return "now" + text.dropFirst(nowLabel.count)
        }

        let marker = "\u{F8FF}"
        let localizedTemplate = L("Runs out in %@", marker)
        guard let markerRange = localizedTemplate.range(of: marker) else { return text }

        let prefix = localizedTemplate[..<markerRange.lowerBound]
        let suffix = localizedTemplate[markerRange.upperBound...]
        guard text.hasPrefix(prefix) else { return text }

        let withoutPrefix = text.dropFirst(prefix.count)
        guard !suffix.isEmpty,
              let suffixRange = withoutPrefix.range(of: suffix)
        else { return String(withoutPrefix) }
        return String(withoutPrefix[..<suffixRange.lowerBound]) + String(withoutPrefix[suffixRange.upperBound...])
    }

    /// High contrast keeps the full mark and both rows in the attributed-title path, so AppKit
    /// cannot dim just the mark on an inactive display. The handler preserves the destination scale.
    private static func spanningIconTitle(
        _ icon: NSImage,
        title: NSAttributedString,
        font: NSFont,
        options: MenuBarLayoutRenderOptions) -> NSAttributedString
    {
        let prepared = Self.prepareImageTitle(title, x: icon.size.width, verticalAdjustment: options.verticalAdjustment)
        let size = NSSize(width: max(1, ceil(icon.size.width + prepared.bounds.width)), height: 22)
        let mark = Self.offsetLeadingIcon(
            Self.attachmentImage(icon, tint: .labelColor), adjustment: options.verticalAdjustment)
        let iconRect = NSRect(
            x: 0,
            y: (size.height - mark.size.height) / 2,
            width: mark.size.width,
            height: mark.size.height)
        let appearance = NSAppearance(named: NSAppearance.Name(rawValue: options.appearanceName))
        // No renderer, options, mutable attributed strings, or actor-isolated state escapes here.
        let image = NSImage(size: size, flipped: false) { _ in
            let draw = {
                mark.draw(in: iconRect)
                prepared.title.draw(with: prepared.rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            if let appearance {
                appearance.performAsCurrentDrawingAppearance(draw)
            } else {
                draw()
            }
            return true
        }
        image.isTemplate = false
        let attachment = NSTextAttachment()
        attachment.image = image
        // NSStatusBarButton centers titles against the standard menu-bar system font rather than
        // the smaller stacked font; center the 22 pt attachment on that cap band.
        let attachmentY = floor((NSFont.systemFont(ofSize: NSFont.systemFontSize).capHeight - size.height) / 2)
        attachment.bounds = NSRect(x: 0, y: attachmentY, width: size.width, height: size.height)
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.font, value: font, range: NSRange(location: 0, length: result.length))
        return result
    }

    private static func offsetLeadingIcon(_ image: NSImage, adjustment: Int) -> NSImage {
        // Bake the offset into the surfaced image so the status button and preferences preview share it.
        // Cap the canvas at the 22 pt menu bar content height to avoid proportional downscaling.
        let maxShift = max(0, floor((22 - image.size.height) / 2))
        let shift = min(CGFloat(abs(adjustment)), maxShift)
        guard adjustment != 0, shift > 0 else { return image }

        let offsetImage = NSImage(
            size: NSSize(width: image.size.width, height: image.size.height + 2 * shift),
            flipped: false)
        { _ in
            image.draw(
                in: NSRect(
                    x: 0,
                    y: adjustment > 0 ? 2 * shift : 0,
                    width: image.size.width,
                    height: image.size.height))
            return true
        }
        offsetImage.isTemplate = image.isTemplate
        return offsetImage
    }

    static func attachmentImage(_ image: NSImage, tint: NSColor, isMonochrome: Bool = true) -> NSImage {
        guard image.isTemplate else { return image }

        // NSTextAttachment draws an NSImage directly instead of through an image cell, so AppKit does not
        // apply template tinting here. Keep a template image for monochrome status-item semantics while drawing its
        // mask with the dynamic foreground color. For provider-colored marks, keep isTemplate false so AppKit preserves
        // the tint.
        let tintedImage = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            tint.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        tintedImage.isTemplate = isMonochrome
        return tintedImage
    }

    private static func neutralForegroundColor(_ options: MenuBarLayoutRenderOptions) -> NSColor {
        options.highContrast ? .labelColor : options.isStale ? .secondaryLabelColor : .controlTextColor
    }

    /// Provider color is decoration; native monochrome owns stale, selected and accessible states.
    static func effectiveProviderTintColor(
        for provider: UsageProvider?,
        options: MenuBarLayoutRenderOptions) -> NSColor?
    {
        guard let provider, options.colorByProvider, !options.isHighlighted, !options.isStale, !options.highContrast,
              !options.appearanceName.localizedCaseInsensitiveContains("accessibility")
        else { return nil }
        let accent = ProviderAccentPalette.color(for: provider)
        guard self.meetsAppearanceContrast(accent: accent, appearanceName: options.appearanceName) else { return nil }
        return NSColor(srgbRed: accent.red, green: accent.green, blue: accent.blue, alpha: 1)
    }

    static func meetsAppearanceContrast(accent: ProviderColor, appearanceName: String) -> Bool {
        let isDark = appearanceName.localizedCaseInsensitiveContains("dark")
        guard isDark || appearanceName.localizedCaseInsensitiveContains("aqua")
            || appearanceName.localizedCaseInsensitiveContains("light") else { return false }
        // Conservative reference backgrounds allow more translucency than pure black/white.
        // Require lighter accents on dark bars and darker accents on light bars.
        let gray = isDark ? 0.25 : 0.85
        let background = self.relativeLuminance(of: ProviderColor(red: gray, green: gray, blue: gray))
        let luminance = self.relativeLuminance(of: accent)
        return isDark ? (luminance + 0.05) / (background + 0.05) >= 2
            : (background + 0.05) / (luminance + 0.05) >= 2
    }

    static func relativeLuminance(of color: ProviderColor) -> Double {
        func linear(_ value: Double) -> Double {
            let clamped = min(1, max(0, value))
            return clamped <= 0.04045 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    private static func laneWindow(
        _ lane: MenuBarLayoutLane,
        data: MenuBarLayoutRenderData)
        -> MenuBarLayoutRenderWindow?
    {
        switch lane {
        case .primary: data.primary
        case .secondary: data.secondary
        case .tertiary: data.tertiary
        }
    }

    private static func pace(
        _ percentWindow: PercentWindow,
        data: MenuBarLayoutRenderData)
        -> (text: String?, delta: Double?)
    {
        switch percentWindow {
        case .session: (data.sessionPace, data.metrics.sessionPaceDelta)
        case .weekly: (data.weeklyPace, data.metrics.weeklyPaceDelta)
        case .scopedWeekly: (nil, nil)
        case .automatic: (data.automaticPace, data.metrics.automaticPaceDelta)
        case .spend: (data.spendPace, data.metrics.spendPaceDelta)
        }
    }

    private static func primaryLabel(data: MenuBarLayoutRenderData) -> String? {
        guard let provider = data.provider.firstPartyProvider, let descriptor = data.descriptor
        else { return data.laneLabels.primary }
        if let label = descriptor.presentation.menuBarLayoutPrimaryLabel { return L(label) }
        let lane: MenuBarLayoutLane = descriptor.presentation.primarySemanticWindow == .session ? .primary : .secondary
        let label = data.laneLabels.label(for: lane)
        let renamedTaggedLane = !descriptor.menuBarMetrics.laneShortLabels.isEmpty
            && label != MenuBarLayoutLaneLabels(provider: provider, snapshot: nil).label(for: lane)
        guard (descriptor.metadata.usesDetailBackedWindow && data.session?.windowMinutes == nil) || renamedTaggedLane
        else { return nil }
        return label
    }

    private static func sessionPrefix(_ window: MenuBarLayoutRenderWindow?) -> String {
        guard let minutes = window?.windowMinutes, minutes > 0 else { return "S" }
        guard minutes.isMultiple(of: 60) else { return "\(minutes)m" }
        return "\(minutes / 60)h"
    }
}

extension MenuBarLayoutRenderer {
    private static func fontSize(size: MenuBarLayoutSize, isStacked: Bool) -> CGFloat {
        switch size {
        case .small: isStacked ? 8 : 11
        case .regular: isStacked ? 9 : NSFont.systemFontSize
        case .large: isStacked ? 10 : 14
        }
    }

    private static func iconHeight(size: MenuBarLayoutSize, isStacked: Bool) -> CGFloat {
        if isStacked {
            return size == .small ? 8 : 9
        }
        return size == .small ? 14 : 18
    }

    private static func sparklineToken(
        data: MenuBarLayoutRenderData,
        style: TokenStyle,
        options: MenuBarLayoutRenderOptions)
        -> RenderedToken
    {
        guard let graph = data.tokensSparkline,
              let image = graph.image(height: style.iconHeight, highlighted: options.isHighlighted)
        else {
            return style.text(self.missingValue, L("%@ unavailable", L("Tokens / min graph")))
        }
        let latest = graph.latest.map(ProviderThroughputSection.count) ?? "—"
        return style.icon(image, width: image.size.width, accessibility: L("Tokens per minute, latest %@", latest))
    }

    /// Provider-declared menu bar tag for a lane; nil keeps the lane's percentage bare. A snapshot-dependent
    /// lane label (Cursor's X Subscription "Weekly" pool) means the static tag no longer names that lane.
    private static func laneShortLabel(_ lane: MenuBarLayoutLane, data: MenuBarLayoutRenderData) -> String? {
        guard let provider = data.provider.firstPartyProvider, let descriptor = data.descriptor else { return nil }
        let labels = descriptor.menuBarMetrics.laneShortLabels
        guard !labels.isEmpty else { return nil }
        let staticLabels = MenuBarLayoutLaneLabels(provider: provider, snapshot: nil)
        guard data.laneLabels.label(for: lane) == staticLabels.label(for: lane) else { return nil }
        return switch lane {
        case .primary: labels[.primary]
        case .secondary: labels[.secondary]
        case .tertiary: labels[.tertiary]
        }
    }

    private static func semanticLane(_ window: PercentWindow, data: MenuBarLayoutRenderData) -> MenuBarLayoutLane? {
        guard let presentation = data.descriptor?.presentation else { return nil }
        if window == PercentWindow.forSemanticWindow(presentation.primarySemanticWindow) { return .primary }
        return window == PercentWindow.forSemanticWindow(presentation.secondarySemanticWindow) ? .secondary : nil
    }
}

extension MenuBarLayoutRenderer {
    /// Graphical progress bar for one semantic window, embedded as an `NSTextAttachment` so the
    /// status-item title keeps surrounding countdown text in the same line. The bar is a pre-tinted
    /// bitmap (AppKit does not template-tint attachments), so it is cached by fill/style like the
    /// rest of the title via `MenuBarLayoutTitleCache`.
    private static func progressBarToken(
        _ window: PercentWindow,
        data: MenuBarLayoutRenderData,
        style: TokenStyle,
        options: MenuBarLayoutRenderOptions)
        -> RenderedToken
    {
        let (prefix, accessibilityPrefix) = self.windowLabels(window, data: data)
        // Balance-backed automatic lanes (DeepSeek, DeepInfra, …) override the automatic percent with
        // text because the quota percent is meaningless. Never turn that override into a fake bar.
        if window == .automatic, let automaticText = data.automaticText {
            return style.text(automaticText, L("%@ %@", accessibilityPrefix, automaticText))
        }
        guard let rateWindow = self.window(window, data: data) else {
            return style.text(self.missingValue, L("%@ unavailable", accessibilityPrefix))
        }
        let percent = rateWindow.percent(showUsed: options.showUsed)
        let barSize = self.progressBarSize(size: options.size, font: style.font)
        let image = self.progressBarImage(
            fillPercent: percent,
            size: barSize,
            tint: style.foregroundColor,
            stale: options.isStale)
        let result = self.prefixedValue(
            prefix, value: self.attachmentText(image, style: style), attributes: style.attributes)
        let percentText = rateWindow.percentText(showUsed: options.showUsed, estimated: data.quotaIsEstimated)
        let accessibility = L("%@ %@", accessibilityPrefix, percentText)
        return (result, accessibility)
    }

    private static func paceIndicator(
        color: NSColor,
        style: TokenStyle,
        isMonochrome: Bool) -> NSMutableAttributedString
    {
        let height = style.font.capHeight
        let size = NSSize(width: height / 2, height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(rect: rect).fill()
            return true
        }
        image.isTemplate = isMonochrome
        return Self.attachmentText(image, style: style, color: color)
    }

    private static func progressBarSize(size: MenuBarLayoutSize, font: NSFont) -> NSSize {
        let height = max(5, (font.capHeight * 0.55).rounded())
        let width: CGFloat = if font.pointSize <= 9 {
            32
        } else if size == .small {
            36
        } else {
            44
        }
        return NSSize(width: width, height: height)
    }

    private static func progressBarImage(
        fillPercent: Double,
        size: NSSize,
        tint: NSColor,
        stale: Bool)
        -> NSImage
    {
        // Graphical counterpart to the persisted three-segment character usageBar.
        let alpha: CGFloat = stale ? 0.55 : 1.0
        let segmentCount = 5
        let gap: CGFloat = 2
        let corner = min(size.height, 3) / 2
        return NSImage(size: size, flipped: false) { rect in
            let segmentWidth = max(2, (rect.width - gap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount))
            let filled = Int((fillPercent.clamped(to: 0...100) / 100 * Double(segmentCount)).rounded())
            for index in 0..<segmentCount {
                let x = CGFloat(index) * (segmentWidth + gap)
                let box = NSRect(x: x, y: 0, width: segmentWidth, height: rect.height)
                let path = NSBezierPath(roundedRect: box, xRadius: corner, yRadius: corner)
                if index < filled {
                    tint.withAlphaComponent(alpha).setFill()
                    path.fill()
                } else {
                    tint.withAlphaComponent(0.45 * alpha).setStroke()
                    path.lineWidth = 1
                    path.stroke()
                }
            }
            return true
        }
    }

    /// Attachment runs drop `baselineOffset` so the glyph shift is not applied twice. The same
    /// shift is re-applied through `bounds.origin.y`, which is what AppKit actually uses to place
    /// `NSTextAttachment` images — without it the meter sits on the unshifted baseline and looks
    /// vertically off-center from the surrounding text (especially stacked rows at -3pt).
    private static func attachmentText(
        _ image: NSImage, style: TokenStyle, color: NSColor? = nil) -> NSMutableAttributedString
    {
        var attributes = style.attributes
        let shift = (attributes.removeValue(forKey: .baselineOffset) as? NSNumber)?.doubleValue ?? 0
        if shift != 0 { attributes[Self.attachmentBaselineShiftKey] = CGFloat(shift) }
        if let color { attributes[.foregroundColor] = color }
        let attachment = NSTextAttachment()
        attachment.image = image
        let y = ((style.font.capHeight - image.size.height) / 2).rounded() + CGFloat(shift)
        attachment.bounds = NSRect(origin: NSPoint(x: 0, y: y), size: image.size)
        let value = NSMutableAttributedString(attachment: attachment)
        value.addAttributes(attributes, range: NSRange(location: 0, length: value.length))
        return value
    }
}

extension MenuBarLayoutConditional {
    /// Left-fold over clauses; a predicate whose datum is unavailable evaluates false.
    ///
    /// `now` is a parameter rather than a field on `MenuBarLayoutRenderData` because the render data is
    /// a cache key: putting a constantly ticking clock in it would defeat `MenuBarLayoutTitleCache`.
    func evaluatesTrue(data: MenuBarLayoutRenderData, now: Date) -> Bool {
        guard let first = self.clauses.first else { return false }
        var result = Self.test(first.predicate, data: data, now: now)
        for clause in self.clauses.dropFirst() {
            let value = Self.test(clause.predicate, data: data, now: now)
            switch clause.combinator {
            case .or: result = result || value
            case .and, .none: result = result && value
            }
        }
        return result
    }

    private static func test(
        _ predicate: MenuBarConditionalPredicate,
        data: MenuBarLayoutRenderData,
        now: Date)
        -> Bool
    {
        guard let value = Self.value(for: predicate, in: data, now: now) else { return false }
        return predicate.comparison.evaluate(value, predicate.threshold)
    }

    // swiftlint:disable cyclomatic_complexity
    /// nil == the datum is unavailable, so the predicate evaluates false instead of comparing a
    /// fabricated zero. Percent and reset readings come from the render windows; pace, run-out, balance
    /// and cost come from `data.metrics`, whose display strings cannot be compared numerically.
    private static func value(
        for predicate: MenuBarConditionalPredicate,
        in data: MenuBarLayoutRenderData,
        now: Date)
        -> Double?
    {
        switch predicate.metric {
        case .session: data.session?.percent(showUsed: predicate.direction == .used)
        case .weekly: data.weekly?.percent(showUsed: predicate.direction == .used)
        case .scopedWeekly: data.scopedWeekly?.percent(showUsed: predicate.direction == .used)
        case .automatic: data.automatic?.percent(showUsed: predicate.direction == .used)
        case .spend: data.spend?.percent(showUsed: predicate.direction == .used)
        case .primaryLane: data.primary?.percent(showUsed: predicate.direction == .used)
        case .secondaryLane: data.secondary?.percent(showUsed: predicate.direction == .used)
        case .tertiaryLane: data.tertiary?.percent(showUsed: predicate.direction == .used)
        case .sessionResetsIn: self.hoursUntilReset(data.session, now: now)
        case .weeklyResetsIn: self.hoursUntilReset(data.weekly, now: now)
        case .scopedWeeklyResetsIn: self.hoursUntilReset(data.scopedWeekly, now: now)
        case .automaticResetsIn: self.hoursUntilReset(data.automatic, now: now)
        case .spendResetsIn: self.hoursUntilReset(data.spend, now: now)
        case .sessionPace: data.metrics.sessionPaceDelta
        case .weeklyPace: data.metrics.weeklyPaceDelta
        case .automaticPace: data.metrics.automaticPaceDelta
        case .spendPace: data.metrics.spendPaceDelta
        case .runsOutIn: data.metrics.runsOutMinutes.map { Double($0) / 60 }
        case .balance: predicate.direction == .used
            ? data.metrics.balanceUsedUSD
            : data.metrics.balanceRemainingUSD
        case .costToday: data.metrics.costTodayUSD
        case .costWindow: data.metrics.cost30dUSD
        case .spendAmount: predicate.direction == .used
            ? data.metrics.spendUsedUSD
            : data.metrics.spendRemainingUSD
        }
    }

    // swiftlint:enable cyclomatic_complexity

    /// Hours until the window resets. A window with no reset timestamp — or one whose reset already
    /// passed, meaning the snapshot has not caught up yet — has no countdown to compare, so the
    /// predicate evaluates false rather than firing a "resets soon" branch off stale data.
    private static func hoursUntilReset(_ window: MenuBarLayoutRenderWindow?, now: Date) -> Double? {
        guard let resetsAt = window?.resetsAt else { return nil }
        let seconds = resetsAt.timeIntervalSince(now)
        guard seconds > 0 else { return nil }
        return seconds / 3600
    }
}
