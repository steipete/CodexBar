import Foundation

public enum AntigravityUsageDataSource: String, CaseIterable, Identifiable, Sendable {
    case auto
    case oauth
    case cli
    case officialCLI = "official-cli"

    public var id: String {
        self.rawValue
    }

    public var displayName: String {
        switch self {
        case .auto: "Auto"
        case .oauth: "Google OAuth"
        case .cli: "Local API / agy CLI"
        case .officialCLI: "Official agy CLI"
        }
    }

    public var sourceLabel: String {
        self.rawValue
    }

    public var sourceMode: ProviderSourceMode {
        switch self {
        case .auto: .auto
        case .oauth: .oauth
        case .cli, .officialCLI: .cli
        }
    }
}
