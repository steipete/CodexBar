import Foundation

public enum MiniMaxAuthMode: Sendable {
    case apiToken
    case cookie
    case none

    public static func resolve(apiToken: String?, cookieHeader: String?) -> MiniMaxAuthMode {
        switch MiniMaxAPISettingsReader.apiKeyKind(token: apiToken) {
        case .codingPlan, .unknown: .apiToken
        case .standard, nil: SettingsValue.cleaned(cookieHeader) == nil ? .none : .cookie
        }
    }

    public var usesAPIToken: Bool {
        self == .apiToken
    }

    public var usesCookie: Bool {
        self == .cookie
    }

    public var allowsCookies: Bool {
        self != .apiToken
    }

    public var description: String {
        switch self {
        case .apiToken: "apiToken"
        case .cookie: "cookie"
        case .none: "none"
        }
    }
}
