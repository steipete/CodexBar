import Foundation

public enum AntigravityUsageDataSource: String, CaseIterable, Identifiable, Sendable {
    case auto
    case statusline

    public var id: String {
        self.rawValue
    }

    public var displayName: String {
        switch self {
        case .auto: "Auto"
        case .statusline: "CLI statusLine (local snapshot)"
        }
    }

    public var sourceLabel: String {
        self.rawValue
    }
}
