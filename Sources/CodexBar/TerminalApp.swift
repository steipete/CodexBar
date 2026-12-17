import AppKit
import CodexBarCore
import Foundation

enum TerminalApp: String, CaseIterable, Identifiable {
    static let pickerIconSize = NSSize(width: 16, height: 16)

    case terminal
    case iTerm
    case ghostty
    case rex
    case tern
    /// Provider-specific by design: "warp" is a terminal app here, not the Warp usage provider.
    case warp

    var id: String {
        self.rawValue
    }

    var label: String {
        switch self {
        case .terminal: "Terminal"
        case .iTerm: "iTerm"
        case .ghostty: "Ghostty"
        case .rex: "Rex"
        case .tern: "Tern"
        case .warp: "Warp"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .terminal: "com.apple.Terminal"
        case .iTerm: "com.googlecode.iterm2"
        case .ghostty: "com.mitchellh.ghostty"
        case .rex: "com.superlogical.rex"
        case .tern: "so.stencil.tern"
        case .warp: "dev.warp.Warp-Stable"
        }
    }

    func isInstalled(applicationURL: (String) -> URL?) -> Bool {
        self == .terminal || applicationURL(self.bundleIdentifier) != nil
    }

    var appIcon: NSImage? {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: self.bundleIdentifier) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: appURL.path)
    }

    var pickerIcon: NSImage? {
        self.appIcon.map(Self.pickerIcon(from:))
    }

    static func pickerIcon(from icon: NSImage) -> NSImage {
        let sourceSize = icon.size
        let targetSize = self.pickerIconSize

        guard sourceSize.width.isFinite, sourceSize.width > 0,
              sourceSize.height.isFinite, sourceSize.height > 0
        else {
            let empty = NSImage(size: targetSize)
            empty.isTemplate = icon.isTemplate
            return empty
        }

        // MenuPickerStyle sizes selected images from their intrinsic NSImage dimensions.
        let resized = NSImage(size: targetSize, flipped: false) { _ in
            let scale = min(targetSize.width / sourceSize.width, targetSize.height / sourceSize.height)
            let scaledSize = NSSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
            let drawingRect = NSRect(
                x: (targetSize.width - scaledSize.width) / 2,
                y: (targetSize.height - scaledSize.height) / 2,
                width: scaledSize.width,
                height: scaledSize.height)
            NSGraphicsContext.current?.imageInterpolation = .high
            icon.draw(
                in: drawingRect,
                from: NSRect(origin: .zero, size: sourceSize),
                operation: .copy,
                fraction: 1)
            return true
        }
        resized.isTemplate = icon.isTemplate
        return resized
    }

    static func pickerOptions(selected: Self) -> [Self] {
        self.pickerOptions(selected: selected) { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    }

    static func pickerOptions(selected: Self, applicationURL: (String) -> URL?) -> [Self] {
        self.allCases.filter { $0 == selected || $0.isInstalled(applicationURL: applicationURL) }
    }

    func appleScript(command: String) -> String? {
        let escaped = Self.escapeForAppleScript(command)
        return switch self {
        case .terminal:
            """
            tell application "Terminal"
                activate
                do script "\(escaped)"
            end tell
            """
        case .iTerm:
            """
            tell application "iTerm"
                activate
                set newWindow to (create window with default profile)
                tell current session of newWindow
                    write text "\(escaped)"
                end tell
            end tell
            """
        case .ghostty:
            // Requires Ghostty 1.3.0+ (first release with AppleScript support). `initial input`
            // runs the command in the user's shell and keeps the window open afterward, matching
            // the Terminal and iTerm behavior; older Ghostty fails here and falls back to Terminal.
            """
            tell application "Ghostty"
                activate
                new window with configuration {initial input:"\(escaped)" & linefeed}
            end tell
            """
        case .rex:
            // Rex creates the session on this Mac when no host is specified.
            """
            tell application id "\(self.bundleIdentifier)"
                new session running "\(escaped)"
            end tell
            """
        // Tern exposes a bundled CLI instead of AppleScript.
        case .tern:
            nil
        // Provider-specific by design: Warp's terminal app uses its URI scheme instead of AppleScript.
        case .warp:
            nil
        }
    }

    static func escapeForAppleScript(_ command: String) -> String {
        command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func warpTabConfig(name: String, command: String, directory: String) -> String {
        WarpTerminalConfig.marker + """
        name = "\(self.escapeForTOML(name))"

        [[panes]]
        id = "main"
        type = "terminal"
        directory = "\(self.escapeForTOML(directory))"
        commands = ["\(self.escapeForTOML(command))"]
        """
    }

    static func escapeForTOML(_ value: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(value.utf8.count)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x08: escaped += "\\b"
            case 0x09: escaped += "\\t"
            case 0x0A: escaped += "\\n"
            case 0x0C: escaped += "\\f"
            case 0x0D: escaped += "\\r"
            case 0x22: escaped += "\\\""
            case 0x5C: escaped += "\\\\"
            case 0x00...0x1F, 0x7F:
                escaped += String(format: "\\u%04X", scalar.value)
            default:
                escaped.append(contentsOf: String(scalar))
            }
        }
        return escaped
    }
}

@MainActor
struct TerminalLauncher {
    enum Result: Equatable {
        case selected
        case fallback
        case failed
    }

    struct ProcessOutput: Equatable, Sendable {
        let terminationStatus: Int32
        let stdout: Data
    }

    struct Dependencies {
        typealias ApplicationResolver = @MainActor (String) -> URL?
        typealias IdentifierGenerator = @MainActor () -> UUID
        typealias AppleScriptExecutor = @MainActor (String) -> Bool
        typealias URLOpener = @MainActor ([URL], URL, NSWorkspace.OpenConfiguration) async throws -> Void
        typealias ApplicationOpener = @MainActor (URL, NSWorkspace.OpenConfiguration) async throws -> Void
        typealias ProcessRunner = @Sendable (URL, [String]) async -> ProcessOutput
        typealias Sleeper = @Sendable (Duration) async -> Void
        typealias CleanupAction = @MainActor () -> Void
        typealias CleanupScheduler = @MainActor (Duration, @escaping CleanupAction) -> Void

        let homeDirectory: URL
        let applicationURL: ApplicationResolver
        let identifier: IdentifierGenerator
        let executeAppleScript: AppleScriptExecutor
        let open: URLOpener
        let openApplication: ApplicationOpener
        let runProcess: ProcessRunner
        let sleep: Sleeper
        let scheduleCleanup: CleanupScheduler

        init(
            homeDirectory: URL,
            applicationURL: @escaping ApplicationResolver,
            identifier: @escaping IdentifierGenerator,
            executeAppleScript: @escaping AppleScriptExecutor,
            open: @escaping URLOpener,
            openApplication: @escaping ApplicationOpener = { _, _ in },
            runProcess: @escaping ProcessRunner = { _, _ in
                ProcessOutput(terminationStatus: 1, stdout: Data())
            },
            sleep: @escaping Sleeper = { _ in },
            scheduleCleanup: @escaping CleanupScheduler)
        {
            self.homeDirectory = homeDirectory
            self.applicationURL = applicationURL
            self.identifier = identifier
            self.executeAppleScript = executeAppleScript
            self.open = open
            self.openApplication = openApplication
            self.runProcess = runProcess
            self.sleep = sleep
            self.scheduleCleanup = scheduleCleanup
        }

        static var live: Self {
            Self(
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
                applicationURL: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
                identifier: UUID.init,
                executeAppleScript: TerminalLauncher.executeAppleScript,
                open: { urls, applicationURL, configuration in
                    _ = try await NSWorkspace.shared.open(
                        urls,
                        withApplicationAt: applicationURL,
                        configuration: configuration)
                },
                openApplication: { applicationURL, configuration in
                    _ = try await NSWorkspace.shared.openApplication(
                        at: applicationURL,
                        configuration: configuration)
                },
                runProcess: TerminalLauncher.runProcess,
                sleep: { duration in
                    try? await Task.sleep(for: duration)
                },
                scheduleCleanup: { delay, action in
                    Task { @MainActor in
                        try? await Task.sleep(for: delay)
                        action()
                    }
                })
        }
    }

    private let dependencies: Dependencies

    init(dependencies: Dependencies = .live) {
        self.dependencies = dependencies
    }

    func launch(_ selected: TerminalApp, command: String) async -> Result {
        if await self.launchOnce(selected, command: command) {
            return .selected
        }
        guard selected != .terminal else { return .failed }
        return await self.launchOnce(.terminal, command: command) ? .fallback : .failed
    }

    func cleanUpAbandonedConfigs(now: Date = Date(), includeRecent: Bool = true) {
        let directory = self.dependencies.homeDirectory.appendingPathComponent(".warp/tab_configs")
        for candidate in WarpTerminalConfig.candidates(in: directory) {
            let remaining = WarpTerminalConfig.lifetime - max(0, now.timeIntervalSince(candidate.modifiedAt))
            if remaining <= 0 {
                WarpTerminalConfig.remove(candidate)
            } else if includeRecent {
                // A quick restart must still give the receiving app time to read a fresh config.
                self.dependencies.scheduleCleanup(.seconds(remaining)) {
                    WarpTerminalConfig.remove(candidate)
                }
            }
        }
    }

    private func launchOnce(_ terminal: TerminalApp, command: String) async -> Bool {
        if terminal == .tern {
            guard let applicationURL = self.dependencies.applicationURL(terminal.bundleIdentifier) else {
                return false
            }
            return await self.launchTern(command: command, applicationURL: applicationURL)
        }

        // Provider-specific by design: Warp terminal launches require app-targeted URI routing.
        if terminal == .warp {
            self.cleanUpAbandonedConfigs(includeRecent: false)
            guard let applicationURL = dependencies.applicationURL(terminal.bundleIdentifier) else {
                return false
            }
            return await self.launchWarp(command: command, applicationURL: applicationURL)
        }

        guard terminal == .terminal || self.dependencies.applicationURL(terminal.bundleIdentifier) != nil,
              let source = terminal.appleScript(command: command)
        else { return false }
        return self.dependencies.executeAppleScript(source)
    }

    private func launchTern(command: String, applicationURL: URL) async -> Bool {
        let terminal = TerminalApp.tern
        let executableURL = Bundle(url: applicationURL)?.executableURL
            ?? applicationURL.appendingPathComponent("Contents/MacOS/tern")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false

        var didLaunchApplication = false
        var blockID = await self.createTernTab(executableURL: executableURL)

        if blockID == nil {
            do {
                try await self.dependencies.openApplication(applicationURL, configuration)
                didLaunchApplication = true
            } catch {
                Self.logLaunchError(error, terminal: terminal)
                return false
            }

            for _ in 0..<Self.ternStartupAttempts {
                await self.dependencies.sleep(Self.ternStartupPollInterval)
                if let createdBlockID = await self.createTernTab(executableURL: executableURL) {
                    blockID = createdBlockID
                    break
                }
            }
        }

        guard let blockID else {
            CodexBarLog.logger(LogCategories.terminal).error(
                "Failed to open Tern tab",
                metadata: ["terminal": terminal.rawValue])
            return false
        }

        let runResult = await self.dependencies.runProcess(
            executableURL,
            ["run", String(blockID), "--", command])
        guard runResult.terminationStatus == 0 else {
            CodexBarLog.logger(LogCategories.terminal).error(
                "Failed to run command in Tern",
                metadata: [
                    "terminal": terminal.rawValue,
                    "status": "\(runResult.terminationStatus)",
                ])
            return false
        }

        _ = await self.dependencies.runProcess(executableURL, ["focus", String(blockID)])
        if !didLaunchApplication {
            do {
                try await self.dependencies.openApplication(applicationURL, configuration)
            } catch {
                Self.logLaunchError(error, terminal: terminal)
            }
        }
        return true
    }

    private func createTernTab(executableURL: URL) async -> UInt64? {
        let output = await self.dependencies.runProcess(
            executableURL,
            ["new", "tab", "--cwd", self.dependencies.homeDirectory.path, "--json"])
        guard output.terminationStatus == 0 else { return nil }
        return try? JSONDecoder().decode(TernNewTabResponse.self, from: output.stdout).block
    }

    private static let ternStartupAttempts = 15
    private static let ternStartupPollInterval: Duration = .milliseconds(200)

    private struct TernNewTabResponse: Decodable {
        let block: UInt64
    }

    private nonisolated static func runProcess(_ executableURL: URL, arguments: [String]) async -> ProcessOutput {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments

            let stdoutPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                return ProcessOutput(terminationStatus: -1, stdout: Data())
            }

            let stdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return ProcessOutput(
                terminationStatus: process.terminationStatus,
                stdout: stdout)
        }.value
    }

    private func launchWarp(command: String, applicationURL: URL) async -> Bool {
        // Provider-specific by design: this method owns Warp's external tab-config contract.
        let terminal = TerminalApp.warp
        let identifier = self.dependencies.identifier().uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        let stem = "codexbar_\(identifier)"
        let directoryURL = self.dependencies.homeDirectory.appendingPathComponent(
            ".warp/tab_configs",
            isDirectory: true)
        let configURL = directoryURL.appendingPathComponent("\(stem).toml")
        guard let launchURL = URL(string: "warp://tab_config/\(stem)") else { return false }

        let temporaryURL = directoryURL.appendingPathComponent(".\(stem).toml.tmp")
        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)])
            let config = TerminalApp.warpTabConfig(
                name: stem,
                command: command,
                directory: self.dependencies.homeDirectory.path)
            try WarpTerminalConfig.write(Data(config.utf8), temporaryURL: temporaryURL, configURL: configURL)
        } catch {
            Self.logLaunchError(error, terminal: terminal)
            return false
        }

        guard let candidate = WarpTerminalConfig.candidate(at: configURL) else { return false }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false

        do {
            try await self.dependencies.open([launchURL], applicationURL, configuration)
            self.dependencies.scheduleCleanup(.seconds(WarpTerminalConfig.lifetime)) {
                WarpTerminalConfig.remove(candidate)
            }
            return true
        } catch {
            WarpTerminalConfig.remove(candidate)
            Self.logLaunchError(error, terminal: terminal)
            return false
        }
    }

    private static func executeAppleScript(_ source: String) -> Bool {
        guard let appleScript = NSAppleScript(source: source) else {
            CodexBarLog.logger(LogCategories.terminal).error("Failed to compile AppleScript")
            return false
        }
        var error: NSDictionary?
        appleScript.executeAndReturnError(&error)
        if let error {
            CodexBarLog.logger(LogCategories.terminal).error(
                "Failed to execute AppleScript",
                metadata: ["error": String(describing: error)])
            return false
        }
        return true
    }

    private static func logLaunchError(_ error: Error, terminal: TerminalApp) {
        CodexBarLog.logger(LogCategories.terminal).error(
            "Failed to launch terminal",
            metadata: [
                "terminal": terminal.rawValue,
                "error": String(describing: error),
            ])
    }
}
