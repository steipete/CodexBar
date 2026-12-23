import Foundation

public enum CodexActiveSource: Codable, Equatable, Sendable {
    case liveSystem
    case managedAccount(id: UUID)
    case profileHome(path: String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case accountID
        case homePath
    }

    private enum Kind: String, Codable {
        case liveSystem
        case managedAccount
        case profileHome
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        if kind == .managedAccount {
            self = try .managedAccount(id: container.decode(UUID.self, forKey: .accountID))
            return
        }
        // Profile selections are written as liveSystem plus a path; see encode(to:).
        let path = kind == .profileHome
            ? try container.decode(String.self, forKey: .homePath)
            : try container.decodeIfPresent(String.self, forKey: .homePath) ?? ""
        self = path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .liveSystem : .profileHome(path: path)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .liveSystem:
            try container.encode(Kind.liveSystem, forKey: .kind)
        case let .managedAccount(id):
            try container.encode(Kind.managedAccount, forKey: .kind)
            try container.encode(id, forKey: .accountID)
        case let .profileHome(path):
            // Released builds only understand liveSystem/managedAccount. Keep the envelope
            // downgrade-readable while newer builds recover the profile selection from homePath.
            try container.encode(Kind.liveSystem, forKey: .kind)
            try container.encode(path, forKey: .homePath)
        }
    }
}
