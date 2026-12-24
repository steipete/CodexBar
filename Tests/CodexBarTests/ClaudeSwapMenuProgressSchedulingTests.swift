import AppKit
import CodexBarCore
import Darwin
import Foundation
import Testing
@testable import CodexBar

@MainActor
@Suite(.serialized)
struct ClaudeSwapMenuProgressSchedulingTests {
    @Test
    func `rejected retained card action preserves later account progress rebuilds`() async throws {
        try await self.withFixture { fixture in
            let action = try #require(fixture.controller.claudeSwapAccountSwitchAction(
                fixture.target, menu: fixture.menu))
            action()
            let task = try #require(fixture.store.claudeSwapTransientState.task)
            let generation = try #require(fixture.controller.menuSession.menuInteractionGeneration(
                for: ObjectIdentifier(fixture.menu)))

            // The same card closure can outlive its enabled button until the scheduled rebuild runs.
            action()
            #expect(fixture.controller.menuSession.menuInteractionGeneration(
                for: ObjectIdentifier(fixture.menu)) == generation)
            #expect(fixture.store.claudeSwapTransientState.switchPhase == .activating)
            Self.drainTracking()
            #expect(fixture.rebuildPhases == [.activating])

            try fixture.releaseSubprocess()
            await fixture.gate.waitForArrival()
            try #require(fixture.gate.isWaiting)
            Self.drainTracking()
            #expect(fixture.rebuildPhases == [.activating, .reconciling])
            #expect(fixture.store.claudeSwapTransientState.task != nil)
            #expect(fixture.store.claudeSwapAccountSnapshots.first(where: \.isActive)?.id == fixture.active.id)

            fixture.gate.open()
            await task.value
            Self.drainTracking()
            #expect(fixture.rebuildPhases == [.activating, .reconciling, nil])
            #expect(fixture.store.claudeSwapTransientState.task == nil)
            #expect(fixture.gate.arrivals == 1)
            #expect(try String(contentsOf: fixture.callsURL, encoding: .utf8) == "--switch-to\n2\n--json\n")
        }
    }

    @Test(arguments: Invalidation.allCases)
    func `queued account progress cannot overwrite a changed menu context`(invalidation: Invalidation) async throws {
        try await self.withFixture { fixture in
            let action = try #require(fixture.controller.claudeSwapAccountSwitchAction(
                fixture.target, menu: fixture.menu))
            action()
            let task = try #require(fixture.store.claudeSwapTransientState.task)
            #expect(fixture.controller.menuNeedsRefresh(fixture.menu))

            // Invalidate after the real activation callback enqueues work, before its run-loop turn.
            switch invalidation {
            case .configuration:
                fixture.store.clearClaudeSwapAccountState()
            case .provider:
                fixture.controller.selectedMenuProvider = .codex
            case .interaction:
                fixture.controller.advanceMenuInteraction(for: fixture.menu)
            case .inspection:
                fixture.controller.claudeSwapInspectedAccountID = fixture.active.id
            }
            Self.drainTracking()
            #expect(fixture.rebuildPhases.isEmpty)

            try fixture.releaseSubprocess()
            if invalidation != .configuration {
                await fixture.gate.waitForArrival()
                try #require(fixture.gate.isWaiting)
                Self.drainTracking()
                #expect(fixture.rebuildPhases.isEmpty)
            }
            fixture.gate.open()
            await task.value
            Self.drainTracking()
            #expect(fixture.rebuildPhases.isEmpty)
            #expect(fixture.store.claudeSwapTransientState.task == nil)
            #expect(fixture.store.claudeSwapTransientState.switchPhase == nil)
            #expect(fixture.gate.arrivals == (invalidation == .configuration ? 0 : 1))
        }
    }

    enum Invalidation: CaseIterable, Equatable, Sendable {
        case configuration
        case provider
        case interaction
        case inspection
    }

    private func withFixture(_ body: (ClaudeSwapMenuProgressFixture) async throws -> Void) async throws {
        let previousRendering = StatusItemController.menuCardRenderingEnabled
        let previousRefresh = StatusItemController.menuRefreshEnabled
        StatusItemController.menuCardRenderingEnabled = false
        StatusItemController.setMenuRefreshEnabledForTesting(true)
        defer {
            StatusItemController.menuCardRenderingEnabled = previousRendering
            StatusItemController.setMenuRefreshEnabledForTesting(previousRefresh)
        }
        let fixture = try ClaudeSwapMenuProgressFixture()
        do {
            try await body(fixture)
        } catch {
            await fixture.cleanup()
            throw error
        }
        await fixture.cleanup()
    }

    private static func drainTracking() {
        CFRunLoopRunInMode(CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString), 0.1, true)
    }
}

@MainActor
private final class ClaudeSwapMenuProgressFixture {
    let navigation: CodexWorkspacesNavigationFixture
    let controller: StatusItemController
    let menu: NSMenu
    let executable: URL
    let releaseHandle: FileHandle
    let gate: TestGate
    let active: ProviderAccountUsageSnapshot
    let target: ProviderAccountUsageSnapshot
    var rebuildPhases: [ClaudeSwapSwitchPhase?] = []

    var store: UsageStore {
        self.navigation.store
    }

    var callsURL: URL {
        URL(fileURLWithPath: self.executable.path + ".calls")
    }

    init() throws {
        let navigation = try CodexWorkspacesNavigationFixture(userDefaults: InMemoryUserDefaults())
        self.navigation = navigation
        let executable = navigation.files.root.appendingPathComponent("cswap-menu-progress")
        self.executable = executable
        let releasePath = executable.path + ".release"
        try #require(mkfifo(releasePath, 0o600) == 0)
        let descriptor = open(releasePath, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        try #require(descriptor >= 0)
        self.releaseHandle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let active = Self.account(slot: "1", active: true)
        let target = Self.account(slot: "2", active: false)
        self.active = active
        self.target = target
        let gate = TestGate()
        self.gate = gate
        let script = #"""
        #!/bin/sh
        if [ "$#" -ne 3 ] || [ "$1" != "--switch-to" ] || [ "$2" != "2" ] || [ "$3" != "--json" ]; then
          exit 64
        fi
        printf '%s\n' "$@" >> '\#(executable.path).calls'
        read -r release < '\#(releasePath)'
        echo '{"schemaVersion":1,"switched":true,"from":{"number":1},"to":{"number":2},"reason":"switched"}'
        """#
        try FakeExecutable.install(script, at: executable)
        let settings = navigation.settings
        settings.mergeIcons = true
        settings.selectedMenuProvider = .claude
        settings.mergedMenuLastSelectedWasOverview = false
        settings.multiAccountMenuLayout = .stacked
        settings.agentSessionsEnabled = false
        settings.claudeSwapExecutablePath = executable.path
        settings.claudeSwapEnabled = true
        settings.setProviderEnabled(
            provider: .claude,
            metadata: ProviderDescriptorRegistry.descriptor(for: .claude).metadata,
            enabled: true)
        navigation.store.claudeSwapAccountSnapshots = [active, target]
        navigation.store._test_providerRefreshOverride = { provider in
            #expect(provider == .claude)
            await gate.wait()
        }
        let controller = navigation.makeController()
        self.controller = controller
        self.menu = controller.makeMenu(for: .claude)
        // Register only menu lifecycle state; unrelated menu-open refreshes are outside this wiring regression.
        self.controller.mergedMenu = self.menu
        self.controller.beginMenuTrackingSession(for: self.menu)
        self.controller.openMenus[ObjectIdentifier(self.menu)] = self.menu
        self.controller.markMenuFresh(self.menu)
        self.controller._test_openMenuRebuildObserver = { [weak self] rebuilt in
            guard let self else { return }
            #expect(rebuilt === self.menu)
            self.rebuildPhases.append(self.store.claudeSwapTransientState.switchPhase)
        }
    }

    func releaseSubprocess() throws {
        try self.releaseHandle.write(contentsOf: Data([0x0A]))
    }

    func cleanup() async {
        try? self.releaseSubprocess()
        self.gate.open()
        await self.store.claudeSwapTransientState.task?.value
        try? self.releaseHandle.close()
        self.controller._test_openMenuRebuildObserver = nil
        self.controller.releaseStatusItemsForTesting()
        self.store._test_providerRefreshOverride = nil
        await self.store.widgetSnapshotPersistTask?.value
        self.navigation.cleanup()
    }

    private static func account(slot: String, active: Bool) -> ProviderAccountUsageSnapshot {
        .init(
            id: .init(source: ClaudeSwapAccountProjection.sourceName, opaqueID: slot),
            provider: .claude,
            displayLabel: "account-\(slot)@example.invalid",
            isActive: active,
            canActivate: !active,
            snapshot: nil,
            error: nil,
            sourceLabel: ClaudeSwapAccountProjection.sourceLabel)
    }
}
