import AppKit
import CodexBarCore
import SwiftUI
import Testing
@testable import CodexBar

@MainActor
struct SettingsSidebarToolbarTests {
    @Test
    func `collapsing the sidebar hides sorting controls and reopening restores them`() async throws {
        guard #available(macOS 26.0, *) else { return }
        let window = self.makeWindow()
        defer { window.contentViewController = nil }
        try await self.settle(window)
        let content = try #require(window.contentView)
        let split = try #require(self.splitView(in: content))
        let controller = try #require(split.delegate as? NSSplitViewController)
        let sidebar = try #require(controller.splitViewItems.first)
        let toolbar = try #require(window.toolbar)
        let sortingLabels = Set([L("Sort providers alphabetically"), L("Provider sorting")])
        func visibleSortingLabels() -> Set<String> {
            Set(toolbar.items.filter { !$0.isHidden }.map(\.label)).intersection(sortingLabels)
        }
        #expect(visibleSortingLabels() == sortingLabels)
        sidebar.isCollapsed = true
        try await self.settle(window)
        #expect(visibleSortingLabels().isEmpty)
        sidebar.isCollapsed = false
        try await self.settle(window)
        #expect(visibleSortingLabels() == sortingLabels)
    }

    @Test
    func `Command F focuses search only in the key Settings window outside text editing`() async throws {
        let window = self.makeWindow()
        defer { window.contentViewController = nil }
        try await self.settle(window)
        let content = try #require(window.contentView)
        func keyEvent(_ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "f",
                charactersIgnoringModifiers: "f",
                isARepeat: false,
                keyCode: 3))
        }
        let event = try keyEvent(.command)
        window.makeFirstResponder(nil)
        #expect(!window.performKeyEquivalent(with: event))
        window.key = true
        let modified = try keyEvent([.shift, .command])
        #expect(!window.performKeyEquivalent(with: modified))
        let editor = NSTextView()
        content.addSubview(editor)
        #expect(window.makeFirstResponder(editor))
        #expect(!window.performKeyEquivalent(with: event))
        #expect(window.firstResponder === editor)
        editor.removeFromSuperview()
        window.makeFirstResponder(nil)
        try await self.settle(window)
        #expect(window.performKeyEquivalent(with: event))
        try await self.settle(window)
        let fieldEditor = try #require(window.firstResponder as? NSTextView)
        #expect(fieldEditor.isFieldEditor)
        fieldEditor.insertText("Menu Bar", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await self.settle(window)
        #expect(fieldEditor.string == "Menu Bar")
        window.makeFirstResponder(nil)
        let sidebar = (self.splitView(in: content)?.delegate as? NSSplitViewController)?.splitViewItems.first
        if #available(macOS 26, *) {
            try #require(sidebar).isCollapsed = true
        }
        try await self.settle(window)
        #expect(window.performKeyEquivalent(with: event))
        try await self.settle(window)
        #expect(sidebar?.isCollapsed != true)
        #expect((window.firstResponder as? NSTextView)?.string == "Menu Bar")
    }

    private func makeWindow() -> SidebarTestWindow {
        _ = NSApplication.shared
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let selection = PreferencesSelection(userDefaults: InMemoryUserDefaults())
        selection.pane = .menu
        let view = PreferencesView(
            settings: settings,
            store: store,
            updater: DisabledUpdaterController(),
            selection: selection)
            .defaultAppStorage(InMemoryUserDefaults())
        let window = SidebarTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 620),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentViewController = NSHostingController(rootView: view)
        return window
    }

    private func splitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        return view.subviews.lazy.compactMap { self.splitView(in: $0) }.first
    }

    private func settle(_ window: NSWindow) async throws {
        for _ in 0..<20 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private final class SidebarTestWindow: NSWindow {
    var key = false
    override var isKeyWindow: Bool {
        self.key
    }
}
