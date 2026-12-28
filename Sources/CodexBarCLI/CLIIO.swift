#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

final class CLIStderrBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    var contents: String {
        self.lock.withLock { self.text }
    }

    func append(_ string: String) {
        self.lock.withLock { self.text += string }
    }
}

extension CodexBarCLI {
    @TaskLocal static var stderrBuffer: CLIStderrBuffer?

    static func writeStderr(_ string: String) {
        if let buffer = stderrBuffer {
            buffer.append(string)
            return
        }
        guard let data = string.data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
    }

    static func printVersion() -> Never {
        if let version = currentVersion() {
            print("CodexBar \(version)")
        } else {
            print("CodexBar")
        }
        Self.platformExit(0)
    }

    static func printHelp(for command: String?) -> Never {
        let version = self.currentVersion() ?? "unknown"
        switch command {
        case "antigravity-statusline":
            print("Usage: codexbar antigravity-statusline < status-line.json")
            print("Read an official agy statusLine event from stdin and save its quota locally.")
        case "cards":
            print(Self.cardsHelp(version: version))
        case "usage":
            print(Self.usageHelp(version: version))
        case "codex-accounts":
            print(Self.codexAccountsHelp(version: version))
        case "cost":
            print(Self.costHelp(version: version))
        case "sessions", "focus":
            print(Self.sessionsHelp(version: version))
        case "dashboard":
            print(Self.dashboardHelp(version: version))
        case "snapshot":
            print(Self.snapshotHelp(version: version))
        case "serve":
            print(Self.serveHelp(version: version))
        case "config", "validate", "dump":
            print(Self.configHelp(version: version))
        case "hooks":
            print(Self.hooksHelp(version: version))
        case "cache", "clear":
            print(Self.cacheHelp(version: version))
        case "cookie", "refresh":
            print(Self.cookieHelp(version: version))
        case "diagnose":
            print(Self.diagnoseHelp(version: version))
        case "guard":
            print(Self.guardHelp(version: version))
        case "plugin":
            print(Self.pluginSecretHelp(version: version))
        case "plugins":
            print(Self.pluginsHelp(version: version))
        default:
            print(Self.rootHelp(version: version))
        }
        Self.platformExit(0)
    }

    static func currentVersion(
        bundle: Bundle = .main,
        executablePath: String? = nil) -> String?
    {
        let executablePath = executablePath ?? Self.runningExecutablePath(bundle: bundle)
        if let version = self.currentVersion(bundleVersion: nil, executablePath: executablePath) {
            return version
        }
        return self.currentVersion(
            bundleVersion: bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
            executablePath: nil)
    }

    static func runningExecutablePath(bundle: Bundle = .main) -> String? {
        // Bundle.executableURL keeps this seam deterministic for app bundles and tests; the
        // platform-specific fallbacks cover direct standalone launches without a usable bundle.
        if let path = bundle.executableURL?.path, !path.isEmpty {
            return path
        }

        #if canImport(Darwin)
        return self.processExecutablePath()
        #elseif os(Linux)
        let path = "/proc/self/exe"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        #else
        return nil
        #endif
    }

    #if canImport(Darwin)
    /// The file this process was started from, never the main executable of a surrounding app bundle.
    static func processExecutablePath() -> String? {
        var size: UInt32 = 0
        guard _NSGetExecutablePath(nil, &size) != 0 else { return nil }
        var buffer = [Int8](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let bytes = buffer.map { UInt8(bitPattern: $0) }
        return String(decodingCString: bytes, as: UTF8.self)
    }
    #endif

    static func currentVersion(bundleVersion: String?, executablePath: String?) -> String? {
        if let executablePath, !executablePath.isEmpty {
            let executableURL = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
            if let version = Self.adjacentVersionFileVersion(for: executableURL) {
                return version
            }
            if let version = Self.containingAppVersion(for: executableURL) {
                return version
            }
        }
        return Self.normalizedBundleVersion(bundleVersion)
    }

    static func containingAppVersion(for executableURL: URL) -> String? {
        var currentURL = executableURL
        let fileManager = FileManager.default

        while let ancestorURL = Self.nextAncestor(from: currentURL) {
            currentURL = ancestorURL
            if currentURL.pathExtension == "app" {
                let infoURL = currentURL
                    .appendingPathComponent("Contents")
                    .appendingPathComponent("Info.plist")
                guard let data = fileManager.contents(atPath: infoURL.path),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                else { return nil }
                return Self.normalizedBundleVersion(plist["CFBundleShortVersionString"] as? String)
            }
        }

        return nil
    }

    static func nextAncestor(
        from url: URL,
        parentProvider: (URL) -> URL = { $0.deletingLastPathComponent() }) -> URL?
    {
        let parent = parentProvider(url)
        return parent.pathComponents.count < url.pathComponents.count ? parent : nil
    }

    static func adjacentVersionFileVersion(for executableURL: URL) -> String? {
        let versionURL = executableURL
            .deletingLastPathComponent()
            .appendingPathComponent("VERSION")
        guard let raw = try? String(contentsOf: versionURL, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("v"), trimmed.dropFirst().first?.isNumber == true {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    static func normalizedBundleVersion(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "CodexBar"
        else { return nil }
        return trimmed
    }

    static func platformExit(_ code: Int32) -> Never {
        #if canImport(Darwin)
        Darwin.exit(code)
        #elseif canImport(Glibc)
        Glibc.exit(code)
        #elseif canImport(Musl)
        Musl.exit(code)
        #endif
    }
}
