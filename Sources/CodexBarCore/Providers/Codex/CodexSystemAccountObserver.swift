import Foundation

public struct ObservedSystemCodexAccount: Equatable, Sendable {
    public let email: String
    public let workspaceLabel: String?
    public let workspaceAccountID: String?
    public let authFingerprint: String?
    public let codexHomePath: String
    public let observedAt: Date
    public let identity: CodexIdentity

    public init(
        email: String,
        workspaceLabel: String? = nil,
        workspaceAccountID: String? = nil,
        authFingerprint: String? = nil,
        codexHomePath: String,
        observedAt: Date,
        identity: CodexIdentity = .unresolved)
    {
        self.email = email
        self.workspaceLabel = workspaceLabel
        self.workspaceAccountID = workspaceAccountID
        self.authFingerprint = CodexAuthFingerprint.normalize(authFingerprint)
        self.codexHomePath = codexHomePath
        self.observedAt = observedAt
        self.identity = identity
    }
}

public protocol CodexSystemAccountObserving: Sendable {
    func loadSystemAccount(environment: [String: String]) throws -> ObservedSystemCodexAccount?
}

public struct DefaultCodexSystemAccountObserver: CodexSystemAccountObserving {
    private let workspaceCache: CodexOpenAIWorkspaceIdentityCache

    public init(workspaceCache: CodexOpenAIWorkspaceIdentityCache = CodexOpenAIWorkspaceIdentityCache()) {
        self.workspaceCache = workspaceCache
    }

    public func loadSystemAccount(environment: [String: String]) throws -> ObservedSystemCodexAccount? {
        ObservedSystemCodexAccount.load(
            environment: environment,
            homePath: CodexHomeScope.ambientHomeURL(env: environment).path,
            workspaceCache: self.workspaceCache)
    }
}

extension ObservedSystemCodexAccount {
    static func load(
        environment: [String: String],
        homePath: String,
        workspaceCache: CodexOpenAIWorkspaceIdentityCache?) -> Self?
    {
        let account = UsageFetcher(environment: environment).loadAuthBackedCodexAccount()
        guard let email = CodexIdentityResolver.normalizeEmail(account.email) else { return nil }

        let providerAccountID: String? = switch account.identity {
        case let .providerAccount(id):
            ManagedCodexAccount.normalizeProviderAccountID(id)
        case .emailOnly, .unresolved:
            nil
        }

        return ObservedSystemCodexAccount(
            email: email,
            workspaceLabel: workspaceCache?.workspaceLabel(for: providerAccountID),
            workspaceAccountID: providerAccountID,
            authFingerprint: CodexAuthFingerprint.fingerprint(homePath: homePath),
            codexHomePath: homePath,
            observedAt: Date(),
            identity: account.identity)
    }
}
