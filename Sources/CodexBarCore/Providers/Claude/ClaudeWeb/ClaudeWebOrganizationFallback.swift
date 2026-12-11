import Foundation

enum ClaudeWebOrganizationFallbackBudget {
    /// Total time budget for best-effort secondary organization probes so slow fallbacks cannot
    /// exhaust the caller's outer web timeout and discard an already-valid primary response.
    private static let totalBudget: Duration = .seconds(10)
    #if DEBUG
    @TaskLocal static var budgetOverrideForTesting: Duration?
    #endif

    static var total: Duration {
        #if DEBUG
        self.budgetOverrideForTesting ?? self.totalBudget
        #else
        self.totalBudget
        #endif
    }
}

extension ClaudeWebAPIFetcher {
    static let maxOrganizationCandidates = 5

    struct FallbackBudgetExpired: Error {}

    static func durationSeconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }

    static func parseOrganizationCandidates(
        _ data: Data,
        targetOrganizationID: String? = nil) throws -> [OrganizationInfo]
    {
        guard let organizations = try? JSONDecoder().decode([ClaudeWebOrganizationResponse].self, from: data) else {
            throw FetchError.invalidResponse
        }
        if let targetOrganizationID = targetOrganizationID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !targetOrganizationID.isEmpty
        {
            guard let selected = organizations.first(where: { $0.uuid == targetOrganizationID }) else {
                throw FetchError.organizationNotFound(targetOrganizationID)
            }
            return [self.organizationInfo(from: selected)]
        }
        let chatOrgs = organizations.filter(\.hasChatCapability)
        let otherNonAPIOrgs = organizations.filter { !$0.hasChatCapability && !$0.isApiOnly }
        let eligible = chatOrgs + otherNonAPIOrgs
        let rawCandidates: [ClaudeWebOrganizationResponse] = if !eligible.isEmpty {
            eligible
        } else if let first = organizations.first {
            [first]
        } else {
            throw FetchError.noOrganization
        }
        var seen = Set<String>()
        var candidates: [OrganizationInfo] = []
        for org in rawCandidates {
            let info = self.organizationInfo(from: org)
            guard !info.id.isEmpty,
                  !info.id.contains("/"),
                  !info.id.contains(".."),
                  !info.id.contains("?"),
                  !info.id.contains("#"),
                  seen.insert(info.id).inserted
            else { continue }
            candidates.append(info)
            if candidates.count == Self.maxOrganizationCandidates {
                break
            }
        }
        guard !candidates.isEmpty else {
            throw FetchError.noOrganization
        }
        return candidates
    }

    private static func organizationInfo(from selected: ClaudeWebOrganizationResponse) -> OrganizationInfo {
        let name = selected.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitized = (name?.isEmpty ?? true) ? nil : name
        return OrganizationInfo(id: selected.uuid, name: sanitized)
    }
}

private struct ClaudeWebOrganizationResponse: Decodable {
    let uuid: String
    let name: String?
    let capabilities: [String]?

    var normalizedCapabilities: Set<String> {
        Set((self.capabilities ?? []).map { $0.lowercased() })
    }

    var hasChatCapability: Bool {
        self.normalizedCapabilities.contains("chat")
    }

    var isApiOnly: Bool {
        let normalized = self.normalizedCapabilities
        return normalized.contains("api") && !normalized.contains("chat")
    }
}
