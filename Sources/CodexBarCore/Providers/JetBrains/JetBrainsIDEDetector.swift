import Foundation

public struct JetBrainsIDEInfo: Sendable, Equatable, Hashable {
    public let name: String
    public let version: String
    public let basePath: String
    public let quotaFilePath: String

    public init(name: String, version: String, basePath: String, quotaFilePath: String) {
        self.name = name
        self.version = version
        self.basePath = basePath
        self.quotaFilePath = quotaFilePath
    }

    public var displayName: String {
        "\(self.name) \(self.version)"
    }
}

public enum JetBrainsIDEDetector {
    private static let idePatterns: [(prefix: String, displayName: String)] = [
        ("IntelliJIdea", "IntelliJ IDEA"),
        ("PyCharm", "PyCharm"),
        ("WebStorm", "WebStorm"),
        ("GoLand", "GoLand"),
        ("CLion", "CLion"),
        ("DataGrip", "DataGrip"),
        ("RubyMine", "RubyMine"),
        ("Rider", "Rider"),
        ("PhpStorm", "PhpStorm"),
        ("AppCode", "AppCode"),
        ("Fleet", "Fleet"),
        ("AndroidStudio", "Android Studio"),
        ("RustRover", "RustRover"),
        ("Aqua", "Aqua"),
        ("DataSpell", "DataSpell"),
    ]

    private static let quotaFileName = "AIAssistantQuotaManager2.xml"

    public static func detectInstalledIDEs(includeMissingQuota: Bool = false) -> [JetBrainsIDEInfo] {
        var detectedIDEs: [JetBrainsIDEInfo] = []

        let fileManager = FileManager.default
        for basePath in self.jetBrainsConfigBasePaths() {
            guard fileManager.fileExists(atPath: basePath),
                  let contents = try? fileManager.contentsOfDirectory(atPath: basePath) else { continue }

            for dirname in contents {
                guard let ideInfo = parseIDEDirectory(dirname: dirname, basePath: basePath) else { continue }
                if includeMissingQuota || fileManager.fileExists(atPath: ideInfo.quotaFilePath) {
                    detectedIDEs.append(ideInfo)
                }
            }
        }

        return detectedIDEs.sorted { lhs, rhs in
            if lhs.name == rhs.name {
                return self.compareVersions(lhs.version, rhs.version) > 0
            }
            return lhs.name < rhs.name
        }
    }

    public static func detectLatestIDE() -> JetBrainsIDEInfo? {
        self.latestIDE(in: self.detectInstalledIDEs())
    }

    static func latestIDE(in ides: [JetBrainsIDEInfo]) -> JetBrainsIDEInfo? {
        ides.compactMap { ide in self.quotaModificationDate(at: ide.quotaFilePath).map { (ide: ide, date: $0) } }
            .max { $0.date < $1.date }?.ide ?? ides.first
    }

    static func quotaModificationDate(at path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    private static func jetBrainsConfigBasePaths() -> [String] {
        let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
        #if os(macOS)
        return [
            "\(homeDir)/Library/Application Support/JetBrains",
            "\(homeDir)/Library/Application Support/Google",
        ]
        #else
        return [
            "\(homeDir)/.config/JetBrains",
            "\(homeDir)/.local/share/JetBrains",
            "\(homeDir)/.config/Google",
        ]
        #endif
    }

    static func parseIDEDirectory(dirname: String, basePath: String) -> JetBrainsIDEInfo? {
        let dirnameLower = dirname.lowercased()
        guard let match = self.idePatterns.first(where: { dirnameLower.hasPrefix($0.prefix.lowercased()) }) else {
            return nil
        }
        let version = String(dirname.dropFirst(match.prefix.count))
        let idePath = "\(basePath)/\(dirname)"
        return JetBrainsIDEInfo(
            name: match.displayName,
            version: version.isEmpty ? "Unknown" : version,
            basePath: idePath,
            quotaFilePath: self.quotaFilePath(for: idePath))
    }

    public static func quotaFilePath(for ideBasePath: String) -> String {
        "\(ideBasePath)/options/\(self.quotaFileName)"
    }

    private static func compareVersions(_ v1: String, _ v2: String) -> Int {
        let parts1 = v1.split(separator: ".").compactMap { Int($0) }
        let parts2 = v2.split(separator: ".").compactMap { Int($0) }

        let maxLen = max(parts1.count, parts2.count)
        for i in 0..<maxLen {
            let p1 = i < parts1.count ? parts1[i] : 0
            let p2 = i < parts2.count ? parts2[i] : 0
            if p1 != p2 {
                return p1 - p2
            }
        }
        return 0
    }
}
