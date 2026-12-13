import CodexBarCore

struct MenuBarLayoutRenderExtra: Hashable {
    let id: String
    let title: String
    let window: MenuBarLayoutRenderWindow?
    var pace: String?
    var paceDelta: Double?

    init(_ namedWindow: NamedRateWindow) {
        self.id = namedWindow.id
        self.title = namedWindow.title
        self.window = namedWindow.usageKnown && namedWindow.window.usedPercent.isFinite
            ? MenuBarLayoutRenderWindow(namedWindow.window) : nil
    }

    /// A quota-summary snapshot exposes its representative Gemini and Claude/GPT readings twice.
    func projectedLane(for provider: UsageProvider?) -> MenuBarLayoutLane? {
        guard MenuBarLayoutNamedExtra.isDynamicAntigravityQuota(id: self.id, provider: provider) else { return nil }
        return switch AntigravityQuotaFamilyVisibility.knownFamily(windowID: self.id, title: self.title) {
        // Provider-specific by design: these are Antigravity quota families, not the Gemini provider.
        case .gemini: .primary
        case .claudeGPT: .secondary
        case nil: nil
        }
    }

    static func signature(tokens: [MenuBarLayoutToken], provider: UsageProvider, snapshot: UsageSnapshot?) -> Int? {
        let ids = Set(tokens.compactMap { token -> String? in
            switch token {
            case let .extraPercent(id), let .extraResetCountdown(id): id
            default: nil
            }
        })
        guard !ids.isEmpty else { return nil }
        return MenuBarLayoutNamedExtra.windows(
            provider: provider, snapshot: snapshot, includeUnavailable: true, includeDynamic: true)
            .compactMap { ids.contains($0.id) ? Self($0) : nil }.hashValue
    }
}
