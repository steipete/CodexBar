import CodexBarCore
import Foundation

struct KiloScopeSnapshot: Identifiable, Equatable {
    let id: String // KiloUsageScope.scopeIdentifier
    let scope: KiloUsageScope
    let snapshot: UsageSnapshot?
    let errorMessage: String?
    let sourceLabel: String?

    fileprivate static func failure(scope: KiloUsageScope, error: Error) -> Self {
        Self(
            id: scope.scopeIdentifier,
            scope: scope,
            snapshot: nil,
            errorMessage: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
            sourceLabel: nil)
    }

    static func == (lhs: KiloScopeSnapshot, rhs: KiloScopeSnapshot) -> Bool {
        lhs.id == rhs.id
            && lhs.snapshot?.updatedAt == rhs.snapshot?.updatedAt
            && lhs.errorMessage == rhs.errorMessage
            && lhs.sourceLabel == rhs.sourceLabel
    }
}

extension UsageStore {
    var kiloEnabledScopes: [KiloUsageScope] {
        var scopes: [KiloUsageScope] = [.personal]
        let enabled = self.settings.kiloEnabledOrganizationIDs
        guard !enabled.isEmpty else { return scopes }
        let knownByID = Dictionary(
            uniqueKeysWithValues: self.settings.kiloKnownOrganizations.map { ($0.id, $0) })
        for id in enabled {
            if let org = knownByID[id] {
                scopes.append(.organization(id: org.id, name: org.name))
            }
        }
        return scopes
    }

    func shouldFanOutKiloScopes() -> Bool {
        self.kiloEnabledScopes.count > 1
    }

    func refreshKiloScopes(generation: UInt64? = nil) async {
        let scopes = self.kiloEnabledScopes
        guard scopes.count > 1 else {
            await MainActor.run { self.kiloScopeSnapshots = [] }
            return
        }
        let env = ProcessInfo.processInfo.environment
        let resolved: KiloResolvedBearerToken
        do {
            resolved = try self.settings.resolveKiloToken(environment: env)
        } catch {
            await MainActor.run {
                self.kiloScopeSnapshots = scopes.map { .failure(scope: $0, error: error) }
            }
            return
        }

        let ordered = await withTaskGroup(of: KiloScopeSnapshot.self) { group in
            for scope in scopes {
                group.addTask {
                    do {
                        let raw = try await KiloUsageFetcher.fetchUsage(
                            apiKey: resolved.token,
                            scope: scope,
                            environment: env)
                        return KiloScopeSnapshot(
                            id: scope.scopeIdentifier,
                            scope: scope,
                            snapshot: raw.toUsageSnapshot(scope: scope),
                            errorMessage: nil,
                            sourceLabel: resolved.sourceLabel)
                    } catch {
                        return .failure(scope: scope, error: error)
                    }
                }
            }
            var byID: [String: KiloScopeSnapshot] = [:]
            for await result in group {
                byID[result.id] = result
            }
            return scopes.compactMap { byID[$0.scopeIdentifier] }
        }

        await MainActor.run {
            guard self.isCurrentProviderRefreshGeneration(.kilo, generation: generation) else { return }
            self.kiloScopeSnapshots = ordered
        }
    }
}
