import CodexBarCore
import Darwin
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct ClaudeProviderRuntimeTests {
    @Test
    func `disabling adapter immediately clears retained accounts`() {
        let (settings, store) = self.makeStore()
        store.claudeSwapAccountSnapshots = [self.accountSnapshot()]
        store.claudeSwapLastRefreshAt = Date()
        store.claudeSwapLastError = "stale"
        store.claudeSwapDetectedVersion = "0.25.0"
        store.claudeSwapTransientState.versionProbedPath = "/stale/cswap"
        let runtime = ClaudeProviderRuntime()

        runtime.settingsDidChange(context: ProviderRuntimeContext(provider: .claude, settings: settings, store: store))

        #expect(store.claudeSwapAccountSnapshots.isEmpty)
        #expect(store.claudeSwapLastRefreshAt == nil)
        #expect(store.claudeSwapLastError == nil)
        #expect(store.claudeSwapDetectedVersion == nil)
        #expect(store.claudeSwapTransientState.versionProbedPath == nil)
    }

    @Test
    func `disabled Claude provider does not restart adapter`() {
        let (settings, store) = self.makeStore()
        settings.claudeSwapExecutablePath = "/path/to/cswap"
        settings.claudeSwapEnabled = true
        let runtime = ClaudeProviderRuntime()
        let context = ProviderRuntimeContext(provider: .claude, settings: settings, store: store)

        runtime.stop(context: context)
        runtime.settingsDidChange(context: context)

        #expect(!store.isEnabled(.claude))
        #expect(store.claudeSwapRefreshTask == nil)
    }

    @Test
    func `late adapter result is rejected after executable path changes`() async throws {
        let (settings, store) = self.makeStore()
        let executable = try self.makeFakeExecutable()
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = executable
        settings.claudeSwapEnabled = true

        let refresh = Task { @MainActor in
            await store.refreshClaudeSwapAccounts()
        }
        try await Task.sleep(for: .milliseconds(100))
        settings.claudeSwapExecutablePath = "/new/path/to/cswap"
        await refresh.value

        #expect(store.claudeSwapAccountSnapshots.isEmpty)
        #expect(store.claudeSwapLastRefreshAt == nil)
    }

    @Test
    func `failed version probe retries on the next adapter refresh`() async throws {
        let (settings, store) = self.makeStore()
        let fixture = try self.makeVersionRecoveryExecutable(delayFirstProbe: false)
        defer { fixture.cleanup() }
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = fixture.executablePath
        settings.claudeSwapEnabled = true

        await store.refreshClaudeSwapAccounts()

        #expect(store.claudeSwapDetectedVersion == nil)
        #expect(store.claudeSwapTransientState.versionProbedPath == nil)
        #expect(store.claudeSwapAccountSnapshots.count == 1)

        await store.refreshClaudeSwapAccounts()

        #expect(store.claudeSwapDetectedVersion == "0.25.0")
        #expect(store.claudeSwapTransientState.versionProbedPath == fixture.executablePath)
        #expect(try String(contentsOf: fixture.countURL, encoding: .utf8) == "2\n")
    }

    @Test(.timeLimit(.minutes(3)))
    func `replacement refresh cannot publish a cancelled older version probe`() async throws {
        let (settings, store) = self.makeStore()
        let fixture = try self.makeVersionRecoveryExecutable(delayFirstProbe: true)
        defer { fixture.cleanup() }
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = fixture.executablePath
        settings.claudeSwapEnabled = true

        store.scheduleClaudeSwapAccountRefresh()
        let first = try #require(store.claudeSwapRefreshTask)
        defer { first.cancel() }
        let completion = Task {
            await first.value
            fixture.finishSignal()
        }
        let started = await fixture.started.first(where: { @Sendable _ in true })
        try #require(started != nil)
        #expect(try String(contentsOf: fixture.countURL, encoding: .utf8) == "1\n")

        store.scheduleClaudeSwapAccountRefresh()
        let replacement = try #require(store.claudeSwapRefreshTask)
        await replacement.value
        await first.value
        await completion.value

        #expect(store.claudeSwapDetectedVersion == "0.25.0")
        #expect(store.claudeSwapTransientState.versionProbedPath == fixture.executablePath)
        #expect(store.claudeSwapAccountSnapshots.count == 1)
        #expect(try String(contentsOf: fixture.countURL, encoding: .utf8) == "2\n")
    }

    @Test
    func `explicit account activation is serialized through claude swap and refreshes Claude`() async throws {
        let (settings, store) = self.makeStore()
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-swap-switch-args-\(UUID().uuidString)")
        let executable = try self.makeSwitchExecutable(marker: marker)
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = executable
        settings.claudeSwapEnabled = true
        let accountID = ProviderAccountIdentity(source: ClaudeSwapAccountProjection.sourceName, opaqueID: "2")
        store.claudeSwapAccountSnapshots = [ProviderAccountUsageSnapshot(
            id: accountID,
            provider: .claude,
            displayLabel: "switch@example.com",
            isActive: false,
            canActivate: true,
            snapshot: nil,
            error: nil,
            sourceLabel: ClaudeSwapAccountProjection.sourceLabel)]
        var refreshedProviders: [UsageProvider] = []
        store._test_providerRefreshOverride = { refreshedProviders.append($0) }
        defer { store._test_providerRefreshOverride = nil }

        store.switchClaudeSwapAccount(accountID)
        let task = try #require(store.claudeSwapTransientState.task)
        await task.value

        let arguments = try String(contentsOf: marker, encoding: .utf8)
        #expect(arguments == "--switch-to\n2\n--json\n")
        #expect(refreshedProviders == [.claude])
        #expect(store.claudeSwapTransientState.task == nil)
        #expect(store.claudeSwapTransientState.switchingAccountID == nil)
        #expect(store.claudeSwapTransientState.lastError == nil)
        #expect(store.claudeSwapTransientState.lastErrorAccountID == nil)
    }

    @Test
    func `non actionable account cannot start credential transaction`() throws {
        let (settings, store) = self.makeStore()
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = "/path/to/cswap"
        settings.claudeSwapEnabled = true
        let accountID = ProviderAccountIdentity(source: ClaudeSwapAccountProjection.sourceName, opaqueID: "2")
        store.claudeSwapAccountSnapshots = [ProviderAccountUsageSnapshot(
            id: accountID,
            provider: .claude,
            displayLabel: "expired@example.com",
            isActive: false,
            canActivate: false,
            snapshot: nil,
            error: "Token expired",
            sourceLabel: ClaudeSwapAccountProjection.sourceLabel)]

        store.switchClaudeSwapAccount(accountID)

        #expect(store.claudeSwapTransientState.task == nil)
    }

    @Test
    func `failed activation stays scoped to its requested account`() async throws {
        let (settings, store) = self.makeStore()
        let executable = try self.makeFailedSwitchExecutable()
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = executable
        settings.claudeSwapEnabled = true
        let accountID = ProviderAccountIdentity(source: ClaudeSwapAccountProjection.sourceName, opaqueID: "2")
        store.claudeSwapAccountSnapshots = [ProviderAccountUsageSnapshot(
            id: accountID,
            provider: .claude,
            displayLabel: "switch@example.com",
            isActive: false,
            canActivate: true,
            snapshot: nil,
            error: nil,
            sourceLabel: ClaudeSwapAccountProjection.sourceLabel)]
        store._test_providerRefreshOverride = { _ in }
        defer { store._test_providerRefreshOverride = nil }

        store.switchClaudeSwapAccount(accountID)
        let task = try #require(store.claudeSwapTransientState.task)
        await task.value

        #expect(store.claudeSwapTransientState.lastError?.contains("credentials missing") == true)
        #expect(store.claudeSwapTransientState.lastErrorAccountID == accountID)
    }

    @Test
    func `configuration change during provider refresh discards switch result`() async throws {
        let (settings, store) = self.makeStore()
        let executable = try self.makeFailedSwitchExecutable()
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = executable
        settings.claudeSwapEnabled = true
        let accountID = ProviderAccountIdentity(source: ClaudeSwapAccountProjection.sourceName, opaqueID: "2")
        store.claudeSwapAccountSnapshots = [ProviderAccountUsageSnapshot(
            id: accountID,
            provider: .claude,
            displayLabel: "switch@example.com",
            isActive: false,
            canActivate: true,
            snapshot: nil,
            error: nil,
            sourceLabel: ClaudeSwapAccountProjection.sourceLabel)]
        store._test_providerRefreshOverride = { _ in
            settings.claudeSwapExecutablePath = "/new/path/to/cswap"
        }
        defer { store._test_providerRefreshOverride = nil }

        store.switchClaudeSwapAccount(accountID)
        let task = try #require(store.claudeSwapTransientState.task)
        await task.value

        #expect(store.claudeSwapTransientState.task == nil)
        #expect(store.claudeSwapTransientState.switchingAccountID == nil)
        #expect(store.claudeSwapTransientState.lastError == nil)
        #expect(store.claudeSwapTransientState.lastErrorAccountID == nil)
    }

    @Test
    func `unavailable refresh retains previous at limit snapshot`() async throws {
        let (settings, store) = self.makeStore()
        let executable = try self.makeUnavailableListExecutable()
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = executable
        settings.claudeSwapEnabled = true
        let now = Date()
        let previous = ClaudeSwapAccountProjection.accountSnapshots(
            from: ClaudeSwapAccountList(
                activeAccountNumber: 1,
                accounts: [
                    ClaudeSwapAccountRow(
                        number: 1,
                        email: "a@b.c",
                        isActive: true,
                        usageStatus: .ok,
                        fiveHour: ClaudeSwapUsageWindow(
                            usedPercent: 100,
                            resetsAt: now.addingTimeInterval(3600)),
                        sevenDay: ClaudeSwapUsageWindow(
                            usedPercent: 100,
                            resetsAt: now.addingTimeInterval(86400))),
                ]),
            now: now)
        store.claudeSwapAccountSnapshots = previous

        await store.refreshClaudeSwapAccounts()

        let account = try #require(store.claudeSwapAccountSnapshots.first)
        #expect(account.id == ProviderAccountIdentity(source: "claude-swap", opaqueID: "1"))
        #expect(account.snapshot?.primary?.usedPercent == 100)
        #expect(account.snapshot?.secondary?.usedPercent == 100)
        #expect(account.snapshot?.updatedAt == now)
        let error = try #require(account.error)
        #expect(error.contains("Session limit reached"))
        #expect(error.contains("Weekly limit reached"))
        #expect(!error.contains("Usage fetch failed"))
        #expect(store.claudeSwapLastError == nil)
    }

    private func makeStore() -> (SettingsStore, UsageStore) {
        let settings = testSettingsStore(
            suiteName: "ClaudeProviderRuntimeTests",
            userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        return (settings, store)
    }

    private func accountSnapshot() -> ProviderAccountUsageSnapshot {
        ProviderAccountUsageSnapshot(
            id: ProviderAccountIdentity(source: ClaudeSwapAccountProjection.sourceName, opaqueID: "1"),
            provider: .claude,
            displayLabel: "account@example.com",
            isActive: false,
            snapshot: nil,
            error: "Token expired",
            sourceLabel: ClaudeSwapAccountProjection.sourceLabel)
    }

    private func makeFakeExecutable() throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-runtime-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("cswap")
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo 'cswap 0.16.0'
          exit 0
        fi
        sleep 0.3
        cat <<'EOF'
        {"schemaVersion":1,"activeAccountNumber":1,"accounts":[
          {"number":1,"email":"a@b.c","active":true,"usageStatus":"ok","usage":{"fiveHour":{"pct":12.5}}}
        ]}
        EOF
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private struct VersionRecoveryExecutable: Sendable {
        let executablePath: String
        let countURL: URL
        let started: AsyncStream<Void>
        let finishSignal: @Sendable () -> Void
        let cleanup: @Sendable () -> Void
    }

    private func makeVersionRecoveryExecutable(delayFirstProbe: Bool) throws -> VersionRecoveryExecutable {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-swap-version-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let executable = directory.appendingPathComponent("cswap")
        let countURL = directory.appendingPathComponent("version-count.txt")
        let readyPath = directory.appendingPathComponent("ready").path
        let releasePath = directory.appendingPathComponent("release").path
        try #require(mkfifo(readyPath, 0o600) == 0)
        try #require(mkfifo(releasePath, 0o600) == 0)
        let descriptor = open(readyPath, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        try #require(descriptor >= 0)
        let ready = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let signal = AsyncStream<Void>.makeStream()
        ready.readabilityHandler = { handle in
            if !handle.availableData.isEmpty { signal.continuation.yield(()) }
            signal.continuation.finish()
        }
        signal.continuation.onTermination = { _ in ready.readabilityHandler = nil }
        let firstProbeAction = delayFirstProbe ? "read -r release < '\(releasePath)'" : "exit 9"
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          count=0
          if [ -f '\(countURL.path)' ]; then count=$(/bin/cat '\(countURL.path)'); fi
          count=$((count + 1))
          printf '%s\\n' "$count" > '\(countURL.path)'
          if [ "$count" -eq 1 ]; then
            printf 'ready\\n' > '\(readyPath)'
            \(firstProbeAction)
          fi
          printf '%s\\n' 'cswap 0.25.0'
          exit 0
        fi
        printf '%s\\n' '{"schemaVersion":1,"activeAccountNumber":1,"accounts":['
        printf '%s\\n' '{"number":1,"email":"fixture@example.com","active":true,"usageStatus":"ok",'
        printf '%s\\n' '"usage":{"fiveHour":{"pct":12.5}}}]}'
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return VersionRecoveryExecutable(
            executablePath: executable.path,
            countURL: countURL,
            started: signal.stream,
            finishSignal: { signal.continuation.finish() },
            cleanup: {
                signal.continuation.finish()
                try? ready.close()
                try? FileManager.default.removeItem(at: directory)
            })
    }

    private func makeSwitchExecutable(marker: URL) throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-switch-runtime-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("cswap")
        let script = """
        #!/bin/sh
        printf '%s\n' "$@" > '\(marker.path)'
        echo '{"schemaVersion":1,"switched":true,"from":{"number":1},"to":{"number":2},"reason":"switched"}'
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func makeUnavailableListExecutable() throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-unavailable-runtime-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("cswap")
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo 'cswap 0.22.0'
          exit 0
        fi
        cat <<'EOF'
        {"schemaVersion":1,"activeAccountNumber":1,"accounts":[
          {"number":1,"email":"a@b.c","active":true,"usageStatus":"unavailable","usage":null}
        ]}
        EOF
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func makeFailedSwitchExecutable() throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-failed-switch-runtime-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("cswap")
        let script = """
        #!/bin/sh
        echo '{"schemaVersion":1,"error":{"type":"SwitchError","message":"credentials missing"}}'
        exit 1
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }
}
