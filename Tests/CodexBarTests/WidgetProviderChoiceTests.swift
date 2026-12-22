import CodexBarCore
import Foundation
import Testing
@testable import CodexBarWidget

struct WidgetProviderChoiceTests {
    @Test
    func `widget titles and saved provider IDs match the selectable descriptors`() throws {
        let choices = ProviderChoice.caseDisplayRepresentations
        let selectable = ProviderDescriptorRegistry.all.filter(\.metadata.widgetSelectable)
        #expect(choices.count == selectable.count)
        for descriptor in selectable {
            let choice = try #require(ProviderChoice(rawValue: descriptor.id.rawValue))
            let display = try #require(choices[choice])
            #expect(String(localized: display.title) == descriptor.metadata.displayName)
            #expect(choice.provider == descriptor.id)
        }
    }

    @Test
    func `Usage and Switcher reach Kiro without changing a saved Usage selection`() throws {
        let usage = ProviderSelectionIntent()
        usage.provider = try #require(ProviderChoice(rawValue: "kiro"))
        #expect(usage.provider.provider == .kiro)

        let snapshot = WidgetSnapshot(entries: [], enabledProviders: [.warp, .kiro], generatedAt: Date())
        let providers = CodexBarSwitcherTimelineProvider.supportedProviders(from: snapshot)
        #expect(providers == [.warp, .kiro])
        var selected = UsageProvider.warp
        for expected in [UsageProvider.kiro, .warp] {
            let pager = try #require(ProviderPager.make(providers: providers, selected: selected))
            let choice = try #require(ProviderChoice(provider: pager.next))
            SwitchWidgetProviderIntent(provider: choice).switchProvider(
                saveSelection: { selected = $0 },
                reloadTimelines: { #expect($0 == CodexBarSwitcherWidget.kind) })
            #expect(selected == expected)
        }
        #expect(usage.provider.provider == .kiro)
    }
}
