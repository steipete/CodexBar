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
        now: Date = Date())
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
        // Keep identity and measurement time even when every cached window has reset.
        self.snapshot = usesLastKnownUsage && error != nil ? snapshot?.unexpiredUsage(at: now) : snapshot
        self.error = error
        self.sourceLabel = sourceLabel
    }

    /// A failed list refresh can span a reset without delivering another account row.
    package mutating func discardExpiredUsage(at now: Date) -> Bool {
        guard let snapshot,
              snapshot.measuredRateWindows.contains(where: { ($0.resetsAt ?? .distantFuture) <= now }) ||
              (snapshot.providerCost?.resetsAt ?? .distantFuture) <= now else { return false }
        self.snapshot = snapshot.unexpiredUsage(at: now)
        // Limit-reached notes describe the old live windows. Keep last-known sign-in diagnostics.
        if !self.usesLastKnownUsage { self.error = nil }
        self.usesLastKnownUsage = true
        return true
    }
}

extension UsageSnapshot {
    /// Only a known reset invalidates last-known data. Retaining an exhausted limit as live
    /// requires positive evidence that the window is still open.
    func unexpiredUsage(at now: Date, requiringReset: Bool = false) -> Self {
        func keep(_ reset: Date?) -> Bool {
            reset.map { $0 > now } ?? !requiringReset
        }
        let extras = self.extraRateWindows?.filter { keep($0.window.resetsAt) }
        return self.replacing(
            primary: .value(keep(self.primary?.resetsAt) ? self.primary : nil),
            secondary: .value(keep(self.secondary?.resetsAt) ? self.secondary : nil),
            tertiary: .value(keep(self.tertiary?.resetsAt) ? self.tertiary : nil),
            extraRateWindows: .value(extras?.isEmpty == true ? nil : extras),
            providerCost: .value(keep(self.providerCost?.resetsAt) ? self.providerCost : nil))
    }
}
