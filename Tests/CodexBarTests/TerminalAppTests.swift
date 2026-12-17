import AppKit
import Foundation
import Testing
@testable import CodexBar

@Suite("TerminalApp")
struct TerminalAppTests {
    @Test
    @MainActor
    func `default is terminal`() {
        let suite = "TerminalAppTests-\(UUID().uuidString)"
        let defaults = InMemoryUserDefaults()
        let store = testSettingsStore(suiteName: suite, userDefaults: defaults)
        #expect(store.terminalApp == .terminal)
    }

    @Test
    @MainActor
    func `setting terminal app persists it`() {
        let suite = "TerminalAppTests-\(UUID().uuidString)"
        let defaults = InMemoryUserDefaults()
        let store = testSettingsStore(suiteName: suite, userDefaults: defaults)
        store.terminalApp = .iTerm
        #expect(store.terminalApp == .iTerm)
        #expect(defaults.string(forKey: "terminalApp") == "iTerm")
    }

    @Test(arguments: [TerminalApp.warp, .rex, .tern])
    @MainActor
    func `setting a terminal persists and reloads it`(terminal: TerminalApp) {
        let suite = "TerminalAppTests-\(UUID().uuidString)"
        let defaults = InMemoryUserDefaults()
        let store = testSettingsStore(suiteName: suite, userDefaults: defaults)
        store.terminalApp = terminal

        let reloaded = testSettingsStore(suiteName: suite, userDefaults: defaults)

        #expect(defaults.string(forKey: "terminalApp") == terminal.rawValue)
        #expect(reloaded.terminalApp == terminal)
    }

    @Test
    @MainActor
    func `invalid stored value falls back to terminal`() {
        let suite = "TerminalAppTests-\(UUID().uuidString)"
        let defaults = InMemoryUserDefaults()
        defaults.set("nonexistent", forKey: "terminalApp")
        let store = testSettingsStore(suiteName: suite, userDefaults: defaults)
        #expect(store.terminalApp == .terminal)
    }

    @Test
    func `Warp is a stable terminal choice`() {
        #expect(TerminalApp.warp.rawValue == "warp")
        #expect(TerminalApp.warp.label == "Warp")
        #expect(TerminalApp.warp.bundleIdentifier == "dev.warp.Warp-Stable")
    }

    @Test
    func `Tern is detected by the Stencil bundle identifier`() {
        let bundleID = "so.stencil.tern"
        let url = URL(fileURLWithPath: "/Applications/Tern.app")
        #expect(TerminalApp.tern.rawValue == "tern")
        #expect(TerminalApp.tern.label == "Tern")
        #expect(TerminalApp.tern.bundleIdentifier == bundleID)
        #expect(TerminalApp.pickerOptions(selected: .terminal) { $0 == bundleID ? url : nil } == [.terminal, .tern])
    }

    @Test
    func `Rex is detected by the Superlogical bundle identifier`() {
        let bundleID = "com.superlogical.rex"
        let url = URL(fileURLWithPath: "/Applications/Rex.app")
        #expect(TerminalApp.rex.label == "Rex")
        #expect(TerminalApp.rex.bundleIdentifier == bundleID)
        #expect(TerminalApp.pickerOptions(selected: .terminal) { $0 == bundleID ? url : nil } == [.terminal, .rex])
    }

    @Test
    func `picker options include Terminal and detected alternatives`() {
        let iTermURL = URL(fileURLWithPath: "/Applications/iTerm.app")
        let installed = TerminalApp.pickerOptions(selected: .terminal) { bundleIdentifier in
            bundleIdentifier == TerminalApp.iTerm.bundleIdentifier ? iTermURL : nil
        }

        #expect(installed == [.terminal, .iTerm])
        #expect(TerminalApp.pickerOptions(selected: .terminal) { _ in nil } == [.terminal])

        let ghosttyURL = URL(fileURLWithPath: "/Applications/Ghostty.app")
        let withGhostty = TerminalApp.pickerOptions(selected: .terminal) { bundleIdentifier in
            bundleIdentifier == TerminalApp.ghostty.bundleIdentifier ? ghosttyURL : nil
        }

        #expect(withGhostty == [.terminal, .ghostty])

        let warpURL = URL(fileURLWithPath: "/Applications/Warp.app")
        let withWarp = TerminalApp.pickerOptions(selected: .terminal) { bundleIdentifier in
            bundleIdentifier == TerminalApp.warp.bundleIdentifier ? warpURL : nil
        }

        #expect(withWarp == [.terminal, .warp])
    }

    @Test
    func `picker options preserve an unavailable persisted selection`() {
        #expect(TerminalApp.pickerOptions(selected: .terminal) { _ in nil } == [.terminal])
        #expect(TerminalApp.pickerOptions(selected: .iTerm) { _ in nil } == [.terminal, .iTerm])
        #expect(TerminalApp.pickerOptions(selected: .ghostty) { _ in nil } == [.terminal, .ghostty])
        #expect(TerminalApp.pickerOptions(selected: .rex) { _ in nil } == [.terminal, .rex])
        #expect(TerminalApp.pickerOptions(selected: .tern) { _ in nil } == [.terminal, .tern])
        #expect(TerminalApp.pickerOptions(selected: .warp) { _ in nil } == [.terminal, .warp])
    }

    @Test
    @MainActor
    func `picker icon has compact intrinsic size`() {
        let source = NSImage(size: NSSize(width: 128, height: 64))

        let icon = TerminalApp.pickerIcon(from: source)

        #expect(icon.size == NSSize(width: 16, height: 16))
    }

    @Test
    @MainActor
    func `zero size picker icon remains compact`() {
        let icon = TerminalApp.pickerIcon(from: NSImage(size: .zero))

        #expect(icon.size == NSSize(width: 16, height: 16))
    }

    @Test
    func `all cases have unique bundle identifiers`() {
        let ids = TerminalApp.allCases.map(\.bundleIdentifier)
        #expect(Set(ids).count == TerminalApp.allCases.count)
    }

    @Test
    func `all cases have non-empty labels`() {
        for app in TerminalApp.allCases {
            #expect(!app.label.isEmpty)
        }
    }

    @Test
    func `round-trip all cases through raw value`() {
        for app in TerminalApp.allCases {
            #expect(TerminalApp(rawValue: app.rawValue) == app)
        }
    }

    @Test
    func `escapes commands embedded in AppleScript strings`() {
        let escaped = TerminalApp.escapeForAppleScript(#"echo "C:\tmp""#)

        #expect(escaped == #"echo \"C:\\tmp\""#)
    }

    @Test
    func `builds terminal-specific launch scripts`() throws {
        let command = #"echo "hello""#
        let terminalScript = try #require(TerminalApp.terminal.appleScript(command: command))
        let iTermScript = try #require(TerminalApp.iTerm.appleScript(command: command))
        let ghosttyScript = try #require(TerminalApp.ghostty.appleScript(command: command))
        let rexScript = try #require(TerminalApp.rex.appleScript(command: command))

        #expect(terminalScript.contains(#"tell application "Terminal""#))
        #expect(terminalScript.contains(#"do script "echo \"hello\"""#))
        #expect(iTermScript.contains(#"tell application "iTerm""#))
        #expect(iTermScript.contains(#"write text "echo \"hello\"""#))
        #expect(ghosttyScript.contains(#"tell application "Ghostty""#))
        #expect(ghosttyScript.contains(#"new window with configuration {initial input:"echo \"hello\"" & linefeed}"#))
        #expect(rexScript == #"""
        tell application id "com.superlogical.rex"
            new session running "echo \"hello\""
        end tell
        """#)
        #expect(TerminalApp.tern.appleScript(command: command) == nil)
        #expect(TerminalApp.warp.appleScript(command: command) == nil)
    }

    @Test
    func `escapes every TOML basic string control character`() {
        let value = "a\u{8}\t\n\u{c}\r\"\\\u{1}\u{7f}é"

        #expect(TerminalApp.escapeForTOML(value) == #"a\b\t\n\f\r\"\\\u0001\u007Fé"#)
    }

    @Test
    func `builds a Warp tab config for one terminal pane`() {
        let config = TerminalApp.warpTabConfig(
            name: "codexbar_test",
            command: "printf \"hello\"\nnext",
            directory: #"/tmp/dir "quoted"\child"#)

        #expect(config == WarpTerminalConfig.marker + #"""
        name = "codexbar_test"

        [[panes]]
        id = "main"
        type = "terminal"
        directory = "/tmp/dir \"quoted\"\\child"
        commands = ["printf \"hello\"\nnext"]
        """#)
    }

    @Test
    @MainActor
    func `Warp launch targets the installed app with a private unique config`() async throws {
        let home = Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let warpURL = URL(fileURLWithPath: "/Applications/Warp.app")
        let identifier = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let configURL = home
            .appendingPathComponent(".warp/tab_configs")
            .appendingPathComponent("codexbar_00000000000000000000000000000001.toml")
        var openedURLs: [URL] = []
        var openedApplicationURL: URL?
        var openConfiguration: NSWorkspace.OpenConfiguration?
        var cleanupDelay: Duration?
        var cleanupAction: (@MainActor () -> Void)?
        var scripts: [String] = []
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: home,
            applicationURL: { $0 == TerminalApp.warp.bundleIdentifier ? warpURL : nil },
            identifier: { identifier },
            executeAppleScript: {
                scripts.append($0)
                return true
            },
            open: { urls, applicationURL, configuration in
                #expect(FileManager.default.fileExists(atPath: configURL.path))
                openedURLs = urls
                openedApplicationURL = applicationURL
                openConfiguration = configuration
            },
            scheduleCleanup: {
                cleanupDelay = $0
                cleanupAction = $1
            })

        let result = await TerminalLauncher(dependencies: dependencies).launch(
            .warp,
            command: #"echo "hello""#)

        #expect(result == .selected)
        #expect(scripts.isEmpty)
        #expect(openedApplicationURL == warpURL)
        #expect(openedURLs.map(\.absoluteString) == [
            "warp://tab_config/codexbar_00000000000000000000000000000001",
        ])
        #expect(openConfiguration?.activates == true)
        #expect(openConfiguration?.createsNewApplicationInstance == false)
        #expect(openConfiguration?.allowsRunningApplicationSubstitution == false)
        #expect(openConfiguration?.addsToRecentItems == false)

        #expect(cleanupDelay == .seconds(60))
        #expect(cleanupAction != nil)
        #expect(configURL == home
            .appendingPathComponent(".warp/tab_configs")
            .appendingPathComponent("codexbar_00000000000000000000000000000001.toml"))
        let content = try String(contentsOf: configURL, encoding: .utf8)
        #expect(content.contains(#"commands = ["echo \"hello\""]"#))
        let attributes = try FileManager.default.attributesOfItem(atPath: configURL.path)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
        #expect(permissions == 0o600)
        cleanupAction?()
        #expect(FileManager.default.fileExists(atPath: configURL.path) == false)
    }

    @Test
    @MainActor
    func `consecutive Warp launches keep independent configs and cleanup`() async throws {
        let home = Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let warpURL = URL(fileURLWithPath: "/Applications/Warp.app")
        let identifiers = try UUIDSequence([
            #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001")),
            #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002")),
        ])
        var routedURLs: [URL] = []
        var cleanupActions: [@MainActor () -> Void] = []
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: home,
            applicationURL: { _ in warpURL },
            identifier: { identifiers.next() },
            executeAppleScript: { _ in false },
            open: { urls, _, _ in routedURLs.append(contentsOf: urls) },
            scheduleCleanup: { _, action in cleanupActions.append(action) })
        let launcher = TerminalLauncher(dependencies: dependencies)

        #expect(await launcher.launch(.warp, command: "first") == .selected)
        #expect(await launcher.launch(.warp, command: "second") == .selected)

        #expect(Set(routedURLs).count == 2)
        let files = try FileManager.default.contentsOfDirectory(
            at: home.appendingPathComponent(".warp/tab_configs"),
            includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        let contents = try files.map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(contents.contains { $0.contains(#"commands = ["first"]"#) })
        #expect(contents.contains { $0.contains(#"commands = ["second"]"#) })
        #expect(cleanupActions.count == 2)

        cleanupActions[0]()
        let afterFirstCleanup = try FileManager.default.contentsOfDirectory(
            at: home.appendingPathComponent(".warp/tab_configs"),
            includingPropertiesForKeys: nil)
        #expect(afterFirstCleanup.count == 1)
        #expect(try String(contentsOf: afterFirstCleanup[0], encoding: .utf8).contains(#"commands = ["second"]"#))

        cleanupActions[1]()
        let afterSecondCleanup = try FileManager.default.contentsOfDirectory(
            at: home.appendingPathComponent(".warp/tab_configs"),
            includingPropertiesForKeys: nil)
        #expect(afterSecondCleanup.isEmpty)
    }

    @Test
    @MainActor
    func `cleanup failure does not change a successful Warp launch`() async throws {
        let home = Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var cleanupAction: (@MainActor () -> Void)?
        var routedConfigURL: URL?
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: home,
            applicationURL: { _ in URL(fileURLWithPath: "/Applications/Warp.app") },
            identifier: { UUID() },
            executeAppleScript: { _ in false },
            open: { urls, _, _ in
                let stem = try #require(urls.first?.lastPathComponent)
                routedConfigURL = home.appendingPathComponent(".warp/tab_configs/\(stem).toml")
            },
            scheduleCleanup: { _, action in cleanupAction = action })

        let result = await TerminalLauncher(dependencies: dependencies).launch(.warp, command: "claude")
        let configURL = try #require(routedConfigURL)
        try FileManager.default.removeItem(at: configURL)
        cleanupAction?()

        #expect(result == .selected)
        #expect(cleanupAction != nil)
    }

    @Test
    @MainActor
    func `Warp launch failure cleans up and falls back exactly once`() async throws {
        let home = Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let warpURL = URL(fileURLWithPath: "/Applications/Warp.app")
        var scripts: [String] = []
        let unrelatedURL = home.appendingPathComponent(".warp/tab_configs/keep.toml")
        try FileManager.default.createDirectory(
            at: unrelatedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try "keep".write(to: unrelatedURL, atomically: true, encoding: .utf8)
        var generatedURL: URL?
        var cleanupScheduleCount = 0
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: home,
            applicationURL: { _ in warpURL },
            identifier: { UUID() },
            executeAppleScript: {
                scripts.append($0)
                return true
            },
            open: { _, _, _ in
                let files = try FileManager.default.contentsOfDirectory(
                    at: unrelatedURL.deletingLastPathComponent(),
                    includingPropertiesForKeys: nil)
                generatedURL = files.first { $0.lastPathComponent.hasPrefix("codexbar_") }
                throw TestLaunchError.failed
            },
            scheduleCleanup: { _, _ in cleanupScheduleCount += 1 })

        let result = await TerminalLauncher(dependencies: dependencies).launch(.warp, command: "claude")

        #expect(result == .fallback)
        #expect(scripts.count == 1)
        #expect(scripts[0].contains(#"tell application "Terminal""#))
        #expect(cleanupScheduleCount == 0)
        #expect(generatedURL != nil)
        #expect(FileManager.default.fileExists(atPath: generatedURL?.path ?? "") == false)
        #expect(FileManager.default.fileExists(atPath: unrelatedURL.path))
    }

    @Test
    @MainActor
    func `missing Warp falls back without creating a config`() async {
        let home = Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var scripts: [String] = []
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: home,
            applicationURL: { _ in nil },
            identifier: { UUID() },
            executeAppleScript: {
                scripts.append($0)
                return true
            },
            open: { _, _, _ in Issue.record("open should not run") },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(.warp, command: "claude")

        #expect(result == .fallback)
        #expect(scripts.count == 1)
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".warp").path) == false)
    }

    @Test
    @MainActor
    func `Warp config creation failure prevents routing and falls back`() async throws {
        let home = Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "blocks directory creation".write(
            to: home.appendingPathComponent(".warp"),
            atomically: true,
            encoding: .utf8)
        var openCount = 0
        var scripts: [String] = []
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: home,
            applicationURL: { _ in URL(fileURLWithPath: "/Applications/Warp.app") },
            identifier: { UUID() },
            executeAppleScript: {
                scripts.append($0)
                return true
            },
            open: { _, _, _ in openCount += 1 },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(.warp, command: "claude")

        #expect(result == .fallback)
        #expect(openCount == 0)
        #expect(scripts.count == 1)
    }

    @Test
    @MainActor
    func `Warp temporary creation failure preserves a preexisting directory`() async throws {
        let home = Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let identifier = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let directoryURL = home.appendingPathComponent(".warp/tab_configs")
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let temporaryURL = directoryURL
            .appendingPathComponent(".codexbar_00000000000000000000000000000001.toml.tmp")
        let unrelatedURL = directoryURL.appendingPathComponent("keep.toml")
        try FileManager.default.createDirectory(at: temporaryURL, withIntermediateDirectories: false)
        try "keep".write(to: unrelatedURL, atomically: true, encoding: .utf8)
        var openCount = 0
        var scripts: [String] = []
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: home,
            applicationURL: { _ in URL(fileURLWithPath: "/Applications/Warp.app") },
            identifier: { identifier },
            executeAppleScript: {
                scripts.append($0)
                return true
            },
            open: { _, _, _ in openCount += 1 },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(.warp, command: "claude")

        #expect(result == .fallback)
        #expect(openCount == 0)
        #expect(scripts.count == 1)
        #expect(FileManager.default.fileExists(atPath: temporaryURL.path))
        #expect(FileManager.default.fileExists(atPath: unrelatedURL.path))
    }

    @Test
    @MainActor
    func `Tern launch opens a tab, runs the command, focuses it, and activates the app`() async {
        let home = Self.temporaryHome()
        let ternURL = URL(fileURLWithPath: "/Applications/Tern.app")
        let recorder = ProcessCallRecorder()
        var openedApplicationURL: URL?
        var openConfiguration: NSWorkspace.OpenConfiguration?
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: home,
            applicationURL: { $0 == TerminalApp.tern.bundleIdentifier ? ternURL : nil },
            identifier: { UUID() },
            executeAppleScript: { _ in
                Issue.record("AppleScript should not run")
                return false
            },
            open: { _, _, _ in Issue.record("open URL should not run") },
            openApplication: { applicationURL, configuration in
                openedApplicationURL = applicationURL
                openConfiguration = configuration
            },
            runProcess: { executableURL, arguments in
                await recorder.record(executableURL: executableURL, arguments: arguments)
                if arguments.first == "new" {
                    return TerminalLauncher.ProcessOutput(
                        terminationStatus: 0,
                        stdout: Data(#"{"session":4,"tab":10,"block":42}"#.utf8))
                }
                return TerminalLauncher.ProcessOutput(terminationStatus: 0, stdout: Data())
            },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(
            .tern,
            command: #"echo "hello""#)

        let calls = await recorder.calls()
        #expect(result == .selected)
        #expect(openedApplicationURL == ternURL)
        #expect(openConfiguration?.activates == true)
        #expect(openConfiguration?.createsNewApplicationInstance == false)
        #expect(openConfiguration?.allowsRunningApplicationSubstitution == false)
        #expect(openConfiguration?.addsToRecentItems == false)
        #expect(calls.map(\.arguments) == [
            ["new", "tab", "--cwd", home.path, "--json"],
            ["run", "42", "--", #"echo "hello""#],
            ["focus", "42"],
        ])
    }

    @Test
    @MainActor
    func `Tern cold launch opens the app before retrying tab creation`() async {
        let home = Self.temporaryHome()
        let ternURL = URL(fileURLWithPath: "/Applications/Tern.app")
        let recorder = ProcessCallRecorder()
        let newTabCounter = Counter()
        let sleepCounter = Counter()
        var openApplicationCount = 0
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: home,
            applicationURL: { $0 == TerminalApp.tern.bundleIdentifier ? ternURL : nil },
            identifier: { UUID() },
            executeAppleScript: { _ in
                Issue.record("AppleScript should not run")
                return false
            },
            open: { _, _, _ in Issue.record("open URL should not run") },
            openApplication: { _, _ in openApplicationCount += 1 },
            runProcess: { executableURL, arguments in
                await recorder.record(executableURL: executableURL, arguments: arguments)
                if arguments.first == "new" {
                    let attempt = await newTabCounter.increment()
                    if attempt < 3 {
                        return TerminalLauncher.ProcessOutput(terminationStatus: 1, stdout: Data())
                    }
                    return TerminalLauncher.ProcessOutput(
                        terminationStatus: 0,
                        stdout: Data(#"{"session":1,"tab":2,"block":99}"#.utf8))
                }
                return TerminalLauncher.ProcessOutput(terminationStatus: 0, stdout: Data())
            },
            sleep: { _ in _ = await sleepCounter.increment() },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(.tern, command: "claude")

        let calls = await recorder.calls()
        #expect(result == .selected)
        #expect(openApplicationCount == 1)
        #expect(await sleepCounter.value() == 2)
        #expect(calls.map(\.arguments) == [
            ["new", "tab", "--cwd", home.path, "--json"],
            ["new", "tab", "--cwd", home.path, "--json"],
            ["new", "tab", "--cwd", home.path, "--json"],
            ["run", "99", "--", "claude"],
            ["focus", "99"],
        ])
    }

    @Test
    @MainActor
    func `missing Tern falls back to Terminal without running a process`() async {
        let recorder = ProcessCallRecorder()
        var scripts: [String] = []
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: Self.temporaryHome(),
            applicationURL: { _ in nil },
            identifier: { UUID() },
            executeAppleScript: {
                scripts.append($0)
                return true
            },
            open: { _, _, _ in Issue.record("open URL should not run") },
            openApplication: { _, _ in Issue.record("openApplication should not run") },
            runProcess: { executableURL, arguments in
                await recorder.record(executableURL: executableURL, arguments: arguments)
                return TerminalLauncher.ProcessOutput(terminationStatus: 0, stdout: Data())
            },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(.tern, command: "claude")

        #expect(result == .fallback)
        #expect(scripts.count == 1)
        #expect(scripts[0].contains(#"tell application "Terminal""#))
        #expect(await recorder.calls().isEmpty)
    }

    @Test
    @MainActor
    func `failed Tern run falls back to Terminal`() async {
        let ternURL = URL(fileURLWithPath: "/Applications/Tern.app")
        var scripts: [String] = []
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: Self.temporaryHome(),
            applicationURL: { $0 == TerminalApp.tern.bundleIdentifier ? ternURL : nil },
            identifier: { UUID() },
            executeAppleScript: {
                scripts.append($0)
                return true
            },
            open: { _, _, _ in Issue.record("open URL should not run") },
            runProcess: { _, arguments in
                if arguments.first == "new" {
                    return TerminalLauncher.ProcessOutput(
                        terminationStatus: 0,
                        stdout: Data(#"{"session":1,"tab":2,"block":42}"#.utf8))
                }
                return TerminalLauncher.ProcessOutput(terminationStatus: 1, stdout: Data())
            },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(.tern, command: "claude")

        #expect(result == .fallback)
        #expect(scripts.count == 1)
        #expect(scripts[0].contains(#"tell application "Terminal""#))
    }

    @Test(arguments: [TerminalApp.iTerm, .rex])
    @MainActor
    func `successful alternate launch does not fall back`(terminal: TerminalApp) async {
        var scripts: [String] = []
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: Self.temporaryHome(),
            applicationURL: { $0 == terminal.bundleIdentifier
                ? URL(fileURLWithPath: "/Applications/\(terminal.label).app") : nil
            },
            identifier: { UUID() },
            executeAppleScript: {
                scripts.append($0)
                return true
            },
            open: { _, _, _ in Issue.record("open should not run") },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(terminal, command: "claude")

        #expect(result == .selected)
        #expect(scripts == [terminal].compactMap { $0.appleScript(command: "claude") })
    }

    @Test
    @MainActor
    func `Terminal failure does not recurse`() async {
        var scriptCount = 0
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: Self.temporaryHome(),
            applicationURL: { _ in nil },
            identifier: { UUID() },
            executeAppleScript: { _ in
                scriptCount += 1
                return false
            },
            open: { _, _, _ in Issue.record("open should not run") },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(.terminal, command: "claude")

        #expect(result == .failed)
        #expect(scriptCount == 1)
    }

    @Test(arguments: [TerminalApp.iTerm, .rex])
    @MainActor
    func `failed alternate and Terminal each launch exactly once`(terminal: TerminalApp) async {
        var scripts: [String] = []
        let dependencies = TerminalLauncher.Dependencies(
            homeDirectory: Self.temporaryHome(),
            applicationURL: { $0 == terminal.bundleIdentifier
                ? URL(fileURLWithPath: "/Applications/\(terminal.label).app") : nil
            },
            identifier: { UUID() },
            executeAppleScript: {
                scripts.append($0)
                return false
            },
            open: { _, _, _ in Issue.record("open should not run") },
            scheduleCleanup: { _, _ in Issue.record("cleanup should not be scheduled") })

        let result = await TerminalLauncher(dependencies: dependencies).launch(terminal, command: "claude")

        #expect(result == .failed)
        #expect(scripts == [terminal, .terminal].compactMap { $0.appleScript(command: "claude") })
    }

    private static func temporaryHome() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("TerminalAppTests-\(UUID().uuidString)", isDirectory: true)
    }
}

@MainActor
private final class UUIDSequence {
    private var values: [UUID]

    init(_ values: [UUID]) {
        self.values = values
    }

    func next() -> UUID {
        self.values.removeFirst()
    }
}

private enum TestLaunchError: Error {
    case failed
}

private actor ProcessCallRecorder {
    struct Call: Equatable, Sendable {
        let executableURL: URL
        let arguments: [String]
    }

    private var recorded: [Call] = []

    func record(executableURL: URL, arguments: [String]) {
        self.recorded.append(Call(executableURL: executableURL, arguments: arguments))
    }

    func calls() -> [Call] {
        self.recorded
    }
}

private actor Counter {
    private var count = 0

    func increment() -> Int {
        self.count += 1
        return self.count
    }

    func value() -> Int {
        self.count
    }
}
