import Foundation

/// Stable identity for one account row surfaced by a multi-account source adapter.
///
/// `source` names the adapter (for example `claude-swap`) and `opaqueID` is the
/// source-issued identifier (for example a numeric slot). Identity never derives
/// from emails or credential material, per
/// `docs/claude-multi-account-and-status-items.md`.
public struct ProviderAccountIdentity: Hashable, Sendable {
    public let source: String
    public let opaqueID: String

    public init(source: String, opaqueID: String) {
        self.source = source
        self.opaqueID = opaqueID
    }
}

/// Provider-neutral projection of one account's usage, consumed by menus (and,
/// later, per-account status items) without teaching UI code about any specific
/// credential source.
public struct ProviderAccountUsageSnapshot: Identifiable, Sendable {
    public let id: ProviderAccountIdentity
    public let provider: UsageProvider
    /// Display-only label (may contain personal data such as an email); UI is
    /// responsible for privacy redaction. Never logged or persisted.
    public let displayLabel: String
    /// Display-only source email, kept separate from `displayLabel` so aliases and
    /// `email · org` disambiguation cannot leak into identity.
    public let accountEmail: String?
    /// Opaque, source-owned history scope; independent of the activation slot and sync identity.
    public let historyAccountKey: String?
    /// Source-verified account identity eligible for exclusive local costs; never an activation slot.
    public let localCostAccountKey: String?
    public let isActive: Bool
    /// Whether the source can activate this slot or explicitly repair its selected credential state.
    /// Activation remains source-owned; CodexBar never handles credential material.
    public let canActivate: Bool
    /// Whether `snapshot` is a last-known measurement the source served because
    /// live usage was unavailable, rather than a current one. Such a snapshot is
    /// fine on a card that shows its age, but must not drive age-less surfaces.
    public private(set) var usesLastKnownUsage: Bool
    public private(set) var snapshot: UsageSnapshot?
    public private(set) var error: String?
    public let sourceLabel: String?

    public init(
        id: ProviderAccountIdentity,
        provider: UsageProvider,
        displayLabel: String,
        accountEmail: String? = nil,
        historyAccountKey: String? = nil,
        localCostAccountKey: String? = nil,
        isActive: Bool,
        canActivate: Bool = false,
        usesLastKnownUsage: Bool = false,
        snapshot: UsageSnapshot?,
        error: String?,
        sourceLabel: String?,
        now: Date? = nil)
    {
        self.id = id
        self.provider = provider
        self.displayLabel = displayLabel
        self.accountEmail = accountEmail
        self.historyAccountKey = historyAccountKey
        self.localCostAccountKey = localCostAccountKey
        self.isActive = isActive
        self.canActivate = canActivate
        self.usesLastKnownUsage = usesLastKnownUsage
        // Only a refresh supplies a clock. Reconstructing a saved row must preserve the original measurement.
        if usesLastKnownUsage, error != nil, let now {
            self.snapshot = snapshot?.unexpiredUsage(at: now)
        } else {
            self.snapshot = snapshot
        }
        self.error = error
        self.sourceLabel = sourceLabel
    }

    /// A failed list refresh can span a reset without delivering another account row.
    package mutating func discardExpiredUsage(at now: Date) -> Bool {
        guard let snapshot else { return false }
        let current = snapshot.unexpiredUsage(at: now)
        guard current.primary != snapshot.primary || current.secondary != snapshot.secondary ||
            current.tertiary != snapshot.tertiary || current.extraRateWindows != snapshot.extraRateWindows ||
            current.providerCost != snapshot.providerCost else { return false }
        self.snapshot = current
        if !self.usesLastKnownUsage {
            // Provider-specific by design: a surviving Claude limit still drives the bar until its own reset.
            self.error = self.provider == .claude ? ClaudeSwapAccountProjection
                .atLimitNote(from: current, now: now) : nil
            self.usesLastKnownUsage = self.error == nil
        }
        return true
    }
}

extension UsageSnapshot {
    /// A duration bounds the age of a fallback, but only a reported reset can prove a limit is still live.
    func unexpiredUsage(at now: Date, requiringReset: Bool = false) -> Self {
        func current(_ window: RateWindow?) -> RateWindow? {
            guard let window else { return nil }
            if let reset = window.resetsAt { return reset > now ? window : nil }
            guard !requiringReset else { return nil }
            guard let minutes = window.windowMinutes, minutes > 0 else { return window }
            return now.timeIntervalSince(self.updatedAt) < Double(minutes) * 60 ? window : nil
        }
        let extras = self.extraRateWindows?.filter { current($0.window) != nil }
        // Provider-specific by design: only Claude's extra usage follows this UTC monthly spend meter.
        let costReset = self.providerCost?.resetsAt ??
            (self.identity?.providerID == .claude ? self.claudeMonthlySpendWindow?.window.resetsAt : nil)
        return self.replacing(
            primary: .value(current(self.primary)),
            secondary: .value(current(self.secondary)),
            tertiary: .value(current(self.tertiary)),
            extraRateWindows: .value(extras?.isEmpty == true ? nil : extras),
            providerCost: .value((costReset ?? .distantFuture) > now ? self.providerCost : nil))
    }
}
