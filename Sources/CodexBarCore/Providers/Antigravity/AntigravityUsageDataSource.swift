import Foundation

public enum AntigravityUsageDataSource: String, CaseIterable, Identifiable, Sendable {
    case auto
    case oauth
    case cli
    case statusline

    public var id: String {
        self.rawValue
    }

    public var displayName: String {
        switch self {
        case .auto: "Auto"
        case .oauth: "Google OAuth"
        case .cli: "Local API / agy CLI"
        case .statusline: "CLI statusLine (local snapshot)"
        }
    }

    public var sourceLabel: String {
        self.rawValue
    }
}
