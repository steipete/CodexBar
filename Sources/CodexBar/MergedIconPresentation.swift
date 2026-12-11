import CodexBarCore

struct MergedIconPresentation: Equatable {
    struct Rows: Equatable {
        let top: UsageProvider
        let bottom: UsageProvider
        var secondColumn: [UsageProvider] = []

        var providers: [UsageProvider] {
            [self.top, self.bottom] + self.secondColumn
        }
    }

    let eligibleProviders: [UsageProvider]
    let topSelection: UsageProvider?
    let bottomSelection: UsageProvider?
    let canStack: Bool
    let stackedProviders: Rows?
    let effectiveStyle: MergedIconDisplayStyle

    init(
        mergeIcons: Bool,
        iconStyle: MenuBarIconStyle,
        requestedStyle: MergedIconDisplayStyle,
        eligibleProviders: [UsageProvider],
        preferredTop: UsageProvider?,
        preferredBottom: UsageProvider?)
    {
        var seen: Set<UsageProvider> = []
        let providers = eligibleProviders.filter { seen.insert($0).inserted }
        self.eligibleProviders = providers
        let top = preferredTop.flatMap { providers.contains($0) ? $0 : nil }
        let bottom = preferredBottom.flatMap { providers.contains($0) && $0 != top ? $0 : nil }
        self.topSelection = top
        self.bottomSelection = bottom
        self.canStack = mergeIcons && iconStyle == .iconAndPercent && providers.count >= 2

        self.effectiveStyle = self.canStack ? requestedStyle : .switcher

        // Reserve explicit choices before filling Automatic; stale choices never erase persisted intent.
        if self.effectiveStyle == .grid {
            self.stackedProviders = Rows(
                top: providers[0],
                bottom: providers[1],
                secondColumn: Array(providers.dropFirst(2).prefix(2)))
        } else if self.effectiveStyle == .stacked,
                  let resolvedTop = top ?? providers.first(where: { $0 != bottom }),
                  let resolvedBottom = bottom ?? providers.first(where: { $0 != resolvedTop })
        {
            self.stackedProviders = Rows(top: resolvedTop, bottom: resolvedBottom)
        } else {
            self.stackedProviders = nil
        }
    }

    func renderedResolution(
        _ resolution: MenuBarLayoutResolution,
        for provider: UsageProvider) -> MenuBarLayoutResolution
    {
        guard self.stackedProviders?.providers.contains(provider) == true else { return resolution }
        // Rendering, observation, and timers must all see the same first line, including migrated layouts.
        return .stored(MenuBarLayout(lines: Array(resolution.layout.lines.prefix(1))))
    }
}
