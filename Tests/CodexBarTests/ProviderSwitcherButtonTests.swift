import AppKit
import Testing
@testable import CodexBar

@MainActor
struct ProviderSwitcherButtonTests {
    @Test
    func `icon button layouts retain their title and accessibility behavior`() throws {
        let icon = try #require(NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil))
        let inline = InlineIconToggleButton(title: "Inline", image: icon, target: nil, action: nil)
        let stacked = StackedToggleButton(title: "Stacked", image: icon, target: nil, action: nil)
        let buttons: [ProviderIconToggleButton] = [inline, stacked]
        #expect((buttons[0] as? StackedToggleButton) == nil)
        #expect((buttons[1] as? InlineIconToggleButton) == nil)
        for button in buttons {
            let stack = try #require(button.subviews.compactMap { $0 as? NSStackView }.first)
            let label = try #require(stack.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
            let imageView = try #require(stack.arrangedSubviews.compactMap { $0 as? NSImageView }.first)
            #expect(stack.orientation == (button === stacked ? .vertical : .horizontal))
            #expect(stack.spacing == (button === stacked ? 0 : 1))
            #expect(label.alignment == (button === stacked ? .center : .left))
            button.title = "Updated"
            button.setContentTintColor(.systemBlue)
            button.setTitleFontSize(15)
            #expect(button.title.isEmpty)
            #expect(button.image == nil)
            #expect(label.stringValue == "Updated")
            #expect(button.accessibilityLabel() == "Updated")
            #expect(label.textColor == .systemBlue)
            #expect(imageView.contentTintColor == .systemBlue)
            #expect(label.font?.pointSize == 15)
            let originalSize = button.intrinsicContentSize
            button.contentPadding.left += 3
            button.contentPadding.right += 5
            #expect(button.intrinsicContentSize.width == originalSize.width + 8)
        }
    }
}
