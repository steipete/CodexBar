import Foundation
import Observation
import Testing
@testable import CodexBar

@MainActor
struct MenuBarCompactCountdownPersistenceTests {
    @Test
    func `compact countdown preference persists and refreshes menus without changing saved layouts`() async {
        let defaults = InMemoryUserDefaults()
        let settings = testSettingsStore(suiteName: "compact-countdown", userDefaults: defaults)
        #expect(!settings.menuBarLayoutCompactCountdown)
        #expect(defaults.object(forKey: "menuBarLayoutCompactCountdown") == nil)
        settings.setMenuBarLayout(Self.resetLayout, for: nil)
        settings.setMenuBarLayout(Self.resetLayout, for: .claude)
        let keys = [
            "menuBarLayoutV8", "menuBarLayoutV7", "menuBarLayoutV6", "menuBarLayoutV5",
            "menuBarLayoutOverridesV8", "menuBarLayoutOverridesV7", "menuBarLayoutOverridesV6",
            "menuBarLayoutOverridesV5",
        ]
        let before = keys.map { defaults.data(forKey: $0) }
        #expect(before.allSatisfy { $0 != nil })
        await confirmation { changed in
            withObservationTracking {
                _ = settings.menuObservationToken
            } onChange: {
                changed()
            }
            settings.menuBarLayoutCompactCountdown = true
        }
        #expect(keys.map { defaults.data(forKey: $0) } == before)
        let reloaded = testSettingsStore(suiteName: "compact-countdown-reloaded", userDefaults: defaults)
        #expect(reloaded.menuBarLayoutCompactCountdown)
        #expect(reloaded.menuBarLayout == Self.resetLayout)
        #expect(reloaded.menuBarLayoutOverrides[.claude] == Self.resetLayout)
        reloaded.menuBarLayoutCompactCountdown = false
        #expect(!testSettingsStore(suiteName: "compact-countdown-restored", userDefaults: defaults)
            .menuBarLayoutCompactCountdown)
        #expect(keys.map { defaults.data(forKey: $0) } == before)
    }

    private static let resetLayout = MenuBarLayout(lines: [[
        .icon,
        .percent(window: .session),
        .resetCountdown,
        .windowResetCountdown(window: .weekly),
        .resetAbsolute,
    ]])
}
