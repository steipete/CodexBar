import CodexBarCore
import Foundation

/// The switcher pages through providers so each title can use the full width.
struct ProviderPager: Equatable {
    let selected: UsageProvider
    let previous: UsageProvider
    let next: UsageProvider
    /// 1-based, for the "2/5" position readout.
    let position: Int
    let total: Int

    var isPageable: Bool {
        self.total > 1
    }

    var positionText: String {
        "\(self.position)/\(self.total)"
    }

    /// Wraps around at both ends so either control always leads somewhere.
    static func make(providers: [UsageProvider], selected: UsageProvider) -> ProviderPager? {
        guard !providers.isEmpty else { return nil }
        let index = providers.firstIndex(of: selected) ?? 0
        let count = providers.count
        return ProviderPager(
            selected: providers[index],
            previous: providers[(index - 1 + count) % count],
            next: providers[(index + 1) % count],
            position: index + 1,
            total: count)
    }
}
