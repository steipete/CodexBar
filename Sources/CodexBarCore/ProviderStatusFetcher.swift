import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

package enum ProviderStatusFetcher {
    /// Status feeds decode off the main actor: the Google Workspace incidents payload alone
    /// can be hundreds of kilobytes (#1399), and these helpers touch no store state.
    @concurrent
    package static func fetchStatus(
        from baseURL: URL,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared)
        async throws -> ProviderStatus
    {
        try await self.parseStatuspageStatus(
            data: self.load(baseURL.appendingPathComponent("api/v2/status.json"), transport: transport))
    }

    private static func load(_ url: URL, transport: any ProviderHTTPTransport) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        return try await transport.data(for: request).0
    }

    /// Resolves the provider's status and component list.
    ///
    /// OpenAI's status page is powered by incident.io, whose native feed groups components
    /// (APIs / ChatGPT / Codex / FedRAMP) — so we try that first. Classic Atlassian
    /// statuspage.io pages (Claude, Cursor, GitHub) expose a flat `api/v2` feed, which we fall
    /// back to. `components.json` is used for the flat list because `summary.json` omits unlisted
    /// components such as "FedRAMP".
    @concurrent
    package static func fetchStatusSummary(
        from baseURL: URL,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared)
        async throws -> (status: ProviderStatus, components: [ProviderStatusComponent]?)
    {
        // incident.io native feed (grouped): https://<host>/proxy/<host>
        if let host = baseURL.host,
           let proxyURL = URL(string: "https://\(host)/proxy/\(host)"),
           let data = try? await load(proxyURL, transport: transport),
           let parsed = try? parseIncidentIOSummary(data: data)
        {
            // The proxy feed derives the indicator from component leaves but carries no
            // top-level description or timestamp; fetch the summary endpoint so callers
            // get the full status banner.
            let overlay = try? await Self.fetchStatus(from: baseURL, transport: transport)
            let status = ProviderStatus(
                indicator: parsed.status.indicator,
                description: overlay?.description,
                updatedAt: overlay?.updatedAt)
            return (status, parsed.components)
        }

        // Classic statuspage.io fallback.
        let summary = try await Self.load(baseURL.appendingPathComponent("api/v2/summary.json"), transport: transport)
        let status = try Self.parseStatuspageStatus(data: summary)
        let components = try? await Self.parseStatuspageComponents(
            data: Self.load(baseURL.appendingPathComponent("api/v2/components.json"), transport: transport))
        return (status, components)
    }

    /// Parses incident.io's native status-page summary (`/proxy/<host>`). Groups come from
    /// `structure.items`; per-component statuses come from `affected_components` (anything not
    /// listed there is operational). A group's status aggregates the worst of its children.
    package static func parseIncidentIOSummary(
        data: Data)
        throws -> (status: ProviderStatus, components: [ProviderStatusComponent])
    {
        // The incident.io payload mirrors a deeply nested JSON shape; the response models follow it
        // 1:1 for clarity, which exceeds the default type-nesting depth.
        // swiftlint:disable nesting
        struct Response: Decodable {
            struct Summary: Decodable {
                struct AffectedComponent: Decodable {
                    let componentID: String
                    let status: String?
                    private enum CodingKeys: String, CodingKey {
                        case componentID = "component_id"
                        case status
                    }
                }

                struct Structure: Decodable {
                    struct Item: Decodable {
                        struct Group: Decodable {
                            let id: String
                            let name: String?
                            let hidden: Bool?
                            let components: [Component]?
                        }

                        struct Component: Decodable {
                            let componentID: String
                            let name: String?
                            let hidden: Bool?
                            private enum CodingKeys: String, CodingKey {
                                case componentID = "component_id"
                                case name, hidden
                            }
                        }

                        let group: Group?
                        let component: Component?
                    }

                    let items: [Item]?
                }

                let affectedComponents: [AffectedComponent]?
                let structure: Structure?
                private enum CodingKeys: String, CodingKey {
                    case affectedComponents = "affected_components"
                    case structure
                }
            }

            let summary: Summary?
        }
        // swiftlint:enable nesting

        let response = try JSONDecoder().decode(Response.self, from: data)
        guard let summary = response.summary,
              let items = summary.structure?.items,
              !items.isEmpty
        else {
            throw URLError(.cannotParseResponse)
        }

        var statusByID: [String: String] = [:]
        for affected in summary.affectedComponents ?? [] {
            statusByID[affected.componentID] = affected.status
        }

        func leaf(id: String, name: String) -> ProviderStatusComponent {
            let raw = statusByID[id] ?? "operational"
            return ProviderStatusComponent(
                id: id,
                name: name,
                indicator: ProviderStatusComponent.indicator(forStatuspageStatus: raw),
                status: raw)
        }

        var topLevel: [ProviderStatusComponent] = []
        for item in items {
            if let group = item.group, group.hidden != true {
                let children = (group.components ?? [])
                    .filter { $0.hidden != true }
                    .compactMap { child -> ProviderStatusComponent? in
                        guard let name = Self.normalizedStatusComponentName(child.name) else { return nil }
                        return leaf(id: child.componentID, name: name)
                    }
                guard let groupName = Self.normalizedStatusComponentName(group.name) else { continue }
                let worst = children.max { Self.indicatorRank($0.indicator) < Self.indicatorRank($1.indicator) }
                topLevel.append(ProviderStatusComponent(
                    id: group.id,
                    name: groupName,
                    indicator: worst?.indicator ?? .none,
                    status: worst?.status ?? "operational",
                    children: children))
            } else if let component = item.component,
                      component.hidden != true,
                      let name = Self.normalizedStatusComponentName(component.name)
            {
                topLevel.append(leaf(id: component.componentID, name: name))
            }
        }

        let leaves = topLevel.flatMap { $0.isGroup ? $0.children : [$0] }
        let overall = leaves.max { Self.indicatorRank($0.indicator) < Self.indicatorRank($1.indicator) }
        let status = ProviderStatus(
            indicator: overall?.indicator ?? .none,
            description: nil,
            updatedAt: nil)
        return (status, topLevel)
    }

    /// Creating these formatters costs several times as much as decoding a whole status page (#1399), so share them.
    private static let dateFormatterLock = NSLock()
    private nonisolated(unsafe) static let fractionalSeconds = makeDateFormatter([
        .withInternetDateTime,
        .withFractionalSeconds,
    ])
    private nonisolated(unsafe) static let wholeSeconds = makeDateFormatter([.withInternetDateTime])

    private static func makeDateFormatter(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }

    private static func dateDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            let date = self.dateFormatterLock.withLock {
                self.fractionalSeconds.date(from: text) ?? self.wholeSeconds.date(from: text)
            }
            guard let date else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date")
            }
            return date
        }
        return decoder
    }

    package static func parseStatuspageStatus(data: Data) throws -> ProviderStatus {
        struct Response: Decodable {
            struct Status: Decodable {
                let indicator: String
                let description: String?
            }

            struct Page: Decodable {
                let updatedAt: Date?

                private enum CodingKeys: String, CodingKey {
                    case updatedAt = "updated_at"
                }
            }

            let page: Page?
            let status: Status
        }

        let response = try Self.dateDecoder().decode(Response.self, from: data)
        let indicator = ProviderStatusIndicator(rawValue: response.status.indicator) ?? .unknown
        return ProviderStatus(
            indicator: indicator,
            description: response.status.description,
            updatedAt: response.page?.updatedAt)
    }

    package static func parseStatuspageComponents(data: Data) throws -> [ProviderStatusComponent] {
        struct Response: Decodable {
            struct Component: Decodable {
                let id: String
                let name: String
                let status: String
                let group: Bool?
                let groupID: String?
                let position: Int?

                private enum CodingKeys: String, CodingKey {
                    case id, name, status, group, position
                    case groupID = "group_id"
                }
            }

            let components: [Component]?
        }

        let response = try JSONDecoder().decode(Response.self, from: data)
        let raw = (response.components ?? [])
            .filter { Self.normalizedStatusComponentName($0.name) != nil }
            .sorted { ($0.position ?? 0) < ($1.position ?? 0) }

        func makeRow(
            _ component: Response.Component,
            children: [ProviderStatusComponent]) -> ProviderStatusComponent
        {
            ProviderStatusComponent(
                id: component.id,
                name: Self.normalizedStatusComponentName(component.name) ?? component.name,
                indicator: ProviderStatusComponent.indicator(forStatuspageStatus: component.status),
                status: component.status,
                children: children)
        }

        // Children keyed by their parent group id, preserving position order.
        var childrenByGroup: [String: [ProviderStatusComponent]] = [:]
        for component in raw where component.group != true {
            guard let groupID = component.groupID else { continue }
            childrenByGroup[groupID, default: []].append(makeRow(component, children: []))
        }

        // Top-level rows: groups (with their children) and ungrouped leaf components, in order.
        return raw.compactMap { component in
            if component.group == true {
                return makeRow(component, children: childrenByGroup[component.id] ?? [])
            }
            // Skip leaves that belong to a group; they are rendered inside the group's dropdown.
            if component.groupID != nil { return nil }
            return makeRow(component, children: [])
        }
    }

    private nonisolated static func normalizedStatusComponentName(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }

    @concurrent
    package static func fetchWorkspaceStatus(
        productID: String,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        beforeDecoding: (@Sendable () -> Void)? = nil)
        async throws -> ProviderStatus
    {
        guard let url = URL(string: "https://www.google.com/appsstatus/dashboard/incidents.json") else {
            throw URLError(.badURL)
        }
        let data = try await Self.load(url, transport: transport)
        beforeDecoding?()
        return try Self.parseGoogleWorkspaceStatus(data: data, productID: productID)
    }

    package static func parseGoogleWorkspaceStatus(data: Data, productID: String) throws -> ProviderStatus {
        let incidents = try Self.dateDecoder().decode([GoogleWorkspaceFeedEntry].self, from: data)
            .compactMap(\.active)
            .filter { $0.isRelevant(productID: productID) }
            .map { (incident: $0, indicator: Self.workspaceIndicator(status: $0.status, severity: $0.severity)) }
        // The first of equally severe incidents is the headline.
        guard let (incident, indicator) = incidents.max(by: {
            Self.indicatorRank($0.indicator) < Self.indicatorRank($1.indicator)
        }) else {
            return ProviderStatus(indicator: .none, description: nil, updatedAt: nil)
        }
        return ProviderStatus(
            indicator: indicator,
            description: Self.workspaceSummary(from: incident.latestUpdate?.text ?? incident.externalDesc),
            updatedAt: incident.latestUpdate?.when ?? incident.modified ?? incident.begin)
    }

    private nonisolated static func indicatorRank(_ indicator: ProviderStatusIndicator) -> Int {
        switch indicator {
        case .none: 0
        case .maintenance: 1
        case .minor: 2
        case .major: 3
        case .critical: 4
        case .unknown: 1
        }
    }

    private nonisolated static func workspaceIndicator(status: String?, severity: String?) -> ProviderStatusIndicator {
        switch status?.uppercased() {
        case "AVAILABLE": return .none
        case "SERVICE_INFORMATION": return .minor
        case "SERVICE_DISRUPTION": return .major
        case "SERVICE_OUTAGE": return .critical
        case "SERVICE_MAINTENANCE", "SCHEDULED_MAINTENANCE": return .maintenance
        default: break
        }

        switch severity?.lowercased() {
        case "low": return .minor
        case "medium": return .major
        case "high": return .critical
        default: return .minor
        }
    }

    private nonisolated static func workspaceSummary(from text: String?) -> String? {
        guard let text else { return nil }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: true)
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("**summary") || lower.hasPrefix("**description") || lower == "summary" {
                continue
            }
            var cleaned = trimmed.replacingOccurrences(of: "**", with: "")
            cleaned = cleaned.replacingOccurrences(
                of: #"\[([^\]]+)\]\([^)]+\)"#,
                with: "$1",
                options: .regularExpression)
            if cleaned.hasPrefix("- ") {
                cleaned.removeFirst(2)
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    /// The feed keeps months of ended incidents, each with its full update history. Only incidents without an end
    /// can affect the status, so the rest are skipped before any of their dates or updates are decoded.
    private struct GoogleWorkspaceFeedEntry: Decodable {
        let active: GoogleWorkspaceIncident?

        private enum CodingKeys: String, CodingKey { case end }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let hasEnded = try container.contains(.end) && !container.decodeNil(forKey: .end)
            self.active = hasEnded ? nil : try GoogleWorkspaceIncident(from: decoder)
        }
    }

    private struct GoogleWorkspaceIncident: Decodable {
        let begin: Date?
        let modified: Date?
        let externalDesc: String?
        let statusImpact: String?
        let severity: String?
        let affectedProducts: [GoogleWorkspaceProduct]?
        let currentlyAffectedProducts: [GoogleWorkspaceProduct]?
        let mostRecentUpdate: GoogleWorkspaceUpdate?
        let updates: [GoogleWorkspaceUpdate]?

        private enum CodingKeys: String, CodingKey {
            case begin, modified, severity, updates
            case externalDesc = "external_desc"
            case statusImpact = "status_impact"
            case affectedProducts = "affected_products"
            case currentlyAffectedProducts = "currently_affected_products"
            case mostRecentUpdate = "most_recent_update"
        }

        var latestUpdate: GoogleWorkspaceUpdate? {
            self.mostRecentUpdate ?? self.updates?.last
        }

        var status: String? {
            self.latestUpdate?.status ?? self.statusImpact
        }

        func isRelevant(productID: String) -> Bool {
            (self.currentlyAffectedProducts ?? self.affectedProducts ?? []).contains { $0.id == productID }
        }
    }

    private struct GoogleWorkspaceProduct: Decodable {
        let id: String
    }

    private struct GoogleWorkspaceUpdate: Decodable {
        let when: Date?
        let status: String?
        let text: String?
    }
}
