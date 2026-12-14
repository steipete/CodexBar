import CodexBarCore
import Foundation

enum SessionEquivalentWindowPairResolution {
    case resolved(
        session: RateWindow,
        weekly: RateWindow,
        weeklyWindowID: String?,
        historyIdentity: String)
    case incomplete(weeklyIdentity: String?)
    case ambiguous(weeklyIdentity: String?)
}

struct SessionEquivalentWindowComponent {
    let window: RateWindow
    let historyIdentity: String
}

extension UsageStore {
    nonisolated static let legacySessionEquivalentHistoryIdentityDefaultsKey =
        "SessionEquivalentHistoryWindowPairsV2"
    private nonisolated static let unresolvedSessionEquivalentComponentIdentity = "__unresolved__"

    nonisolated static func antigravityWeeklyWindow(snapshot: UsageSnapshot) -> RateWindow? {
        // Provider-specific by design: Antigravity session equivalents aggregate named model-family quota windows.
        let weekly = (snapshot.extraRateWindows ?? []).filter {
            $0.usageKnown && $0.window.windowMinutes == self.weeklyWindowMinutes
        }
        if let summary = weekly.lazy.filter({ $0.id.hasPrefix("antigravity-quota-summary-") })
            .max(by: { $0.window.usedPercent < $1.window.usedPercent })
        {
            return summary.window
        }
        let standard = [snapshot.primary, snapshot.secondary, snapshot.tertiary]
            .compactMap(\.self).filter { $0.windowMinutes == self.weeklyWindowMinutes }
        return (standard + weekly.map(\.window)).max { $0.usedPercent < $1.usedPercent }
    }

    func sessionEquivalentWindows(provider: UsageProvider, snapshot: UsageSnapshot)
        -> (session: RateWindow, weekly: RateWindow, weeklyWindowID: String?, historyIdentity: String?)?
    {
        // Provider-specific by design: Antigravity family identity and Claude's fixed session/weekly pair preserve
        // established burn-history identities across refreshes.
        if provider == .antigravity {
            return Self.antigravitySessionEquivalentWindows(snapshot: snapshot)
        }
        if provider == .claude {
            guard let session = snapshot.primary,
                  session.windowMinutes.map({ PlanUtilizationSeriesName.session.canonicalWindowMinutes($0) })
                  == Self.sessionWindowMinutes,
                  let weekly = snapshot.secondary,
                  weekly.windowMinutes.map({ PlanUtilizationSeriesName.weekly.canonicalWindowMinutes($0) })
                  == Self.weeklyWindowMinutes
            else {
                return nil
            }
            return (session, weekly, nil, nil)
        }
        guard case let .resolved(session, weekly, weeklyWindowID, historyIdentity) =
            Self.genericSessionEquivalentWindowPairResolution(snapshot: snapshot)
        else {
            return nil
        }
        return (session, weekly, weeklyWindowID, historyIdentity)
    }

    nonisolated static func genericSessionEquivalentWindowPairResolution(snapshot: UsageSnapshot)
        -> SessionEquivalentWindowPairResolution
    {
        let session = Self.sessionEquivalentWindowResolution(
            snapshot: snapshot,
            windowMinutes: Self.sessionWindowMinutes)
        let weekly = Self.sessionEquivalentWindowResolution(
            snapshot: snapshot,
            windowMinutes: Self.weeklyWindowMinutes)
        if session.isAmbiguous || weekly.isAmbiguous {
            return .ambiguous(weeklyIdentity: weekly.component?.historyIdentity)
        }
        guard case let .resolved(sessionWindow, _, sessionIdentity) = session,
              case let .resolved(weeklyWindow, weeklyNamedID, weeklyIdentity) = weekly
        else {
            return .incomplete(weeklyIdentity: weekly.component?.historyIdentity)
        }
        guard Self.hasCanonicalSessionEquivalentRelationship(
            sessionIdentity: sessionIdentity,
            weeklyIdentity: weeklyIdentity)
        else {
            return .ambiguous(weeklyIdentity: weeklyIdentity)
        }
        return .resolved(
            session: sessionWindow,
            weekly: weeklyWindow,
            weeklyWindowID: weeklyNamedID,
            historyIdentity: Self.sessionEquivalentPairIdentity(
                session: sessionIdentity,
                weekly: weeklyIdentity))
    }

    nonisolated static func genericSessionEquivalentWindowComponents(snapshot: UsageSnapshot)
        -> (session: SessionEquivalentWindowComponent?, weekly: SessionEquivalentWindowComponent?)
    {
        (
            session: self.sessionEquivalentWindowResolution(
                snapshot: snapshot,
                windowMinutes: sessionWindowMinutes).component,
            weekly: self.sessionEquivalentWindowResolution(
                snapshot: snapshot,
                windowMinutes: weeklyWindowMinutes).component)
    }

    nonisolated static func sessionEquivalentPairComponents(from identity: String)
        -> (session: String, weekly: String)?
    {
        var bytes = identity.utf8[...]
        func parseComponent() -> String? {
            let digits = bytes.prefix { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
            guard let text = String(bytes: digits, encoding: .utf8), let length = Int(text) else { return nil }
            bytes = bytes.dropFirst(digits.count)
            guard bytes.popFirst() == UInt8(ascii: "#"), length <= bytes.count else { return nil }
            let component = bytes.prefix(length)
            bytes = bytes.dropFirst(length)
            return String(bytes: component, encoding: .utf8)
        }

        guard let session = parseComponent(), let weekly = parseComponent(), bytes.isEmpty else { return nil }
        return (session, weekly)
    }

    func sessionEquivalentHistoryIdentityMatches(
        provider: UsageProvider,
        accountKey: String?,
        historyIdentity: String?) -> Bool
    {
        guard ![UsageProvider.codex, .claude, .antigravity].contains(provider) else { return true }
        guard let historyIdentity else { return false }
        let persistedIdentity = self.planUtilizationHistory[provider.instanceID]?
            .sessionEquivalentWindowPairIdentity(for: accountKey)
        return (persistedIdentity ?? self.legacySessionEquivalentHistoryIdentity(
            provider: provider,
            accountKey: accountKey)) == historyIdentity
    }

    func legacySessionEquivalentHistoryIdentity(provider: UsageProvider, accountKey: String?) -> String? {
        let identityKey = "\(provider.rawValue)|\(accountKey ?? Self.planUtilizationUnscopedPreferredKey)"
        let identities = self.settings.userDefaults.dictionary(
            forKey: Self.legacySessionEquivalentHistoryIdentityDefaultsKey) as? [String: String]
        return identities?[identityKey]
    }

    func materializeLegacySessionEquivalentHistoryIdentityDuringAccountAdoption(
        provider: UsageProvider,
        to targetAccountKey: String,
        targetHasHistory: Bool,
        providerBuckets: inout PlanUtilizationHistoryBuckets)
    {
        // Persisted identities take precedence. A target legacy identity matters only when it contributed history.
        let accountKeys: [String?] = targetHasHistory ? [nil, targetAccountKey] : [nil]
        for accountKey in accountKeys {
            guard providerBuckets.sessionEquivalentWindowPairIdentity(for: accountKey) == nil,
                  let legacyIdentity = self.legacySessionEquivalentHistoryIdentity(
                      provider: provider,
                      accountKey: accountKey)
            else {
                continue
            }
            providerBuckets.setSessionEquivalentWindowPairIdentity(legacyIdentity, for: accountKey)
        }
        providerBuckets.moveSessionEquivalentWindowPairIdentity(
            from: nil,
            to: targetAccountKey)
    }

    func reconcileGenericSessionEquivalentHistory(
        scope: (provider: UsageProvider, accountKey: String?),
        snapshot: UsageSnapshot,
        providerBuckets: inout PlanUtilizationHistoryBuckets,
        histories: inout [PlanUtilizationSeriesHistory],
        samples: inout [PlanUtilizationSeriesSample])
    {
        var previousIdentity = providerBuckets.sessionEquivalentWindowPairIdentity(for: scope.accountKey)
        if previousIdentity == nil,
           let legacy = self.legacySessionEquivalentHistoryIdentity(
               provider: scope.provider,
               accountKey: scope.accountKey)
        {
            previousIdentity = legacy
            providerBuckets.setSessionEquivalentWindowPairIdentity(legacy, for: scope.accountKey)
        }
        let resolution = Self.genericSessionEquivalentWindowPairResolution(snapshot: snapshot)
        switch resolution {
        case let .resolved(_, _, _, resolvedIdentity):
            Self.reconcileResolvedGenericSessionEquivalentIdentity(
                previousIdentity: previousIdentity,
                resolvedIdentity: resolvedIdentity,
                accountKey: scope.accountKey,
                providerBuckets: &providerBuckets,
                histories: &histories)
        case let .incomplete(currentWeeklyIdentity), let .ambiguous(currentWeeklyIdentity):
            if previousIdentity == nil, let currentWeeklyIdentity {
                previousIdentity = Self.sessionEquivalentPairIdentity(
                    session: Self.unresolvedSessionEquivalentComponentIdentity,
                    weekly: currentWeeklyIdentity)
                providerBuckets.setSessionEquivalentWindowPairIdentity(previousIdentity, for: scope.accountKey)
            }
            let previousComponents = previousIdentity.flatMap(Self.sessionEquivalentPairComponents(from:))
            if case .ambiguous = resolution {
                let discardWeekly = previousIdentity != nil &&
                    (previousComponents?.weekly == nil || previousComponents?.weekly != currentWeeklyIdentity)
                samples.removeAll { $0.name == .session || (discardWeekly && $0.name == .weekly) }
            } else if previousComponents?.session == Self.unresolvedSessionEquivalentComponentIdentity,
                      previousComponents?.weekly == currentWeeklyIdentity
            {
                samples.removeAll { $0.name == .session }
            } else if previousIdentity != nil {
                samples.removeAll { $0.name == .session || $0.name == .weekly }
            }
        }
    }

    private nonisolated static func reconcileResolvedGenericSessionEquivalentIdentity(
        previousIdentity: String?,
        resolvedIdentity: String,
        accountKey: String?,
        providerBuckets: inout PlanUtilizationHistoryBuckets,
        histories: inout [PlanUtilizationSeriesHistory])
    {
        guard previousIdentity != resolvedIdentity else { return }
        if let previousIdentity,
           let previousComponents = sessionEquivalentPairComponents(from: previousIdentity),
           let resolvedComponents = sessionEquivalentPairComponents(from: resolvedIdentity)
        {
            histories.removeAll {
                ($0.name == .session && previousComponents.session != resolvedComponents.session)
                    || ($0.name == .weekly && previousComponents.weekly != resolvedComponents.weekly)
            }
        } else if previousIdentity != nil {
            histories.removeAll { $0.name == .session || $0.name == .weekly }
        } else {
            histories.removeAll { $0.name == .session }
        }
        providerBuckets.setSessionEquivalentWindowPairIdentity(resolvedIdentity, for: accountKey)
    }

    private nonisolated static func antigravitySessionEquivalentWindows(snapshot: UsageSnapshot)
        -> (session: RateWindow, weekly: RateWindow, weeklyWindowID: String?, historyIdentity: String?)?
    {
        // Provider-specific by design: Antigravity's Gemini family is the only complete session/weekly pair.
        let geminiWindows = (snapshot.extraRateWindows ?? []).filter {
            $0.usageKnown && $0.id.hasPrefix("antigravity-quota-summary-")
                && Self.antigravityQuotaFamilyKey($0.id) == "gemini"
        }
        let sessions = geminiWindows.filter { $0.window.windowMinutes == Self.sessionWindowMinutes }
        let weeklies = geminiWindows.filter { $0.window.windowMinutes == Self.weeklyWindowMinutes }
        guard sessions.count == 1, weeklies.count == 1 else { return nil }
        return (sessions[0].window, weeklies[0].window, weeklies[0].id, nil)
    }

    private enum SessionEquivalentWindowResolution {
        case resolved(window: RateWindow, namedID: String?, identity: String)
        case incomplete
        case ambiguous

        var component: SessionEquivalentWindowComponent? {
            guard case let .resolved(window, _, identity) = self else { return nil }
            return SessionEquivalentWindowComponent(window: window, historyIdentity: identity)
        }

        var isAmbiguous: Bool {
            if case .ambiguous = self {
                return true
            }
            return false
        }
    }

    private nonisolated static func sessionEquivalentWindowResolution(
        snapshot: UsageSnapshot,
        windowMinutes: Int) -> SessionEquivalentWindowResolution
    {
        let standardCandidates: [(window: RateWindow, identity: String)] = [
            snapshot.primary.map { ($0, "standard:primary") },
            snapshot.secondary.map { ($0, "standard:secondary") },
            snapshot.tertiary.map { ($0, "standard:tertiary") },
        ].compactMap(\.self).filter { $0.window.windowMinutes == windowMinutes }
        if standardCandidates.count == 1, let candidate = standardCandidates.first {
            return .resolved(window: candidate.window, namedID: nil, identity: candidate.identity)
        }
        guard standardCandidates.isEmpty else { return .ambiguous }

        let namedCandidates = snapshot.extraRateWindows?.filter {
            $0.window.windowMinutes == windowMinutes
        } ?? []
        guard namedCandidates.count <= 1 else { return .ambiguous }
        guard let candidate = namedCandidates.first, candidate.usageKnown else { return .incomplete }
        return .resolved(window: candidate.window, namedID: candidate.id, identity: "named:\(candidate.id)")
    }

    private nonisolated static func sessionEquivalentPairIdentity(session: String, weekly: String) -> String {
        "\(session.utf8.count)#\(session)\(weekly.utf8.count)#\(weekly)"
    }

    private nonisolated static func hasCanonicalSessionEquivalentRelationship(
        sessionIdentity: String,
        weeklyIdentity: String) -> Bool
    {
        if sessionIdentity.hasPrefix("standard:"), weeklyIdentity.hasPrefix("standard:") {
            return true
        }
        guard sessionIdentity.hasPrefix("named:"), weeklyIdentity.hasPrefix("named:") else { return false }
        let sessionID = String(sessionIdentity.dropFirst("named:".count))
        let weeklyID = String(weeklyIdentity.dropFirst("named:".count))
        guard let sessionFamily = Self.sessionEquivalentFamily(
            id: sessionID,
            suffixes: ["-session", "_session", " session", "-5h", "_5h", " 5h"]),
            let weeklyFamily = Self.sessionEquivalentFamily(
                id: weeklyID,
                suffixes: ["-weekly", "_weekly", " weekly"])
        else {
            return false
        }
        return sessionFamily == weeklyFamily
    }

    private nonisolated static func sessionEquivalentFamily(id: String, suffixes: [String]) -> String? {
        let normalized = id.lowercased()
        guard let suffix = suffixes.first(where: { normalized.hasSuffix($0) }) else { return nil }
        let family = normalized.dropLast(suffix.count)
        return family.isEmpty ? nil : String(family)
    }

    private nonisolated static func antigravityQuotaFamilyKey(_ id: String) -> String {
        let key = String(id.dropFirst("antigravity-quota-summary-".count)).lowercased()
        let suffixes = [
            "-5h limit", "_5h_limit", "-weekly", "_weekly", " weekly",
            "-session", "_session", " session", "-5h", "_5h", " 5h",
        ]
        guard let suffix = suffixes.first(where: { key.hasSuffix($0) }) else { return key }
        return String(key.dropLast(suffix.count))
    }
}
