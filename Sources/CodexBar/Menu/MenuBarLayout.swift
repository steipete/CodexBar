import CodexBarCore
import Foundation

enum PercentWindow: String, CaseIterable, Codable, Hashable, Sendable {
    case session
    case weekly
    case scopedWeekly
    case automatic
    case spend

    /// Shared by the simplified picker and legacy layout migration.
    static func forMetric(
        _ metric: ProviderMenuBarMetric,
        primarySemanticWindow: ProviderSemanticWindow,
        secondarySemanticWindow: ProviderSemanticWindow) -> Self
    {
        switch metric {
        case .primary: self.forSemanticWindow(primarySemanticWindow)
        case .secondary: self.forSemanticWindow(secondarySemanticWindow)
        case .automatic, .primaryAndSecondary, .tertiary, .extraUsage, .average, .monthlyPlan: .automatic
        }
    }

    static func forSemanticWindow(_ window: ProviderSemanticWindow) -> Self {
        switch window {
        case .session: .session
        case .weekly: .weekly
        }
    }

    func providerLabel(provider: UsageProvider?) -> String? {
        guard let provider else { return nil }
        let presentation = ProviderDescriptorRegistry.descriptor(for: provider).presentation
        return switch self {
        case .session: presentation.menuBarLayoutPrimaryLabel.map(L)
        case .weekly: presentation.menuBarLayoutSecondaryLabel.map(L)
        case .scopedWeekly, .automatic, .spend: nil
        }
    }
}

/// Comparison unit of a conditional metric: drives the threshold range, the stepper increment, and the
/// unit label shown next to the threshold field.
enum MenuBarConditionalMetricKind: Sendable {
    case percent
    case signedPercent
    case hours
    case currencyUSD
}

/// What a conditional predicate measures. Persistence keys off the case names, so the first four keep
/// their original spelling: a library written before the metric set grew still decodes unchanged.
/// Declaration order is the editor picker's order: percentages, direct lanes, time to reset, pace,
/// run-out, money.
enum MenuBarConditionalMetric: String, CaseIterable, Codable, Hashable, Sendable {
    case session
    case weekly
    case scopedWeekly
    case automatic
    case spend
    case primaryLane
    case secondaryLane
    case tertiaryLane
    case sessionResetsIn
    case weeklyResetsIn
    case scopedWeeklyResetsIn
    case automaticResetsIn
    case spendResetsIn
    case sessionPace
    case weeklyPace
    case automaticPace
    case spendPace
    case runsOutIn
    case balance
    case costToday
    /// The raw value is the persisted discriminator from before the rename; saved rules must keep decoding.
    case costWindow = "cost30d"
    case spendAmount

    var kind: MenuBarConditionalMetricKind {
        switch self {
        case .session, .weekly, .scopedWeekly, .automatic, .spend,
             .primaryLane, .secondaryLane, .tertiaryLane:
            .percent
        case .sessionPace, .weeklyPace, .automaticPace, .spendPace:
            .signedPercent
        case .sessionResetsIn, .weeklyResetsIn, .scopedWeeklyResetsIn, .automaticResetsIn, .spendResetsIn,
             .runsOutIn:
            .hours
        case .balance, .costToday, .costWindow, .spendAmount:
            .currencyUSD
        }
    }

    /// Whether a used/remaining select applies. Percent windows and lanes expose both readings of the
    /// same window; balance exposes spend against remaining credit. Pace is already signed, and a reset
    /// countdown or a cost total has no complement.
    var supportsDirection: Bool {
        switch self {
        case .session, .weekly, .scopedWeekly, .automatic, .spend,
             .primaryLane, .secondaryLane, .tertiaryLane, .balance, .spendAmount:
            true
        default:
            false
        }
    }

    /// Whether the metric is read straight off a `RateWindow`, so refresh gates know to sign that
    /// window's raw values. Pace, run-out and money metrics come from upstream-resolved numbers instead.
    var readsRateWindow: Bool {
        switch self {
        case .session, .weekly, .scopedWeekly, .automatic, .spend,
             .primaryLane, .secondaryLane, .tertiaryLane,
             .sessionResetsIn, .weeklyResetsIn, .scopedWeeklyResetsIn, .automaticResetsIn, .spendResetsIn:
            true
        default:
            false
        }
    }

    /// Whether the metric's value moves with the clock rather than only with new provider data, so
    /// refresh scheduling must tick it. Pace compares actual use against elapsed time, and the run-out
    /// estimate counts down; reset countdowns are handled by their own exact wake-up instead.
    var isClockDerivedRate: Bool {
        switch self {
        case .sessionPace, .weeklyPace, .automaticPace, .spendPace, .runsOutIn: true
        default: false
        }
    }

    /// The V5 schema (0.75.0) predates the Spend metrics, so older library projections omit rules that read them.
    var hasV5Representation: Bool {
        switch self {
        case .spend, .spendResetsIn, .spendPace, .spendAmount: false
        default: true
        }
    }

    /// Whether a 0.54.0-era decoder has a case for this metric at all. That release shipped the
    /// conditional editor with only the four percent windows, and its synthesized `Codable` throws on
    /// any other raw value — which would take the whole persisted library down with it. The legacy
    /// projection written alongside the current library drops entries this returns `false` for.
    var hasLegacyRepresentation: Bool {
        switch self {
        case .session, .weekly, .scopedWeekly, .automatic: true
        default: false
        }
    }

    var thresholdRange: ClosedRange<Double> {
        switch self.kind {
        case .percent: 0...100
        case .signedPercent: -100...100
        // One year, so no realistic reset or run-out window is clamped.
        case .hours: 0...8760
        case .currencyUSD: 0...1_000_000
        }
    }

    var thresholdStep: Double {
        self.kind == .hours ? 0.5 : 1
    }

    /// Unit shown beside the threshold field and appended in the conditional summary.
    var thresholdUnit: String {
        switch self.kind {
        case .percent, .signedPercent: "%"
        case .hours: "h"
        case .currencyUSD: "USD"
        }
    }
}

enum MenuBarConditionalComparison: String, CaseIterable, Codable, Hashable, Sendable {
    case greaterThan
    case greaterThanOrEqual
    case lessThan
    case lessThanOrEqual

    var symbol: String {
        switch self {
        case .greaterThan: ">"
        case .greaterThanOrEqual: ">="
        case .lessThan: "<"
        case .lessThanOrEqual: "<="
        }
    }

    func evaluate(_ value: Double, _ threshold: Double) -> Bool {
        switch self {
        case .greaterThan: value > threshold
        case .greaterThanOrEqual: value >= threshold
        case .lessThan: value < threshold
        case .lessThanOrEqual: value <= threshold
        }
    }
}

enum MenuBarLayoutLane: String, CaseIterable, Codable, Hashable, Sendable {
    case primary
    case secondary
    case tertiary

    static func available(for provider: UsageProvider?, snapshot: UsageSnapshot? = nil) -> [Self] {
        guard let provider else { return [] }
        let capabilities = ProviderDescriptorRegistry.descriptor(for: provider).menuBarMetrics
        return Self.allCases.filter { lane in
            guard capabilities.supports(lane.providerMetric) else { return false }
            return lane != .tertiary || !capabilities.tertiaryRequiresWindow || snapshot?.tertiary != nil
        }
    }

    private var providerMetric: ProviderMenuBarMetric {
        switch self {
        case .primary: .primary
        case .secondary: .secondary
        case .tertiary: .tertiary
        }
    }
}

enum MenuBarConditionalCombinator: String, CaseIterable, Codable, Hashable, Sendable {
    case and
    case or
}

/// Which reading of a metric a predicate compares.
enum MenuBarConditionalDirection: String, CaseIterable, Codable, Hashable, Sendable {
    case used
    case remaining
}

struct MenuBarConditionalPredicate: Codable, Hashable, Sendable {
    var metric: MenuBarConditionalMetric
    /// Which reading of `metric` to compare. Normalized back to `.used` when the metric has no
    /// complement, so a stored direction can never contradict the metric.
    var direction: MenuBarConditionalDirection
    var comparison: MenuBarConditionalComparison
    var threshold: Double

    init(
        metric: MenuBarConditionalMetric,
        direction: MenuBarConditionalDirection = .used,
        comparison: MenuBarConditionalComparison,
        threshold: Double)
    {
        self.metric = metric
        self.direction = direction
        self.comparison = comparison
        self.threshold = threshold
    }

    private enum CodingKeys: String, CodingKey {
        case metric, direction, comparison, threshold
    }

    /// Predicates persisted before `direction` existed compared used percentages, so a missing key
    /// decodes as `.used` and keeps its original meaning. The synthesized decoder would instead reject
    /// the whole predicate.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.metric = try container.decode(MenuBarConditionalMetric.self, forKey: .metric)
        self.direction = try container.decodeIfPresent(MenuBarConditionalDirection.self, forKey: .direction)
            ?? .used
        self.comparison = try container.decode(MenuBarConditionalComparison.self, forKey: .comparison)
        self.threshold = try container.decode(Double.self, forKey: .threshold)
    }

    /// Clamps the threshold into the metric's unit range and drops a direction the metric cannot use.
    func normalized() -> Self {
        var copy = self
        copy.threshold = self.threshold.clamped(to: self.metric.thresholdRange)
        if !self.metric.supportsDirection {
            copy.direction = .used
        }
        return copy
    }
}

struct MenuBarConditionalClause: Codable, Hashable, Sendable {
    /// nil for the first clause; ignored-on-eval if set on the first.
    var combinator: MenuBarConditionalCombinator?
    var predicate: MenuBarConditionalPredicate
}

struct MenuBarLayoutConditional: Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var clauses: [MenuBarConditionalClause] // 1...4 after normalization
    var thenToken: MenuBarLayoutToken
    var elseToken: MenuBarLayoutToken

    init(
        id: UUID = UUID(),
        name: String = "",
        clauses: [MenuBarConditionalClause],
        thenToken: MenuBarLayoutToken,
        elseToken: MenuBarLayoutToken)
    {
        self.id = id
        self.name = name
        self.clauses = clauses
        self.thenToken = thenToken
        self.elseToken = elseToken
        self.normalize()
    }

    private mutating func normalize() {
        var normalized = self.clauses.prefix(4).map { clause in
            var clause = clause
            clause.predicate = clause.predicate.normalized()
            return clause
        }
        if normalized.isEmpty {
            normalized = [MenuBarConditionalClause(
                combinator: nil,
                predicate: MenuBarConditionalPredicate(metric: .session, comparison: .greaterThan, threshold: 0))]
        }
        normalized[0].combinator = nil
        self.clauses = Array(normalized)
    }

    /// Custom Codable so older persisted conditionals without `name` or `id` still decode.
    private enum CodingKeys: String, CodingKey {
        case id, name, clauses, thenToken, elseToken
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.clauses = try container.decode([MenuBarConditionalClause].self, forKey: .clauses)
        self.thenToken = try container.decode(MenuBarLayoutToken.self, forKey: .thenToken)
        self.elseToken = try container.decode(MenuBarLayoutToken.self, forKey: .elseToken)
        self.normalize()
    }

    static func makeDefault() -> MenuBarLayoutConditional {
        MenuBarLayoutConditional(
            clauses: [MenuBarConditionalClause(
                combinator: nil,
                predicate: MenuBarConditionalPredicate(metric: .session, comparison: .greaterThan, threshold: 0))],
            thenToken: .percent(window: .session),
            elseToken: .hidden)
    }

    /// Conditionals seeded into the library on a fresh install so the palette ships with useful,
    /// editable starting points instead of an empty list.
    ///
    /// Identities are fixed rather than generated: a layout that places a shipped conditional keeps
    /// resolving across launches, and once the user edits or clears the library the stored array wins,
    /// so a deleted entry is never reseeded.
    ///
    /// Percent thresholds compare the window's **used** percentage and countdown thresholds compare hours
    /// until the window resets, both matching `evaluatesTrue`.
    static func shippedLibrary() -> [MenuBarLayoutConditional] {
        [
            MenuBarLayoutConditional(
                id: self.fixedID("B715B1D1-8C1D-4E99-8050-2B5A4EF4B684"),
                name: L("menu_bar_layout_conditional_default_session_busy"),
                clauses: [self.clause(.session, .greaterThan, 50)],
                thenToken: .percent(window: .session),
                elseToken: .hidden),
            MenuBarLayoutConditional(
                id: self.fixedID("A1C3C131-1BB8-4248-A482-FAF3E403E6E1"),
                name: L("menu_bar_layout_conditional_default_weekly_high"),
                clauses: [self.clause(.weekly, .greaterThanOrEqual, 90)],
                thenToken: .percent(window: .weekly),
                elseToken: .hidden),
            MenuBarLayoutConditional(
                id: self.fixedID("DBF99E1D-D5ED-4D55-AD24-A4171479DA3A"),
                name: L("menu_bar_layout_conditional_default_session_spent"),
                clauses: [self.clause(.session, .greaterThanOrEqual, 95)],
                thenToken: .resetCountdown,
                elseToken: .percent(window: .session)),
            MenuBarLayoutConditional(
                id: self.fixedID("CB1EBADE-B813-4B70-A32D-0FC742DC97A6"),
                name: L("menu_bar_layout_conditional_default_either_high"),
                clauses: [
                    self.clause(.session, .greaterThan, 80),
                    self.clause(.weekly, .greaterThan, 80, combinator: .or),
                ],
                thenToken: .resetCountdown,
                elseToken: .hidden),
            MenuBarLayoutConditional(
                id: self.fixedID("4A4E53F8-CABC-4413-B7AA-6C6452A69FEC"),
                name: L("menu_bar_layout_conditional_default_scoped_weekly"),
                clauses: [self.clause(.scopedWeekly, .greaterThan, 60)],
                thenToken: .percent(window: .scopedWeekly),
                elseToken: .hidden),
            MenuBarLayoutConditional(
                id: self.fixedID("98257E78-8E87-4BE4-A917-73F98310143C"),
                // Composed from the two palette token labels it switches between, so the chip always
                // reads in the same words as the tokens themselves in every language.
                name: "\(L("menu_bar_layout_token_auto")) / \(L("menu_bar_layout_token_resets_in"))",
                clauses: [self.clause(.automatic, .greaterThanOrEqual, 1, direction: .remaining)],
                thenToken: .percent(window: .automatic),
                elseToken: .resetCountdown),
            MenuBarLayoutConditional(
                id: self.fixedID("BA292E63-E981-484D-BD7F-6D70058F1282"),
                name: L("menu_bar_layout_conditional_default_spend_high"),
                clauses: [self.clause(.spend, .greaterThanOrEqual, 90)],
                thenToken: .percent(window: .spend),
                elseToken: .hidden),
        ]
    }

    var v7Compatible: MenuBarLayoutConditional {
        var projected = self
        projected.thenToken = self.thenToken.v7Compatible
        projected.elseToken = self.elseToken.v7Compatible
        return projected
    }

    /// This conditional as a V6 build can read it: new separator glyphs in either branch become the dot.
    var v6Compatible: MenuBarLayoutConditional {
        var projected = self
        projected.thenToken = self.thenToken.v6Compatible
        projected.elseToken = self.elseToken.v6Compatible
        return projected
    }

    /// Every older projection derives from this one, so it also starts from the V6 mapping.
    var v4Compatible: MenuBarLayoutConditional {
        var projected = self
        projected.thenToken = self.thenToken.v6Compatible.v4Compatible
        projected.elseToken = self.elseToken.v6Compatible.v4Compatible
        return projected
    }

    /// This conditional as a 0.54.0-era release can read it, or nil when it cannot be represented.
    ///
    /// New window-selectable reset branches are also omitted because older token decoders reject them.
    /// Two predicate properties make an entry unreadable there. A metric outside the original four throws on decode
    /// and takes the whole array with it. A non-`.used` direction is worse than unreadable: the extra
    /// key is silently ignored by that release's synthesized decoder, so `session remaining > 80` would
    /// come back as `session used > 80` and render the opposite branch. Dropping the entry is the honest
    /// projection in both cases — a missing rule is visibly missing, an inverted one is not.
    var legacyCompatible: MenuBarLayoutConditional? {
        let readable = self.clauses.allSatisfy { clause in
            clause.predicate.metric.hasLegacyRepresentation && clause.predicate.direction == .used
        }
        let readableBranches = self.releasedCompatible != nil
        return readable && readableBranches ? self.v4Compatible : nil
    }

    /// v0.56.8 understands every predicate that predates Spend, but not explicit reset windows or named extras.
    var releasedCompatible: MenuBarLayoutConditional? {
        self.hasV5Representation
            && self.v4Compatible.thenToken.hasReleasedRepresentation
            && self.v4Compatible.elseToken.hasReleasedRepresentation ? self.v4Compatible : nil
    }

    /// The V3 schema predates named extra percentages but understands explicit reset windows.
    var v3Compatible: MenuBarLayoutConditional? {
        self.hasV5Representation
            && self.v4Compatible.thenToken.hasV3Representation
            && self.v4Compatible.elseToken.hasV3Representation ? self.v4Compatible : nil
    }

    var hasV5Representation: Bool {
        self.clauses.allSatisfy(\.predicate.metric.hasV5Representation)
            && self.thenToken.hasV5Representation
            && self.elseToken.hasV5Representation
    }

    private static func clause(
        _ metric: MenuBarConditionalMetric,
        _ comparison: MenuBarConditionalComparison,
        _ threshold: Double,
        direction: MenuBarConditionalDirection = .used,
        combinator: MenuBarConditionalCombinator? = nil)
        -> MenuBarConditionalClause
    {
        MenuBarConditionalClause(
            combinator: combinator,
            predicate: MenuBarConditionalPredicate(
                metric: metric,
                direction: direction,
                comparison: comparison,
                threshold: threshold))
    }

    /// The shipped identities are compile-time constants, so a malformed one is a programmer error
    /// rather than something to paper over with a fresh identity that would dangle placed references.
    private static func fixedID(_ string: String) -> UUID {
        guard let id = UUID(uuidString: string) else {
            preconditionFailure("Shipped conditional identity must be a valid UUID: \(string)")
        }
        return id
    }
}

/// Array element wrapper that tolerates one undecodable conditional instead of failing the whole
/// library. A conditional using a metric this build does not recognize — a downgrade reading a library
/// written by a newer release — must not take every other entry down with it; layouts referencing a
/// dropped entry already render the dangling-conditional placeholder.
struct LenientMenuBarLayoutConditional: Decodable {
    let value: MenuBarLayoutConditional?

    init(from decoder: Decoder) throws {
        self.value = try? MenuBarLayoutConditional(from: decoder)
    }
}

struct MenuBarLayoutLaneLabels: Hashable {
    let primary: String
    let secondary: String
    let tertiary: String

    init(provider: UsageProvider, snapshot: UsageSnapshot?) {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        let labels = snapshot.map {
            descriptor.presentation.rateWindowLabels(metadata: descriptor.metadata, snapshot: $0)
        }
        self.primary = L(labels?.primary ?? descriptor.metadata.sessionLabel)
        self.secondary = L(labels?.secondary ?? descriptor.metadata.weeklyLabel)
        self.tertiary = L(labels?.tertiary ?? descriptor.metadata.opusLabel ?? "Tertiary")
    }

    func label(for lane: MenuBarLayoutLane) -> String {
        switch lane {
        case .primary: self.primary
        case .secondary: self.secondary
        case .tertiary: self.tertiary
        }
    }
}

/// Visible glyphs for the separator chips. Raw values are persisted discriminators and must never change.
enum MenuBarLayoutSeparator: String, Codable, CaseIterable, Sendable {
    case pipe
    case slash
    case hyphen
    case bullet
    case diamond
    case hollowDiamond
    case tilde
    case doubleBar

    var accessibilityName: String {
        switch self {
        case .pipe: L("menu_bar_layout_separator_pipe")
        case .slash: L("menu_bar_layout_separator_slash")
        case .hyphen: L("menu_bar_layout_separator_hyphen")
        case .bullet: L("menu_bar_layout_separator_bullet")
        case .diamond: L("menu_bar_layout_separator_diamond")
        case .hollowDiamond: L("menu_bar_layout_separator_hollowDiamond")
        case .tilde: L("menu_bar_layout_separator_tilde")
        case .doubleBar: L("menu_bar_layout_separator_doubleBar")
        }
    }

    var glyph: String {
        switch self {
        case .pipe: "|"
        case .slash: "/"
        case .hyphen: "-"
        case .bullet: "•"
        case .diamond: "◆"
        case .hollowDiamond: "◇"
        case .tilde: "~"
        case .doubleBar: "‖"
        }
    }
}

enum MenuBarLayoutToken: Codable, Hashable, Sendable {
    case icon
    case providerName
    case accountLabel
    case percent(window: PercentWindow)
    case lanePercent(lane: MenuBarLayoutLane)
    /// Provider-specific named quota windows that do not fit the fixed monthly lane model.
    case extraPercent(id: String)
    /// Signed pace delta for a window, e.g. `+11%` when usage runs ahead of the sustainable rate.
    /// `runsOut` answers "when does this end"; this token answers "how far off the even rate am I".
    case pace(window: PercentWindow)
    case extraPace(id: String)
    case usageBar
    /// Graphical progress bar for a semantic window, drawn as an `NSTextAttachment` mini-bar.
    case progressBar(window: PercentWindow)
    case resetCountdown
    case resetAbsolute
    /// Explicit reset windows keep separate discriminators so persisted automatic tokens stay unchanged.
    case windowResetCountdown(window: PercentWindow)
    case windowResetAbsolute(window: PercentWindow)
    case extraResetCountdown(id: String)
    case runsOut
    case runsOutCompact
    case balance
    case costToday
    case tokensPerMinute
    case tokensSparkline
    case costWindow
    case spendAmount
    case spendBudget
    case separatorDot
    /// A visible separator glyph other than the original dot. Older builds read it as `separatorDot`.
    case separator(MenuBarLayoutSeparator)
    case space
    /// Renders nothing; used as a conditional branch value to hide output for the other case.
    case hidden
    /// References a library conditional by UUID. The conditional's content (clauses, branches) lives in
    /// the conditionals library; the layout stores only its identity.
    case conditional(id: UUID)

    /// Synthesized `Codable` keys each case by name; `costWindow` pins the discriminator written before the
    /// case was renamed, because 0.73.0 discards a persisted layout containing an unknown token.
    private enum CodingKeys: String, CodingKey {
        case icon, providerName, accountLabel, percent, lanePercent, extraPercent, pace, extraPace, usageBar
        case progressBar
        case resetCountdown, resetAbsolute, windowResetCountdown, windowResetAbsolute, extraResetCountdown
        case runsOut, runsOutCompact, balance, costToday, tokensPerMinute, tokensSparkline
        case costWindow = "cost30d"
        case spendAmount, spendBudget
        case separatorDot, separator, space, hidden, conditional
    }

    /// The semantic window read by a reset token, including the historical automatic variants.
    var resetWindow: PercentWindow? {
        switch self {
        case .resetCountdown, .resetAbsolute: .automatic
        case let .windowResetCountdown(window), let .windowResetAbsolute(window): window
        default: nil
        }
    }

    var resetIsAbsolute: Bool {
        switch self {
        case .resetAbsolute, .windowResetAbsolute: true
        default: false
        }
    }

    var selectedLane: MenuBarLayoutLane? {
        if case let .lanePercent(lane) = self { return lane }
        return nil
    }

    var isVisibleSeparator: Bool {
        switch self {
        case .separatorDot, .separator: true
        default: false
        }
    }

    /// V6 builds discard a layout holding an unknown token, so every new glyph reads as the original dot there.
    var v6Compatible: MenuBarLayoutToken {
        if case .separator = self { return .separatorDot }
        return self.v7Compatible
    }

    var v7Compatible: MenuBarLayoutToken {
        if case .extraResetCountdown = self { return .hidden }
        if case let .extraPace(id) = self { return .extraPercent(id: id) }
        return self
    }

    /// Keep the selected window readable without putting a new discriminator in the V4 keys.
    /// Tokens-per-minute postdate V4: as a conditional branch they render nothing in older releases.
    var v4Compatible: MenuBarLayoutToken {
        switch self {
        case let .progressBar(window): .percent(window: window)
        case .tokensPerMinute, .tokensSparkline: .hidden
        default: self
        }
    }

    /// V4 layouts drop tokens that postdate it instead of leaving hidden placeholders in a line.
    var hasV4Representation: Bool {
        switch self {
        case .tokensPerMinute, .tokensSparkline: false
        default: true
        }
    }

    /// V5 layouts drop Spend tokens: 0.75.0 decodes V5 and has no Spend cases.
    var hasV5Representation: Bool {
        switch self {
        case .spendAmount, .spendBudget: false
        case let .percent(window), let .pace(window), let .progressBar(window),
             let .windowResetCountdown(window), let .windowResetAbsolute(window): window != .spend
        default: true
        }
    }

    /// Tokens without an older representation are dropped after mapping graphical bars to percentages.
    var hasReleasedRepresentation: Bool {
        switch self {
        case .extraPercent, .windowResetCountdown, .windowResetAbsolute, .progressBar, .tokensPerMinute,
             .tokensSparkline: false
        default: true
        }
    }

    var hasV3Representation: Bool {
        switch self {
        case .extraPercent, .progressBar, .tokensPerMinute, .tokensSparkline: false
        default: true
        }
    }

    var hasLegacyRepresentation: Bool {
        switch self {
        case .conditional, .extraPercent, .hidden, .windowResetCountdown, .windowResetAbsolute,
             .progressBar, .tokensPerMinute, .tokensSparkline: false
        default: true
        }
    }

    /// Maps `lanePercent` onto tokens a 0.53.x decoder already understands so a downgrade keeps a
    /// layout instead of dropping the whole blob. Direct lanes follow the provider's semantic
    /// windows: Kimi's primary is weekly, so a Kimi override does not swap 7-day and 5-hour.
    func legacyCompatible(for provider: UsageProvider? = nil) -> MenuBarLayoutToken {
        switch self {
        case let .lanePercent(lane):
            .percent(window: MenuBarLayout.legacyPercentWindow(for: lane, provider: provider))
        default:
            self
        }
    }
}

enum MenuBarLayoutNamedExtra {
    static func title(id: String) -> String? {
        ProviderDescriptorRegistry.all.lazy.compactMap { $0.menuBarMetrics.namedExtras[id] }.first
    }

    static func projectedWindows(provider: UsageProvider?, snapshot: UsageSnapshot?) -> [NamedRateWindow] {
        provider == .cursor
            ? snapshot.map(CursorProviderDescriptor.menuBarExtras) ?? [] : snapshot?.extraRateWindows ?? []
    }

    static func windows(
        provider: UsageProvider?,
        snapshot: UsageSnapshot?,
        includeUnavailable: Bool = false,
        includeDynamic: Bool = false) -> [NamedRateWindow]
    {
        guard let provider else { return [] }
        let definitions = ProviderDescriptorRegistry.descriptor(for: provider).menuBarMetrics.namedExtras
        let windows = Self.projectedWindows(provider: provider, snapshot: snapshot)
        return windows.filter {
            (definitions[$0.id] != nil || (includeDynamic && Self.isDynamicAntigravityQuota(
                id: $0.id, provider: provider)))
                && (includeUnavailable || ($0.usageKnown && !$0.window.isSyntheticPlaceholder
                        && $0.window.usedPercent.isFinite))
        }
    }

    static func isDynamicAntigravityQuota(id: String, provider: UsageProvider?) -> Bool {
        // Provider-specific by design: Antigravity reports family buckets beyond its static named-quota catalog.
        provider == .antigravity && AntigravityStatusSnapshot.isQuotaSummaryWindowID(id)
    }

    static func dynamicTitle(id: String, provider: UsageProvider?, snapshot: UsageSnapshot? = nil) -> String? {
        guard self.isDynamicAntigravityQuota(id: id, provider: provider) else { return nil }
        return snapshot?.extraRateWindows?.first { $0.id == id }?.title
            ?? id.replacingOccurrences(of: "antigravity-quota-summary-", with: "")
            .replacingOccurrences(of: "-", with: " ")
    }

    static func availableTokens(provider: UsageProvider?, snapshot: UsageSnapshot?) -> [MenuBarLayoutToken] {
        self.windows(provider: provider, snapshot: snapshot).map { .extraPercent(id: $0.id) }
    }

    static func availablePaceTokens(provider: UsageProvider?, snapshot: UsageSnapshot?) -> [MenuBarLayoutToken] {
        self.windows(provider: provider, snapshot: snapshot)
            .filter { $0.window.windowMinutes != nil }
            .map { .extraPace(id: $0.id) }
    }

    static func availableResetTokens(provider: UsageProvider?, snapshot: UsageSnapshot?) -> [MenuBarLayoutToken] {
        self.windows(provider: provider, snapshot: snapshot, includeDynamic: true)
            .map { .extraResetCountdown(id: $0.id) }
    }
}

enum MenuBarLayoutSemanticWindowResolver {
    static func windows(
        provider: UsageProvider,
        snapshot: UsageSnapshot?)
        -> ProviderSemanticWindows
    {
        guard let snapshot else { return ProviderSemanticWindows(session: nil, weekly: nil) }
        return ProviderDescriptorRegistry.descriptor(for: provider).presentation
            .semanticWindows(snapshot: snapshot)
    }

    static func scopedWeeklyNamedWindow(snapshot: UsageSnapshot?) -> NamedRateWindow? {
        snapshot?.claudeScopedWeeklyWindow
    }
}

enum MenuBarLayoutBalanceResolver {
    static func legacyBalance(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        showsOptionalCredits: Bool = true) -> String?
    {
        guard ProviderDescriptorRegistry.descriptor(for: provider).presentation.legacyMenuBarShowsBalance else {
            return nil
        }
        return self.balance(provider: provider, snapshot: snapshot, showsOptionalCredits: showsOptionalCredits)
    }

    static func balance(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        codexCredits: CreditsSnapshot? = nil,
        showsOptionalCredits: Bool = true)
        -> String?
    {
        // Provider-specific by design: shared extraction for stored layouts, previews, and legacy text.
        // Explicit Balance tokens can coexist with quota windows; automatic callers select the fallback.
        switch provider {
        case .codex:
            guard let codexCredits, codexCredits.balanceReadSucceeded else { return nil }
            return codexCredits.remaining.rounded().formatted(
                .number.precision(.fractionLength(0)).locale(Locale(identifier: "en_US")))
        case .deepseek:
            return MenuBarDisplayText.deepSeekBalanceText(snapshot: snapshot)
        case .deepinfra:
            guard let detail = snapshot?.primary?.resetDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let balanceDetail = detail.components(separatedBy: " · ").dropLast().last?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                      balanceDetail.hasPrefix("$"),
                      let value = balanceDetail.split(separator: " ", maxSplits: 1).first
            else { return nil }
            return (balanceDetail.contains(" owed") ? "-" : "") + String(value)
        case .moonshot:
            return MenuBarDisplayText.prefixedValue(
                from: snapshot?.loginMethod(for: provider), prefix: "Balance:", removingSuffix: "")?
                .split(separator: "·", maxSplits: 1).first?.trimmingCharacters(in: .whitespacesAndNewlines)
        case .mistral:
            return MenuBarDisplayText.prefixedValue(
                from: snapshot?.identity?.loginMethod, prefix: "API spend:", removingSuffix: " this month")
        case .opencodego:
            guard let cost = snapshot?.providerCost, cost.period == "Zen balance" else { return nil }
            return UsageFormatter.currencyString(cost.used, currencyCode: cost.currencyCode)
        case .mimo, .hyper:
            return snapshot?.detailRow(label: "Balance")?.value.components(separatedBy: " (Paid:").first
        default:
            let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
            let labels = descriptor.presentation.menuBarBalanceDetailLabels
                ?? (descriptor.metadata.balanceOnly ? ["Balance"] : [])
            let prepaid = self.prepaidBalanceCost(
                provider: provider,
                snapshot: snapshot,
                showsOptionalCredits: showsOptionalCredits)
            if let prepaid, let balance = prepaid.balance {
                return UsageFormatter.currencyString(balance, currencyCode: prepaid.currencyCode)
            }
            let policy = descriptor.presentation.optionalDetails
            let details = (snapshot?.details ?? []).filter { section in
                showsOptionalCredits || (!policy.hidesAllWithoutOptionalUsage
                    && section.title.map(policy.hiddenTitlesWithoutOptionalUsage.contains) != true)
            }
            if self.ownsSnapshot(provider: provider, snapshot: snapshot),
               let balance = labels.lazy.compactMap({ label in
                   details.lazy.flatMap(\.rows).first { $0.label == label }?.value
               }).first
            { return balance }
            guard descriptor.presentation.menuBarBalanceDetailLabels == nil else { return nil }
            guard descriptor.presentation.planRow.stripsBalancePrefix else { return nil }
            return MenuBarDisplayText.prefixedValue(
                from: snapshot?.loginMethod(for: provider), prefix: "Balance:", removingSuffix: "")
        }
    }

    /// USD amounts for balance predicates. OpenRouter retains its displayed detail-row precision;
    /// providers declaring prepaid cost balances use the reported amount without currency conversion.
    static func balanceAmountsUSD(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        showsOptionalCredits: Bool = true)
        -> (remaining: Double?, used: Double?)
    {
        // Provider-specific by design: OpenRouter reports credit amounts in its "Credits" detail rows.
        guard provider == .openrouter else {
            let prepaid = self.prepaidBalanceCost(
                provider: provider,
                snapshot: snapshot,
                showsOptionalCredits: showsOptionalCredits)
            guard let cost = prepaid, cost.currencyCode.caseInsensitiveCompare("USD") == .orderedSame
            else { return (nil, nil) }
            return (cost.balance, nil)
        }
        return (
            self.amount(snapshot?.detailRow(label: "Remaining")?.value),
            self.amount(snapshot?.detailRow(label: "Used")?.value))
    }

    /// Providers declaring `menuBarBalanceUsesPrepaidCost` get the Balance token without a case above. Like the
    /// provider's menu card, the amount follows the optional credits setting, even for a retained snapshot.
    static func prepaidBalanceCost(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        showsOptionalCredits: Bool)
        -> ProviderCostSnapshot?
    {
        guard showsOptionalCredits, let cost = snapshot?.providerCost, cost.balance != nil,
              ProviderDescriptorRegistry.descriptor(for: provider).presentation.menuBarBalanceUsesPrepaidCost,
              self.ownsSnapshot(provider: provider, snapshot: snapshot)
        else { return nil }
        return cost
    }

    private static func ownsSnapshot(provider: UsageProvider, snapshot: UsageSnapshot?) -> Bool {
        snapshot?.identity?.providerID == nil || snapshot?.identity?.providerID == provider.instanceID
    }

    private static func amount(_ text: String?) -> Double? {
        guard let text else { return nil }
        return Double(text.filter { $0.isNumber || $0 == "." || $0 == "-" })
    }
}

enum MenuBarLayoutCostResolver {
    static func values(
        snapshot: CostUsageTokenSnapshot?,
        preferredCurrencyCode: String,
        now: Date,
        calendar: Calendar = .current) -> MenuBarLayoutCostValues
    {
        let sourceCurrencyCode = snapshot?.currencyCode ?? "USD"
        let todayAmount = Self.todayCostUSD(snapshot: snapshot, now: now, calendar: calendar)
        let last30DaysAmount = snapshot?.last30DaysCostUSD
        let todayUnpriced = snapshot.flatMap {
            CostUsageTokenSnapshot.entry(in: $0.daily, forLocalDayContaining: now, calendar: calendar)
        }?.unpricedRequestCount ?? 0
        let partialScan = snapshot?.historyScanIsPartial == true
        let todayIsPartial = partialScan || todayUnpriced > 0
        let historyIsPartial = partialScan || snapshot?.daily.contains { ($0.unpricedRequestCount ?? 0) > 0 } == true
        let display = { (value: Double, partial: Bool) in
            let formatted = UsageFormatter.convertedCostString(
                value,
                preferredCurrency: preferredCurrencyCode,
                providerCurrency: sourceCurrencyCode)
            guard snapshot?.costProvenance == .listPriceEstimate else { return formatted }
            return L("Estimated: %@", partial ? "≥" + formatted : formatted)
        }
        // Thresholds are USD. `convertedCost` hands back the source amount unchanged when no rate exists,
        // so trusting its value alone would compare €6 against a $5 threshold. Keep the datum only when
        // the conversion actually landed in USD; otherwise the predicate sees no value and evaluates
        // false, which is the same contract as a metric the provider does not report.
        let toUSD = { (value: Double) -> Double? in
            let converted = UsageFormatter.convertedCost(
                value,
                preferredCurrency: "USD",
                providerCurrency: sourceCurrencyCode)
            return converted.currencyCode == "USD" ? converted.value : nil
        }
        return MenuBarLayoutCostValues(
            today: todayAmount.map { display($0, todayIsPartial) },
            last30Days: last30DaysAmount.map { display($0, historyIsPartial) },
            todayUSD: todayAmount.flatMap(toUSD),
            last30DaysUSD: last30DaysAmount.flatMap(toUSD))
    }

    static func todayCostUSD(
        snapshot: CostUsageTokenSnapshot?,
        now: Date,
        calendar: Calendar = .current)
        -> Double?
    {
        guard let snapshot else { return nil }
        return CostUsageTokenSnapshot.entry(
            in: snapshot.daily,
            forLocalDayContaining: now,
            calendar: calendar)?.costUSD
    }
}

struct MenuBarLayout: Codable, Hashable, Sendable {
    static let defaultLayout = MenuBarLayout(lines: [[.icon, .percent(window: .automatic)]])

    let lines: [[MenuBarLayoutToken]]

    init(lines: [[MenuBarLayoutToken]]) {
        self.lines = Self.normalizedLines(lines)
    }

    private enum CodingKeys: String, CodingKey {
        case lines
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(lines: container.decode([[MenuBarLayoutToken]].self, forKey: .lines))
    }

    private static func normalizedLines(_ lines: [[MenuBarLayoutToken]]) -> [[MenuBarLayoutToken]] {
        guard let firstContentLine = lines.firstIndex(where: { !$0.isEmpty }) else {
            return self.defaultLayout.lines
        }
        return Array(lines[firstContentLine...].prefix(2))
    }

    var selectedLanes: Set<MenuBarLayoutLane> {
        Set(self.lines.joined().compactMap(\.selectedLane))
    }

    func v7Compatible() -> MenuBarLayout {
        self.projected { $0.v7Compatible }
    }

    /// Readable by V6 builds, which discard a layout with an unknown token: new separators become the dot.
    func v6Compatible() -> MenuBarLayout {
        self.projected { $0.v6Compatible }
    }

    func v5Compatible() -> MenuBarLayout {
        self.v6Compatible().projected { $0.hasV5Representation ? $0 : nil }
    }

    func v4Compatible() -> MenuBarLayout {
        self.v5Compatible().projected { $0.hasV4Representation ? $0.v4Compatible : nil }
    }

    /// Preserve v0.56.8 tokens, dropping reset selections and named extras that release cannot decode.
    func releasedCompatible() -> MenuBarLayout {
        self.v4Compatible().projected { $0.hasReleasedRepresentation ? $0 : nil }
    }

    /// Projection readable by the V3 decoder shipped before named extra percentages.
    /// Unlike the V2 projection, it deliberately keeps explicit reset-window tokens.
    func v3Compatible() -> MenuBarLayout {
        self.v4Compatible().projected { $0.hasV3Representation ? $0 : nil }
    }

    /// Older-readable projection of this layout. Graphical bars become percentages; tokens with no
    /// older representation are dropped. A line left empty by that filtering is dropped too, and a layout
    /// with nothing left falls back to `defaultLayout` via `MenuBarLayout(lines:)` normalization.
    func legacyCompatible(for provider: UsageProvider? = nil) -> MenuBarLayout {
        self.v4Compatible().projected { $0.hasLegacyRepresentation ? $0.legacyCompatible(for: provider) : nil }
    }

    private func projected(_ transform: (MenuBarLayoutToken) -> MenuBarLayoutToken?) -> MenuBarLayout {
        let projected = self.lines.map { line in
            let kept = line.compactMap(transform)
            // A row reduced to spacing by dropped tokens would render blank or a lone dot in the older release.
            return kept.count < line.count && kept.allSatisfy { $0.isVisibleSeparator || $0 == .space } ? [] : kept
        }
        // Keep a trailing empty line only when the layout was already stacked with an empty line,
        // so an older release does not inherit a blank stacked row created purely by filtering.
        let compacted = projected.enumerated().filter { index, line in
            !line.isEmpty || self.lines[index].isEmpty
        }.map(\.element)
        return MenuBarLayout(lines: compacted)
    }
}

/// Keep each persisted generation readable by the releases that understand it.
enum MenuBarLayoutUserDefaultsKey {
    static let layout = "menuBarLayout"
    static let layoutReleased = "menuBarLayoutV2"
    static let layoutV3 = "menuBarLayoutV3"
    static let layoutV4 = "menuBarLayoutV4"
    static let layoutV5 = "menuBarLayoutV5"
    static let layoutV6 = "menuBarLayoutV6"
    static let layoutV7 = "menuBarLayoutV7"
    static let layoutCurrent = "menuBarLayoutV8"
    static let overrides = "menuBarLayoutOverrides"
    static let overridesReleased = "menuBarLayoutOverridesV2"
    static let overridesV3 = "menuBarLayoutOverridesV3"
    static let overridesV4 = "menuBarLayoutOverridesV4"
    static let overridesV5 = "menuBarLayoutOverridesV5"
    static let overridesV6 = "menuBarLayoutOverridesV6"
    static let overridesV7 = "menuBarLayoutOverridesV7"
    static let overridesCurrent = "menuBarLayoutOverridesV8"
    static let conditionals = "menuBarLayoutConditionals"
    static let conditionalsReleased = "menuBarLayoutConditionalsV2"
    static let conditionalsV3 = "menuBarLayoutConditionalsV3"
    static let conditionalsV4 = "menuBarLayoutConditionalsV4"
    static let conditionalsV5 = "menuBarLayoutConditionalsV5"
    static let conditionalsV6 = "menuBarLayoutConditionalsV6"
    static let conditionalsV7 = "menuBarLayoutConditionalsV7"
    static let conditionalsCurrent = "menuBarLayoutConditionalsV8"
}

enum MenuBarLayoutPreset: String, CaseIterable, Identifiable, Sendable {
    case iconAndPercent
    case iconOnly
    case percentAndReset
    case compactStacked
    case barsStacked
    case custom

    var id: String {
        self.rawValue
    }

    var layout: MenuBarLayout? {
        switch self {
        case .iconAndPercent:
            MenuBarLayout(lines: [[.icon, .percent(window: .automatic)]])
        case .iconOnly:
            MenuBarLayout(lines: [[.icon]])
        case .percentAndReset:
            MenuBarLayout(lines: [[
                .icon,
                .percent(window: .automatic),
                .separatorDot,
                .resetCountdown,
            ]])
        case .compactStacked:
            MenuBarLayout(lines: [
                [.percent(window: .session)],
                [.percent(window: .weekly)],
            ])
        case .barsStacked:
            MenuBarLayout(lines: [
                [.progressBar(window: .session), .windowResetCountdown(window: .session)],
                [.progressBar(window: .weekly), .windowResetCountdown(window: .weekly)],
            ])
        case .custom:
            nil
        }
    }

    static func matching(_ layout: MenuBarLayout) -> Self {
        allCases.first { $0.layout == layout } ?? .custom
    }
}

enum MenuBarLayoutSize: String, CaseIterable, Identifiable, Sendable {
    case small
    case regular
    case large

    var id: String {
        self.rawValue
    }
}

enum MenuBarLayoutGap: String, CaseIterable, Identifiable, Sendable {
    case tight
    case regular

    var id: String {
        self.rawValue
    }
}

struct MenuBarLayoutResolution: Equatable {
    let layout: MenuBarLayout
    let usesLegacyRendering: Bool

    static func stored(_ layout: MenuBarLayout) -> Self {
        Self(layout: layout, usesLegacyRendering: false)
    }

    static func legacy(
        displayMode: MenuBarDisplayMode,
        metricPreference: MenuBarMetricPreference,
        resetTimeDisplayStyle: ResetTimeDisplayStyle,
        provider: UsageProvider? = nil)
        -> Self
    {
        Self(
            layout: MenuBarLayout.migrated(
                displayMode: displayMode,
                metricPreference: metricPreference,
                resetTimeDisplayStyle: resetTimeDisplayStyle,
                provider: provider),
            usesLegacyRendering: true)
    }
}

extension MenuBarLayout {
    static func migrated(
        displayMode: MenuBarDisplayMode,
        metricPreference: MenuBarMetricPreference,
        resetTimeDisplayStyle: ResetTimeDisplayStyle,
        provider: UsageProvider? = nil)
        -> MenuBarLayout
    {
        let icon: MenuBarLayoutToken = .icon
        // Provider-specific by design: OpenRouter Automatic historically renders remaining credit balance.
        if provider == .openrouter, metricPreference == .automatic {
            return MenuBarLayout(lines: [[icon, .balance]])
        }
        switch displayMode {
        case .percent:
            if metricPreference == .primaryAndSecondary {
                return MenuBarLayout(lines: [[
                    icon,
                    .percent(window: Self.percentWindow(for: .primary, provider: provider)),
                    .separatorDot,
                    .percent(window: Self.percentWindow(for: .secondary, provider: provider)),
                ]])
            }
            return MenuBarLayout(lines: [[
                icon,
                .percent(window: Self.percentWindow(for: metricPreference, provider: provider)),
            ]])
        case .pace:
            return MenuBarLayout(lines: [[icon, .runsOut]])
        case .both:
            return MenuBarLayout(lines: [[
                icon,
                .percent(window: Self.percentWindow(for: metricPreference, provider: provider)),
                .separatorDot,
                .runsOut,
            ]])
        case .resetTime:
            let resetItem = resetTimeDisplayStyle == .absolute
                ? MenuBarLayoutToken.resetAbsolute
                : MenuBarLayoutToken.resetCountdown
            return MenuBarLayout(lines: [[icon, resetItem]])
        }
    }

    private static func percentWindow(
        for preference: MenuBarMetricPreference,
        provider: UsageProvider?)
        -> PercentWindow
    {
        guard preference == .primary || preference == .secondary else { return .automatic }
        let presentation = ProviderDescriptorRegistry.descriptor(for: provider ?? .codex).presentation
        return PercentWindow.forMetric(
            preference.providerMetric,
            primarySemanticWindow: presentation.primarySemanticWindow,
            secondarySemanticWindow: presentation.secondarySemanticWindow)
    }

    static func legacyPercentWindow(for lane: MenuBarLayoutLane, provider: UsageProvider?) -> PercentWindow {
        switch lane {
        case .primary: self.percentWindow(for: .primary, provider: provider)
        case .secondary: self.percentWindow(for: .secondary, provider: provider)
        case .tertiary: .automatic
        }
    }
}

enum MenuBarLayoutPersistence {
    struct EncodedGenerations {
        let current: Data
        let v7: Data
        let v6: Data
        let v5: Data
        let v4: Data
        let v3: Data
        let released: Data
        let legacy: Data
    }

    /// Reconcile V2 against V1, then V3 against that result, and so on up to V8 against V7.
    static func preferredLayout(
        current: MenuBarLayout?,
        v7: MenuBarLayout? = nil,
        v6: MenuBarLayout? = nil,
        v5: MenuBarLayout? = nil,
        v4: MenuBarLayout? = nil,
        v3: MenuBarLayout? = nil,
        released: MenuBarLayout? = nil,
        legacy: MenuBarLayout?) -> MenuBarLayout?
    {
        if let v7 {
            let older = self.preferredLayout(
                current: v7,
                v6: v6,
                v5: v5,
                v4: v4,
                v3: v3,
                released: released,
                legacy: legacy)
            return current?.v7Compatible() == older ? current : older
        }
        if let v6 {
            let older = self.preferredLayout(
                current: v6,
                v5: v5,
                v4: v4,
                v3: v3,
                released: released,
                legacy: legacy)
            return current?.v6Compatible() == older ? current : older
        }
        if let v5 {
            let older = self.preferredLayout(current: v5, v4: v4, v3: v3, released: released, legacy: legacy)
            return current?.v5Compatible() == older ? current : older
        }
        if let v4 {
            let older = self.preferredLayout(current: v4, v3: v3, released: released, legacy: legacy)
            return current?.v4Compatible() == older ? current : older
        }
        if let v3 {
            let older = self.preferredLayout(current: v3, released: released, legacy: legacy)
            return current?.v3Compatible() == older ? current : older
        }
        if let released {
            let older = self.preferredLayout(current: released, legacy: legacy)
            return current?.releasedCompatible() == older ? current : older
        }
        if let current {
            if let legacy, current.legacyCompatible() != legacy {
                return legacy
            }
            return current
        }
        return legacy
    }

    static func preferredOverrides(
        current: [String: MenuBarLayout]?,
        v7: [String: MenuBarLayout]? = nil,
        v6: [String: MenuBarLayout]? = nil,
        v5: [String: MenuBarLayout]? = nil,
        v4: [String: MenuBarLayout]? = nil,
        v3: [String: MenuBarLayout]? = nil,
        released: [String: MenuBarLayout]? = nil,
        legacy: [String: MenuBarLayout]?)
        -> [String: MenuBarLayout]
    {
        if let v7 {
            let older = self.preferredOverrides(
                current: v7,
                v6: v6,
                v5: v5,
                v4: v4,
                v3: v3,
                released: released,
                legacy: legacy)
            return Dictionary(uniqueKeysWithValues: older.map { key, layout in
                let retained = current?[key].flatMap { $0.v7Compatible() == layout ? $0 : nil }
                return (key, retained ?? layout)
            })
        }
        if let v6 {
            let older = self.preferredOverrides(
                current: v6,
                v5: v5,
                v4: v4,
                v3: v3,
                released: released,
                legacy: legacy)
            return Dictionary(uniqueKeysWithValues: older.map { key, layout in
                let retained = current?[key].flatMap { $0.v6Compatible() == layout ? $0 : nil }
                return (key, retained ?? layout)
            })
        }
        if let v5 {
            let older = self.preferredOverrides(current: v5, v4: v4, v3: v3, released: released, legacy: legacy)
            return Dictionary(uniqueKeysWithValues: older.map { key, layout in
                let retained = current?[key].flatMap { $0.v5Compatible() == layout ? $0 : nil }
                return (key, retained ?? layout)
            })
        }
        if let v4 {
            let older = self.preferredOverrides(current: v4, v3: v3, released: released, legacy: legacy)
            return Dictionary(uniqueKeysWithValues: older.map { key, layout in
                let retained = current?[key].flatMap { $0.v4Compatible() == layout ? $0 : nil }
                return (key, retained ?? layout)
            })
        }
        if let v3 {
            let older = self.preferredOverrides(current: v3, released: released, legacy: legacy)
            return Dictionary(uniqueKeysWithValues: older.map { key, layout in
                let retained = current?[key].flatMap { $0.v3Compatible() == layout ? $0 : nil }
                return (key, retained ?? layout)
            })
        }
        if let released {
            let older = self.preferredOverrides(current: released, legacy: legacy)
            // Older keys own additions and removals. Reconcile each surviving provider separately,
            // so editing one override on V2 does not discard V3-only tokens in an untouched override.
            return Dictionary(uniqueKeysWithValues: older.map { key, layout in
                let retained = current?[key].flatMap { $0.releasedCompatible() == layout ? $0 : nil }
                return (key, retained ?? layout)
            })
        }
        guard let current else { return legacy ?? [:] }
        guard let legacy else { return current }
        guard Self.overridesAgree(current: current, legacy: legacy) else {
            return legacy
        }
        return current
    }

    static func overridesAgree(
        current: [String: MenuBarLayout],
        legacy: [String: MenuBarLayout])
        -> Bool
    {
        guard Set(current.keys) == Set(legacy.keys) else { return false }
        return current.allSatisfy { key, layout in
            layout.legacyCompatible(for: UsageProvider(rawValue: key)) == legacy[key]
        }
    }

    static func encoded(
        _ layout: MenuBarLayout,
        provider: UsageProvider? = nil)
        throws -> EncodedGenerations
    {
        let encoder = JSONEncoder()
        let current = try encoder.encode(layout)
        let legacy = try encoder.encode(layout.legacyCompatible(for: provider))
        return try EncodedGenerations(
            current: current,
            v7: encoder.encode(layout.v7Compatible()),
            v6: encoder.encode(layout.v6Compatible()),
            v5: encoder.encode(layout.v5Compatible()),
            v4: encoder.encode(layout.v4Compatible()),
            v3: encoder.encode(layout.v3Compatible()),
            released: encoder.encode(layout.releasedCompatible()),
            legacy: legacy)
    }

    static func encodedOverrides(_ overrides: [String: MenuBarLayout]) throws
    -> EncodedGenerations {
        let encoder = JSONEncoder()
        let v3 = overrides.mapValues { $0.v3Compatible() }
        let released = overrides.mapValues { $0.releasedCompatible() }
        let legacyOverrides = Dictionary(uniqueKeysWithValues: released.map { key, layout in
            (key, layout.legacyCompatible(for: UsageProvider(rawValue: key)))
        })
        return try EncodedGenerations(
            current: encoder.encode(overrides),
            v7: encoder.encode(overrides.mapValues { $0.v7Compatible() }),
            v6: encoder.encode(overrides.mapValues { $0.v6Compatible() }),
            v5: encoder.encode(overrides.mapValues { $0.v5Compatible() }),
            v4: encoder.encode(overrides.mapValues { $0.v4Compatible() }),
            v3: encoder.encode(v3),
            released: encoder.encode(released),
            legacy: encoder.encode(legacyOverrides))
    }

    static func loadLayout(
        current: MenuBarLayout?,
        v7: MenuBarLayout? = nil,
        v6: MenuBarLayout? = nil,
        v5: MenuBarLayout? = nil,
        v4: MenuBarLayout? = nil,
        v3: MenuBarLayout? = nil,
        released: MenuBarLayout? = nil,
        legacy: MenuBarLayout?,
        into userDefaults: UserDefaults)
        -> MenuBarLayout?
    {
        let preferred = self.preferredLayout(
            current: current,
            v7: v7,
            v6: v6,
            v5: v5,
            v4: v4,
            v3: v3,
            released: released,
            legacy: legacy)
        if let preferred,
           current == nil || v7 == nil || v6 == nil || v5 == nil || v4 == nil || v3 == nil || released == nil ||
           legacy == nil,
           let blobs = try? self.encoded(preferred)
        {
            userDefaults.set(blobs.current, forKey: MenuBarLayoutUserDefaultsKey.layoutCurrent)
            userDefaults.set(blobs.v7, forKey: MenuBarLayoutUserDefaultsKey.layoutV7)
            userDefaults.set(blobs.v6, forKey: MenuBarLayoutUserDefaultsKey.layoutV6)
            userDefaults.set(blobs.v5, forKey: MenuBarLayoutUserDefaultsKey.layoutV5)
            userDefaults.set(blobs.v4, forKey: MenuBarLayoutUserDefaultsKey.layoutV4)
            userDefaults.set(blobs.v3, forKey: MenuBarLayoutUserDefaultsKey.layoutV3)
            userDefaults.set(blobs.released, forKey: MenuBarLayoutUserDefaultsKey.layoutReleased)
            userDefaults.set(blobs.legacy, forKey: MenuBarLayoutUserDefaultsKey.layout)
        }
        return preferred
    }

    static func loadOverrides(
        current: [String: MenuBarLayout]?,
        v7: [String: MenuBarLayout]? = nil,
        v6: [String: MenuBarLayout]? = nil,
        v5: [String: MenuBarLayout]? = nil,
        v4: [String: MenuBarLayout]? = nil,
        v3: [String: MenuBarLayout]? = nil,
        released: [String: MenuBarLayout]? = nil,
        legacy: [String: MenuBarLayout]?,
        into userDefaults: UserDefaults)
        -> [String: MenuBarLayout]
    {
        let preferred = self.preferredOverrides(
            current: current,
            v7: v7,
            v6: v6,
            v5: v5,
            v4: v4,
            v3: v3,
            released: released,
            legacy: legacy)
        let generations = [current, v7, v6, v5, v4, v3, released, legacy]
        if generations.contains(where: { $0 != nil }),
           generations.contains(where: { $0 == nil }),
           let blobs = try? self.encodedOverrides(preferred)
        {
            userDefaults.set(blobs.current, forKey: MenuBarLayoutUserDefaultsKey.overridesCurrent)
            userDefaults.set(blobs.v7, forKey: MenuBarLayoutUserDefaultsKey.overridesV7)
            userDefaults.set(blobs.v6, forKey: MenuBarLayoutUserDefaultsKey.overridesV6)
            userDefaults.set(blobs.v5, forKey: MenuBarLayoutUserDefaultsKey.overridesV5)
            userDefaults.set(blobs.v4, forKey: MenuBarLayoutUserDefaultsKey.overridesV4)
            userDefaults.set(blobs.v3, forKey: MenuBarLayoutUserDefaultsKey.overridesV3)
            userDefaults.set(blobs.released, forKey: MenuBarLayoutUserDefaultsKey.overridesReleased)
            userDefaults.set(blobs.legacy, forKey: MenuBarLayoutUserDefaultsKey.overrides)
        }
        return preferred
    }

    static func releasedCompatibleLibrary(
        _ conditionals: [MenuBarLayoutConditional]) -> [MenuBarLayoutConditional]
    {
        conditionals.compactMap(\.releasedCompatible)
    }

    /// Maps rather than filters: a rule using a new separator stays visible to V6 builds with the dot.
    static func v6CompatibleLibrary(
        _ conditionals: [MenuBarLayoutConditional]) -> [MenuBarLayoutConditional]
    {
        conditionals.map(\.v6Compatible)
    }

    static func v5CompatibleLibrary(
        _ conditionals: [MenuBarLayoutConditional]) -> [MenuBarLayoutConditional]
    {
        self.v6CompatibleLibrary(conditionals).filter(\.hasV5Representation)
    }

    static func v3CompatibleLibrary(
        _ conditionals: [MenuBarLayoutConditional]) -> [MenuBarLayoutConditional]
    {
        conditionals.compactMap(\.v3Compatible)
    }

    /// Library projection an older conditional-capable release can read, dropping entries it would
    /// misread or choke on.
    static func legacyCompatibleLibrary(
        _ conditionals: [MenuBarLayoutConditional])
        -> [MenuBarLayoutConditional]
    {
        conditionals.compactMap(\.legacyCompatible)
    }

    /// For projections that map every rule, each older rule keeps the current rule it was projected from.
    private static func keepingProjectedRules(
        current: [MenuBarLayoutConditional]?,
        older: [MenuBarLayoutConditional]?,
        projection: (MenuBarLayoutConditional) -> MenuBarLayoutConditional)
        -> [MenuBarLayoutConditional]?
    {
        guard let current, let older else { return older }
        if current.map(projection) == older { return current }
        return older.map { rule in
            current.first { $0.id == rule.id && projection($0) == rule } ?? rule
        }
    }

    /// Preserve newer rules across unrelated edits in older releases. Older readable rules own their order,
    /// edits, and deletions; changing a nonempty projection to an empty library means clear everything.
    static func preferredLibrary(
        current: [MenuBarLayoutConditional]?,
        v7: [MenuBarLayoutConditional]? = nil,
        v6: [MenuBarLayoutConditional]? = nil,
        v5: [MenuBarLayoutConditional]? = nil,
        v4: [MenuBarLayoutConditional]? = nil,
        v3: [MenuBarLayoutConditional]? = nil,
        released: [MenuBarLayoutConditional]? = nil,
        legacy: [MenuBarLayoutConditional]?)
        -> [MenuBarLayoutConditional]?
    {
        if let v7 {
            return self.keepingProjectedRules(
                current: current,
                older: self.preferredLibrary(
                    current: v7,
                    v6: v6,
                    v5: v5,
                    v4: v4,
                    v3: v3,
                    released: released,
                    legacy: legacy),
                projection: \.v7Compatible)
        }
        if let v6 {
            return self.keepingProjectedRules(
                current: current,
                older: self.preferredLibrary(
                    current: v6,
                    v5: v5,
                    v4: v4,
                    v3: v3,
                    released: released,
                    legacy: legacy),
                projection: \.v6Compatible)
        }
        if let v5 {
            let older = self.preferredLibrary(current: v5, v4: v4, v3: v3, released: released, legacy: legacy)
            guard let current, let older else { return older }
            if self.v5CompatibleLibrary(current) == older { return current }
            guard !older.isEmpty else { return older }
            let olderIDs = Set(older.map(\.id))
            let invisible = current.filter { !$0.hasV5Representation && !olderIDs.contains($0.id) }
            return older + invisible
        }
        if let v4 {
            let older = self.preferredLibrary(current: v4, v3: v3, released: released, legacy: legacy)
            return older?.map { rule in
                current?.first { $0.id == rule.id && $0.v4Compatible == rule } ?? rule
            }
        }
        if let v3 {
            let older = self.preferredLibrary(current: v3, released: released, legacy: legacy)
            guard let current, let older else { return older }
            let projected = self.v3CompatibleLibrary(current)
            if projected == older { return current }
            guard !older.isEmpty else { return older }
            let olderIDs = Set(older.map(\.id))
            let invisible = current.filter { $0.v3Compatible == nil && !olderIDs.contains($0.id) }
            return older + invisible
        }
        if let released {
            let older = self.preferredLibrary(current: released, legacy: legacy)
            guard let current, let older else { return older }
            let projected = self.releasedCompatibleLibrary(current)
            if projected == older { return current }
            guard !older.isEmpty else { return older }
            let olderIDs = Set(older.map(\.id))
            let invisible = current.filter { $0.releasedCompatible == nil && !olderIDs.contains($0.id) }
            return older + invisible
        }
        if let current {
            if let legacy, self.legacyCompatibleLibrary(current) != legacy {
                return legacy
            }
            return current
        }
        return legacy
    }

    static func encodedLibrary(
        _ conditionals: [MenuBarLayoutConditional])
        throws -> EncodedGenerations
    {
        let encoder = JSONEncoder()
        let v6 = self.v6CompatibleLibrary(conditionals)
        let v5 = self.v5CompatibleLibrary(v6)
        let v3 = self.v3CompatibleLibrary(v6)
        let released = self.releasedCompatibleLibrary(v6)
        return try EncodedGenerations(
            current: encoder.encode(conditionals),
            v7: encoder.encode(conditionals.map(\.v7Compatible)),
            v6: encoder.encode(v6),
            v5: encoder.encode(v5),
            v4: encoder.encode(v5.map(\.v4Compatible)),
            v3: encoder.encode(v3),
            released: encoder.encode(released),
            legacy: encoder.encode(self.legacyCompatibleLibrary(released)))
    }

    /// Materialize every generation on upgrade, including a v0.56.8-readable projection.
    /// Once all layers exist, mismatches remain intact so edits from an older release keep winning.
    static func loadLibrary(
        current: [MenuBarLayoutConditional]?,
        v7: [MenuBarLayoutConditional]? = nil,
        v6: [MenuBarLayoutConditional]? = nil,
        v5: [MenuBarLayoutConditional]? = nil,
        v4: [MenuBarLayoutConditional]? = nil,
        v3: [MenuBarLayoutConditional]? = nil,
        released: [MenuBarLayoutConditional]? = nil,
        legacy: [MenuBarLayoutConditional]?,
        into userDefaults: UserDefaults)
        -> [MenuBarLayoutConditional]?
    {
        let preferred = self.preferredLibrary(
            current: current,
            v7: v7,
            v6: v6,
            v5: v5,
            v4: v4,
            v3: v3,
            released: released,
            legacy: legacy)
        if let preferred,
           current == nil || v7 == nil || v6 == nil || v5 == nil || v4 == nil || v3 == nil || released == nil ||
           legacy == nil,
           let blobs = try? self.encodedLibrary(preferred)
        {
            userDefaults.set(blobs.current, forKey: MenuBarLayoutUserDefaultsKey.conditionalsCurrent)
            userDefaults.set(blobs.v7, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV7)
            userDefaults.set(blobs.v6, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV6)
            userDefaults.set(blobs.v5, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV5)
            userDefaults.set(blobs.v4, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV4)
            userDefaults.set(blobs.v3, forKey: MenuBarLayoutUserDefaultsKey.conditionalsV3)
            userDefaults.set(blobs.released, forKey: MenuBarLayoutUserDefaultsKey.conditionalsReleased)
            userDefaults.set(blobs.legacy, forKey: MenuBarLayoutUserDefaultsKey.conditionals)
        }
        return preferred
    }
}

extension MenuBarLayout {
    /// Every token in the layout plus all tokens reachable through conditional branches (depth-capped).
    func flattenedTokens(conditionals: [MenuBarLayoutConditional]) -> [MenuBarLayoutToken] {
        let byID = Dictionary(conditionals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var tokens: [MenuBarLayoutToken] = []
        for token in self.lines.joined() {
            token.appendFlattened(into: &tokens, conditionals: byID, depth: 0)
        }
        return tokens
    }

    /// Every predicate reachable from the conditionals this layout places, including nested branches
    /// (depth-capped by `flattenedTokens`). Data-dependency gates use this to see what the conditionals
    /// read: a predicate on cost or time to reset has no matching display token to detect.
    func referencedConditionalPredicates(
        conditionals: [MenuBarLayoutConditional])
        -> [MenuBarConditionalPredicate]
    {
        let byID = Dictionary(conditionals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return self.flattenedTokens(conditionals: conditionals)
            .flatMap { token -> [MenuBarConditionalPredicate] in
                guard case let .conditional(id) = token, let conditional = byID[id] else { return [] }
                return conditional.clauses.map(\.predicate)
            }
    }

    /// Returns a layout with every `.conditional(id:)` token matching `id` removed from both lines,
    /// or nil when nothing referenced it (so callers never materialize an unchanged stored layout).
    func removingConditional(id: UUID) -> MenuBarLayout? {
        var changed = false
        let filtered = self.lines.map { line in
            line.filter { token in
                if case let .conditional(tokenID) = token, tokenID == id {
                    changed = true
                    return false
                }
                return true
            }
        }
        guard changed else { return nil }
        return MenuBarLayout(lines: filtered)
    }
}

extension MenuBarLayoutToken {
    static let maxConditionalDepth = 8

    func appendFlattened(
        into tokens: inout [MenuBarLayoutToken],
        conditionals: [UUID: MenuBarLayoutConditional],
        depth: Int)
    {
        if self == .hidden { return }
        tokens.append(self)
        guard depth < Self.maxConditionalDepth,
              case let .conditional(id) = self,
              let conditional = conditionals[id]
        else { return }
        conditional.thenToken.appendFlattened(into: &tokens, conditionals: conditionals, depth: depth + 1)
        conditional.elseToken.appendFlattened(into: &tokens, conditionals: conditionals, depth: depth + 1)
    }
}
