import Foundation

/// The account key is the existing digest of normalized email and organization, never an adapter slot.
public struct ClaudeCostDeclaration: Codable, Equatable, Sendable {
    public let accountKey: String
    public var configDirectories: [String]

    public init(accountKey: String, configDirectories: [String]) {
        self.accountKey = accountKey
        self.configDirectories = configDirectories
    }

    public static let shared = "shared"
    public static let unassigned = "unassigned"

    var projectsRoots: [URL] {
        self.configDirectories.filter { $0.hasPrefix("/") }.map {
            URL(fileURLWithPath: $0).appendingPathComponent("projects")
                .standardizedFileURL.resolvingSymlinksInPath()
        }
    }

    func scannedProjectsRoots(in roots: [URL]) -> [URL] {
        let scanned = roots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        guard !self.accountKey.isEmpty, self.accountKey != Self.shared, self.accountKey != Self.unassigned
        else { return [] }
        return self.projectsRoots.filter { root in
            scanned.contains { Self.contains($0, root) } && FileManager.default.isReadableFile(atPath: root.path)
        }
    }

    static func contains(_ parent: URL, _ child: URL) -> Bool {
        child.path == parent.path || child.path.hasPrefix(parent.path + "/")
    }

    public static func accepts(
        _ declarations: [Self], scannedRoots: [URL]) -> Bool
    {
        let roots = scannedRoots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        for declaration in declarations {
            guard !declaration.accountKey.isEmpty,
                  declaration.accountKey != self.shared, declaration.accountKey != self.unassigned,
                  declaration.projectsRoots.count == declaration.configDirectories.count,
                  declaration.projectsRoots.allSatisfy({ root in roots.contains { self.contains($0, root) } })
            else { return false }
            for other in declarations where other.accountKey != declaration.accountKey {
                if declaration.projectsRoots.contains(where: { root in
                    other.projectsRoots.contains { self.contains(root, $0) || self.contains($0, root) }
                }) { return false }
            }
        }
        return true
    }
}

extension CostUsageTokenSnapshot {
    public func claudeAccountCost(
        for key: String, now: Date = Date(), calendar: Calendar = .current) -> CostUsageTokenSnapshot?
    {
        guard !self.daily.isEmpty, self.daily.allSatisfy({ $0.claudeAccountCosts?[key] != nil }) else { return nil }
        let entries = self.daily.compactMap { $0.claudeAccountCosts?[key] }
        var snapshot = CostUsageFetcher.tokenSnapshot(
            from: CostUsageDailyReport(
                data: entries,
                summary: CostUsageDailyReport.summary(for: entries)),
            now: now,
            historyDays: self.historyDays,
            currencyCode: self.currencyCode,
            calendar: calendar,
            historyCoverageIsEstablished: self.historyCoverageIsEstablished,
            historyScanIsPartial: self.historyScanIsPartial,
            costProvenance: .listPriceEstimate,
            historyLabel: self.historyLabel,
            updatedAt: self.updatedAt)
        snapshot.reportingPeriod = self.reportingPeriod
        return snapshot
    }
}
