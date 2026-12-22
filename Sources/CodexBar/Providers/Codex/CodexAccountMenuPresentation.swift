import CodexBarCore
import Foundation

enum CodexAccountHealth: Equatable {
    case ok
    case needsReauth
    case workspaceDeactivated
    case missingAuth
    case unavailable

    var label: String? {
        switch self {
        case .ok:
            nil
        case .needsReauth:
            "Needs re-auth"
        case .workspaceDeactivated:
            "Workspace deactivated"
        case .missingAuth:
            "Missing auth"
        case .unavailable:
            "Unavailable"
        }
    }

    static func status(for account: CodexVisibleAccount, error: String?) -> CodexAccountHealth {
        if let error {
            return self.status(forError: error)
        }
        if account.authenticationHealthLabel != nil {
            return .missingAuth
        }
        return .ok
    }

    static func status(forError error: String) -> CodexAccountHealth {
        let normalized = error.lowercased()
        if normalized.contains("deactivated") {
            return .workspaceDeactivated
        }
        if normalized.contains("expired") ||
            normalized.contains("revoked") ||
            normalized.contains("unauthorized") ||
            normalized.contains("401")
        {
            return .needsReauth
        }
        if normalized.contains("missing"), normalized.contains("auth") {
            return .missingAuth
        }
        return .unavailable
    }
}

enum CodexAccountPresentationOrdering {
    static func orderedAccounts(
        _ accounts: [CodexVisibleAccount],
        snapshots: [CodexAccountUsageSnapshot],
        activeVisibleAccountID: String?)
        -> [CodexVisibleAccount]
    {
        guard accounts.count > 1 else { return accounts }
        let snapshotByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
        let rankedAccounts = accounts.enumerated().map { index, account in
            RankedAccount(
                account: account,
                rank: Rank(
                    account: account,
                    snapshot: snapshotByID[account.id],
                    activeVisibleAccountID: activeVisibleAccountID,
                    originalIndex: index))
        }
        // Groups are nonempty. Their first member after sorting determines workspace order.
        return Dictionary(grouping: rankedAccounts, by: { Self.workspaceSortKey(for: $0.account) })
            .values.map { $0.sorted { $0.rank < $1.rank } }
            .sorted { $0[0].rank < $1[0].rank }
            .flatMap { $0.map(\.account) }
    }

    private struct RankedAccount {
        let account: CodexVisibleAccount
        let rank: Rank
    }

    private struct Rank: Comparable {
        let bucket: Int
        let availabilityScore: Double
        let displaySort: String
        let originalIndex: Int

        init(
            account: CodexVisibleAccount,
            snapshot: CodexAccountUsageSnapshot?,
            activeVisibleAccountID: String?,
            originalIndex: Int)
        {
            self.originalIndex = originalIndex
            self.displaySort = account.menuDisplayName.lowercased()

            let availability = [snapshot?.snapshot?.primary, snapshot?.snapshot?.secondary]
                .compactMap { $0?.remainingPercent }.min()
            self.availabilityScore = availability ?? -1
            if account.id == activeVisibleAccountID {
                self.bucket = 0
            } else {
                let health = CodexAccountHealth.status(for: account, error: snapshot?.error)
                if health != .ok {
                    self.bucket = health == .missingAuth ? 4 : 3
                } else if let availability, availability <= 0 {
                    self.bucket = 2
                } else {
                    self.bucket = 1
                }
            }
        }

        static func < (lhs: Rank, rhs: Rank) -> Bool {
            if lhs.bucket != rhs.bucket { return lhs.bucket < rhs.bucket }
            if lhs.availabilityScore != rhs.availabilityScore {
                return lhs.availabilityScore > rhs.availabilityScore
            }
            if lhs.displaySort != rhs.displaySort { return lhs.displaySort < rhs.displaySort }
            return lhs.originalIndex < rhs.originalIndex
        }
    }

    private static func workspaceSortKey(for account: CodexVisibleAccount) -> String {
        if let workspaceAccountID = account.workspaceAccountID, !workspaceAccountID.isEmpty {
            return workspaceAccountID.lowercased()
        }
        return account.menuWorkspaceLabel?.lowercased() ?? "personal"
    }
}

struct CodexAccountWorkspaceSection: Equatable {
    let title: String
    var accounts: [CodexVisibleAccount]
}

extension [CodexVisibleAccount] {
    func codexWorkspaceSections() -> [CodexAccountWorkspaceSection] {
        var sections: [CodexAccountWorkspaceSection] = []
        var indices: [String: Int] = [:]
        for account in self {
            let title = account.menuWorkspaceLabel ?? "Personal"
            if let index = indices[title] {
                sections[index].accounts.append(account)
            } else {
                indices[title] = sections.count
                sections.append(CodexAccountWorkspaceSection(title: title, accounts: [account]))
            }
        }
        return sections
    }
}
