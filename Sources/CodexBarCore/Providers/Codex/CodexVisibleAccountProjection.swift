#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

public struct CodexVisibleAccount: Equatable, Identifiable, Sendable {
    public let id: String
    public let email: String
    public private(set) var customName: String?
    public let workspaceLabel: String?
    public private(set) var displayDiscriminator: String?
    public let workspaceAccountID: String?
    public let authFingerprint: String?
    public let storedAccountID: UUID?
    public let selectionSource: CodexActiveSource
    public let isActive: Bool
    public let isLive: Bool
    public let canReauthenticate: Bool
    public let canRemove: Bool

    public init(
        id: String,
        email: String,
        workspaceLabel: String? = nil,
        workspaceAccountID: String? = nil,
        authFingerprint: String? = nil,
        storedAccountID: UUID?,
        selectionSource: CodexActiveSource,
        isActive: Bool,
        isLive: Bool,
        canReauthenticate: Bool,
        canRemove: Bool)
    {
        self.id = id
        self.email = email
        self.workspaceLabel = ManagedCodexAccount.normalizeWorkspaceLabel(workspaceLabel)
        self.workspaceAccountID = workspaceAccountID
        self.authFingerprint = CodexAuthFingerprint.normalize(authFingerprint)
        self.storedAccountID = storedAccountID
        self.selectionSource = selectionSource
        self.isActive = isActive
        self.isLive = isLive
        self.canReauthenticate = canReauthenticate
        self.canRemove = canRemove
    }

    public var displayName: String {
        if let customName { return self.disambiguatedCustomName(customName) }
        guard let label = self.disambiguatedWorkspaceLabel ?? self.workspaceLabel else { return self.email }
        return "\(self.email) — \(label)"
    }

    public var menuDisplayName: String {
        if let customName { return self.disambiguatedCustomName(customName) }
        guard let menuWorkspaceLabel else { return self.email }
        return "\(self.email) — \(menuWorkspaceLabel)"
    }

    /// A presentation preference follows the login and workspace, never the active source or auth token.
    public var customNameKey: String {
        guard let workspace = ManagedCodexAccount.normalizeWorkspaceAccountID(self.workspaceAccountID) else {
            return self.customNameRecoveryKey
        }
        return self.customNameHash(scope: workspace)
    }

    /// Missing-auth accounts can be named before their workspace is known. Recover that name only
    /// for the same saved account or profile, never for another workspace sharing its email.
    public var customNameRecoveryKey: String {
        let source = if let storedAccountID {
            "stored:\(storedAccountID.uuidString.lowercased())"
        } else {
            switch self.selectionSource {
            case let .managedAccount(id): "stored:\(id.uuidString.lowercased())"
            case let .profileHome(path): "profile:\(CodexHomeScope.normalizedHomePath(path) ?? path)"
            case .liveSystem: "system"
            }
        }
        return self.customNameHash(scope: "unresolved:\(source)")
    }

    private func customNameHash(scope: String) -> String {
        let email = self.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return SHA256.hash(data: Data("\(email)\0\(scope)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public func withCustomName(_ name: String?) -> Self {
        var result = self
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        result.customName = trimmed.flatMap { $0.isEmpty ? nil : $0 }
        return result
    }

    private func disambiguatedCustomName(_ name: String) -> String {
        guard let displayDiscriminator else { return name }
        return "\(name) · \(displayDiscriminator)"
    }

    public var menuWorkspaceLabel: String? {
        if let disambiguatedWorkspaceLabel {
            return disambiguatedWorkspaceLabel
        }
        guard let workspaceLabel, workspaceLabel.compare("Personal", options: [.caseInsensitive]) != .orderedSame else {
            return nil
        }
        return workspaceLabel
    }

    private var disambiguatedWorkspaceLabel: String? {
        guard let displayDiscriminator else { return nil }
        return "\(self.workspaceLabel ?? "Workspace") · \(displayDiscriminator)"
    }

    static func disambiguating(_ accounts: [Self]) -> [Self] {
        let unlabeled = accounts.map { account in
            var result = account
            result.displayDiscriminator = nil
            return result
        }
        let groups = Dictionary(grouping: unlabeled, by: { $0.menuDisplayName.lowercased() })
        return unlabeled.map { account in
            var result = account
            let group = groups[account.menuDisplayName.lowercased()] ?? []
            guard group.count > 1 else { return result }
            // Workspace identity survives active-account changes and promotion to the system account.
            // Hash it rather than exposing any part of the provider ID or a profile's filesystem path.
            var identity = account.displayIdentity
            if group.count(where: { $0.displayIdentity == identity }) > 1 {
                identity += "\0\(account.displaySourceIdentity)"
            }
            result.displayDiscriminator = SHA256.hash(data: Data(identity.utf8))
                .prefix(4).map { String(format: "%02x", $0) }.joined()
            return result
        }
    }

    private var displayIdentity: String {
        ManagedCodexAccount.normalizeWorkspaceAccountID(self.workspaceAccountID)
            ?? self.storedAccountID?.uuidString.lowercased() ?? self.id
    }

    private var displaySourceIdentity: String {
        // Profile homes remain separate even when they contain the same workspace credentials.
        if case let .profileHome(path) = self.selectionSource {
            return "profile:\(CodexHomeScope.normalizedHomePath(path) ?? path)"
        }
        return self.storedAccountID.map { "stored:\($0.uuidString.lowercased())" } ?? "system"
    }

    public var authenticationHealthLabel: String? {
        guard !self.isLive, self.storedAccountID != nil, self.authFingerprint == nil else { return nil }
        return "Missing auth"
    }
}

public struct CodexVisibleAccountProjection: Equatable, Sendable {
    public let visibleAccounts: [CodexVisibleAccount]
    public let activeVisibleAccountID: String?
    public let liveVisibleAccountID: String?
    public let hasUnreadableAddedAccountStore: Bool

    public init(
        visibleAccounts: [CodexVisibleAccount],
        activeVisibleAccountID: String?,
        liveVisibleAccountID: String?,
        hasUnreadableAddedAccountStore: Bool)
    {
        self.visibleAccounts = CodexVisibleAccount.disambiguating(visibleAccounts)
        self.activeVisibleAccountID = activeVisibleAccountID
        self.liveVisibleAccountID = liveVisibleAccountID
        self.hasUnreadableAddedAccountStore = hasUnreadableAddedAccountStore
    }

    public func applyingCustomNames(_ names: [String: String]) -> Self {
        Self(
            visibleAccounts: self.visibleAccounts.map {
                $0.withCustomName(names[$0.customNameKey] ?? names[$0.customNameRecoveryKey])
            },
            activeVisibleAccountID: self.activeVisibleAccountID,
            liveVisibleAccountID: self.liveVisibleAccountID,
            hasUnreadableAddedAccountStore: self.hasUnreadableAddedAccountStore)
    }

    public func source(forVisibleAccountID id: String) -> CodexActiveSource? {
        self.visibleAccounts.first { $0.id == id }?.selectionSource
    }
}

extension DefaultCodexAccountReconciler {
    public func loadVisibleAccounts() -> CodexVisibleAccountProjection {
        CodexVisibleAccountProjection.make(from: self.loadSnapshot())
    }
}

extension CodexVisibleAccountProjection {
    public static func make(from snapshot: CodexAccountReconciliationSnapshot) -> CodexVisibleAccountProjection {
        let resolvedActiveSource = CodexActiveSourceResolver.resolve(from: snapshot).resolvedSource
        var drafts: [VisibleAccountDraft] = []

        for storedAccount in snapshot.storedAccounts {
            let normalizedEmail = snapshot.runtimeEmail(for: storedAccount)
            let remoteIdentity = snapshot.managedRemoteIdentity(for: storedAccount)
            let remoteWorkspaceAccountID: String? = switch remoteIdentity {
            case let .providerAccount(id):
                ManagedCodexAccount.normalizeWorkspaceAccountID(id)
            case .emailOnly, .unresolved:
                nil
            }
            drafts.append(VisibleAccountDraft(
                email: normalizedEmail,
                workspaceLabel: storedAccount.workspaceLabel,
                workspaceAccountID: remoteWorkspaceAccountID,
                authFingerprint: storedAccount.authFingerprint,
                storedAccountID: storedAccount.id,
                selectionSource: .managedAccount(id: storedAccount.id),
                identity: remoteIdentity))
        }

        if let liveSystemAccount = snapshot.liveSystemAccount {
            let normalizedEmail = ManagedCodexAccount.normalizeEmail(liveSystemAccount.email)
            let liveIdentity = snapshot.runtimeIdentity(for: liveSystemAccount)
            let exactIndex = snapshot.matchingStoredAccountForLiveSystemAccount.flatMap { stored in
                drafts.firstIndex { $0.storedAccountID == stored.id }
            }
            let match = exactIndex ?? drafts.firstIndex { draft in
                CodexIdentityMatcher.matches(
                    draft.identity,
                    lhsEmail: draft.email,
                    liveIdentity,
                    rhsEmail: normalizedEmail)
            }
            let stored = match.map { drafts[$0] }
            let live = VisibleAccountDraft(
                email: stored?.email ?? normalizedEmail,
                workspaceLabel: ManagedCodexAccount.normalizeWorkspaceLabel(liveSystemAccount.workspaceLabel)
                    ?? stored?.workspaceLabel,
                workspaceAccountID: liveSystemAccount.workspaceAccountID ?? stored?.workspaceAccountID,
                authFingerprint: liveSystemAccount.authFingerprint ?? stored?.authFingerprint,
                storedAccountID: stored?.storedAccountID,
                selectionSource: .liveSystem,
                identity: liveIdentity)
            if let match {
                drafts[match] = live
            } else {
                drafts.append(live)
            }
        }

        let livePath = snapshot.liveSystemAccount.flatMap { CodexHomeScope.normalizedHomePath($0.codexHomePath) }
        let managedPaths = Set(snapshot.storedAccounts.compactMap {
            CodexHomeScope.normalizedHomePath($0.managedHomePath)
        })
        for profileAccount in snapshot.profileHomeAccounts {
            let profilePath = CodexHomeScope.normalizedHomePath(profileAccount.codexHomePath)
            guard let profilePath,
                  profilePath != livePath,
                  !managedPaths.contains(profilePath)
            else {
                continue
            }
            drafts.append(VisibleAccountDraft(
                email: ManagedCodexAccount.normalizeEmail(profileAccount.email),
                workspaceLabel: profileAccount.workspaceLabel,
                workspaceAccountID: profileAccount.workspaceAccountID,
                authFingerprint: profileAccount.authFingerprint,
                storedAccountID: nil,
                selectionSource: .profileHome(path: profilePath),
                identity: snapshot.runtimeIdentity(for: profileAccount)))
        }

        let emailCounts = drafts.reduce(into: [String: Int]()) { $0[$1.email, default: 0] += 1 }
        let visibleAccounts = drafts.map { draft in
            let id = Self.visibleAccountID(for: draft, emailGroupSize: emailCounts[draft.email] ?? 0)
            return CodexVisibleAccount(
                id: id,
                email: draft.email,
                workspaceLabel: draft.workspaceLabel,
                workspaceAccountID: draft.workspaceAccountID,
                authFingerprint: draft.authFingerprint,
                storedAccountID: draft.storedAccountID,
                selectionSource: draft.selectionSource,
                isActive: draft.selectionSource == resolvedActiveSource,
                isLive: draft.selectionSource == .liveSystem,
                canReauthenticate: draft.selectionSource == .liveSystem || draft.storedAccountID != nil,
                canRemove: draft.storedAccountID != nil)
        }.sorted { lhs, rhs in
            if lhs.email != rhs.email {
                return lhs.email < rhs.email
            }
            if lhs.isLive != rhs.isLive {
                return lhs.isLive && !rhs.isLive
            }
            if lhs.displayName != rhs.displayName {
                return lhs.displayName < rhs.displayName
            }
            return lhs.id < rhs.id
        }

        return CodexVisibleAccountProjection(
            visibleAccounts: visibleAccounts,
            activeVisibleAccountID: visibleAccounts.first { $0.isActive }?.id,
            liveVisibleAccountID: visibleAccounts.first { $0.isLive }?.id,
            hasUnreadableAddedAccountStore: snapshot.hasUnreadableAddedAccountStore)
    }

    private static func visibleAccountID(for draft: VisibleAccountDraft, emailGroupSize: Int) -> String {
        guard emailGroupSize > 1 else { return draft.email }

        switch draft.selectionSource {
        case .liveSystem:
            return "live:\(CodexIdentityMatcher.selectionKey(for: draft.identity, fallbackEmail: draft.email))"
        case let .managedAccount(id):
            return "managed:\(id.uuidString.lowercased())"
        case let .profileHome(path):
            return "profile:\(path)"
        }
    }
}

private struct VisibleAccountDraft {
    let email: String
    let workspaceLabel: String?
    let workspaceAccountID: String?
    let authFingerprint: String?
    let storedAccountID: UUID?
    let selectionSource: CodexActiveSource
    let identity: CodexIdentity
}
