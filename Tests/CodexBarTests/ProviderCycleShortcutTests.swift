import CodexBarCore
import Testing
@testable import CodexBar

struct ProviderCycleShortcutTests {
    @Test
    func `cycling follows enabled order and wraps without an overview stop`() {
        let context = UnifiedIconContext(
            source: .currentSelection, focusedProvider: nil, isMergedMenuOpen: false, isStacked: false)
        let enabled: [ProviderInstanceID] = [.claude, .codex, .gemini]
        var current: ProviderInstanceID? = .claude
        var visited: [ProviderInstanceID] = []
        for _ in 0..<4 {
            current = context.nextProvider(after: current, mergeIcons: true, enabledProviders: enabled)
            if let current { visited.append(current) }
        }
        #expect(visited == [.codex, .gemini, .claude, .codex])
        #expect(context.nextProvider(after: .cursor, mergeIcons: true, enabledProviders: enabled) == .claude)
        #expect(context.nextProvider(after: nil, mergeIcons: true, enabledProviders: enabled) == .claude)
        #expect(context.nextProvider(after: .codex, mergeIcons: true, enabledProviders: []) == nil)
        #expect(context.nextProvider(after: .codex, mergeIcons: true, enabledProviders: [.codex]) == .codex)
    }

    @Test
    func `cycling leaves other icon modes and open menus alone`() {
        for source in UnifiedIconSource.allCases {
            for merged in [false, true] {
                for stacked in [false, true] {
                    for open in [false, true] {
                        let context = UnifiedIconContext(
                            source: source, focusedProvider: .claude, isMergedMenuOpen: open, isStacked: stacked)
                        let next = context.nextProvider(
                            after: .codex, mergeIcons: merged, enabledProviders: [.codex, .claude])
                        #expect(next == (source == .currentSelection && merged && !stacked && !open ? .claude : nil))
                    }
                }
            }
        }
    }
}
