import Foundation

public enum RaycastUsageDataSource: String, CaseIterable, Identifiable, Sendable {
    case auto
    case oauth
    case web

    public var id: String {
        self.rawValue
    }

    public var displayName: String {
        switch self {
        case .auto: "Auto"
        case .oauth: "Raycast account"
        case .web: "Browser cookies"
        }
    }

    public var sourceMode: ProviderSourceMode {
        switch self {
        case .auto: .auto
        case .oauth: .oauth
        case .web: .web
        }
    }

    public init(sourceMode: ProviderSourceMode?) {
        switch sourceMode {
        case .oauth: self = .oauth
        case .web: self = .web
        case .auto, .cli, .api, nil: self = .auto
        }
    }
}
