import CodexBarCore
import Foundation

/// One quota lane after the tile has decided how to present it.
struct WidgetTileLane: Identifiable, Equatable {
    let id: String
    let title: String
    /// Always the remaining share, regardless of the user's "show used" preference. Severity and
    /// hero selection are defined on what is left, not on what is displayed.
    let remainingPercent: Double?
    var resetsAt: Date?
    var resetDescription: String?
    var detail: String?
    var isHeadlineCandidate = true
}

/// The headline is the eligible lane with the least quota left.
struct WidgetTilePlan: Equatable {
    let hero: WidgetTileLane?
    let lanes: [WidgetTileLane]
    let overflowCount: Int

    static let empty = WidgetTilePlan(hero: nil, lanes: [], overflowCount: 0)

    /// - Parameters:
    ///   - lanes: every lane the provider reports. The headline is chosen from all of them, so a
    ///     provider's compact row cap can never hide the lane that is actually binding.
    ///   - displayCandidates: the lanes a compact tile is allowed to list, already curated by the
    ///     provider (row caps, Antigravity's one-row-per-model-family selection). Defaults to
    ///     `lanes` when the tile lists everything.
    ///   - reservesOverflowRow: when the tile is too tight to absorb the "+N more" line on top of a
    ///     full lane list, the line takes one of the lane slots instead of overflowing the tile.
    ///     Measured against `lanes`, since a lane dropped by curation overflows just the same.
    static func make(
        lanes: [WidgetTileLane],
        displayCandidates: [WidgetTileLane]? = nil,
        maxSecondaryLanes: Int,
        reservesOverflowRow: Bool = false) -> WidgetTilePlan
    {
        guard !lanes.isEmpty else { return .empty }
        let hero = self.bindingLane(in: lanes)
        let candidates = displayCandidates ?? lanes
        let heroCount = hero == nil ? 0 : 1
        let secondaryCount = lanes.count - heroCount
        // Reserve overflow against all lanes, including the ones hidden by provider curation.
        let reserve = reservesOverflowRow && secondaryCount > maxSecondaryLanes ? 1 : 0
        let budget = max(0, maxSecondaryLanes) - reserve
        // The headline also consumes one of the provider's curated slots.
        let capacity = max(0, min(budget, candidates.count - heroCount))
        let shown = Array(candidates.lazy.filter { $0.id != hero?.id }.prefix(capacity))
        return WidgetTilePlan(
            hero: hero,
            lanes: shown,
            overflowCount: max(0, secondaryCount - shown.count))
    }

    /// Lowest remaining share wins; ties keep the provider's own ordering. Lanes without a
    /// percentage can only become the headline when nothing else can.
    static func bindingLane(in lanes: [WidgetTileLane]) -> WidgetTileLane? {
        lanes.lazy.filter(\.isHeadlineCandidate).min { lhs, rhs in
            WidgetUsageDisplay.isMoreConstrained(lhs.remainingPercent, than: rhs.remainingPercent)
        }
    }
}

extension WidgetTileLane {
    init(row: WidgetUsageRow) {
        self.init(
            id: row.id,
            title: row.title,
            remainingPercent: row.percentLeft,
            resetsAt: row.resetsAt,
            resetDescription: row.resetDescription,
            detail: row.detail)
    }

    /// Every quota lane a tile can draw for this entry: the provider's usage rows plus the
    /// separately-tracked code review lane.
    static func lanes(for entry: WidgetSnapshot.ProviderEntry, limit: Int? = nil) -> [WidgetTileLane] {
        var lanes = WidgetUsageRow.rows(for: entry, limit: limit, applyBindingCap: false)
            .map(WidgetTileLane.init(row:))
        if let provider = entry.provider.firstPartyProvider {
            let binding = ProviderDescriptorRegistry.descriptor(for: provider).presentation.primaryBindingQuotaLanes
            if !binding.isEmpty {
                let slots = Set(binding.map { lane in
                    switch lane {
                    case .primary: "primary"
                    case .secondary: "secondary"
                    case .tertiary: "tertiary"
                    }
                }).union(["primary"])
                for index in lanes.indices {
                    lanes[index].isHeadlineCandidate = slots.contains(lanes[index].id)
                }
                // Provider-specific by design: Claude can replace its quota slots with the extra-usage balance.
                if provider == .claude, lanes.count == 1, lanes[0].id == "extraUsage" {
                    lanes[0].isHeadlineCandidate = true
                }
            }
            // Provider-specific by design: Warp headlines follow monthly credits, then add-on credits.
            if provider == .warp {
                Self.applyWarpHeadlinePolicy(
                    to: &lanes,
                    entry: entry,
                    presentation: ProviderDescriptorRegistry.descriptor(for: provider).presentation)
            }
        }
        if let codeReview = entry.codeReviewRemainingPercent {
            lanes.append(WidgetTileLane(
                id: "code-review",
                title: "Code review",
                remainingPercent: codeReview,
                isHeadlineCandidate: false))
        }
        return lanes
    }

    /// Restricts Warp headline selection to the same automatic pool the menu bar uses.
    private static func applyWarpHeadlinePolicy(
        to lanes: inout [WidgetTileLane],
        entry: WidgetSnapshot.ProviderEntry,
        presentation: ProviderUsagePresentation)
    {
        let snapshot = UsageSnapshot(
            primary: entry.primary,
            secondary: entry.secondary,
            tertiary: entry.tertiary,
            updatedAt: entry.updatedAt)
        let resolution = presentation.menuBarWindow(
            context: ProviderMenuBarWindowContext(
                metric: .automatic,
                snapshot: snapshot,
                supportsAverage: false,
                prioritizesExhaustedQuotas: false,
                now: entry.updatedAt))
        guard case let .resolved(window) = resolution else { return }
        let headlineID: String? = if window == entry.primary {
            "primary"
        } else if window == entry.secondary {
            "secondary"
        } else {
            nil
        }
        guard let headlineID else { return }
        for index in lanes.indices {
            lanes[index].isHeadlineCandidate = lanes[index].id == headlineID
        }
    }
}

// MARK: - Lane copy

enum WidgetLaneCopy {
    enum Reset: Equatable {
        case date(Date)
        case text(String)
    }

    static func reset(
        resetsAt: Date?,
        resetDescription: String?,
        now: Date = Date()) -> Reset?
    {
        // A passed date must not fall through to a stale provider countdown.
        if let resetsAt { return resetsAt > now ? .date(resetsAt) : nil }
        guard let text = resetDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return .text(text.lowercased().hasPrefix("reset") ? W(text) : W("Resets %@", text))
    }

    /// "Weekly left" / "Weekly used" — the bare percentages the tiles used to show never said
    /// which of the two the user was looking at, and the preference silently flips it.
    static func caption(title: String, showUsed: Bool) -> String {
        W(showUsed ? "%@ used" : "%@ left", W(title))
    }
}
