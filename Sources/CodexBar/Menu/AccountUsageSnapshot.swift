import Foundation

/// A display-only export. It never becomes a local login or contributes to local spend.
struct AccountUsageSnapshot: Decodable, Equatable {
    let version: Int
    let updatedAt: Date
    let groups: [AccountUsageGroup]

    func isStale(at date: Date) -> Bool {
        date.timeIntervalSince(self.updatedAt) > 15 * 60
    }

    static func decode(_ data: Data, now: Date) -> Self? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard data.count <= 512 * 1024,
              let snapshot = try? decoder.decode(Self.self, from: data),
              snapshot.version == 1, snapshot.updatedAt <= now.addingTimeInterval(60),
              !snapshot.groups.isEmpty,
              Set(snapshot.groups.map(\.provider)).count == snapshot.groups.count,
              snapshot.groups.allSatisfy(\.isValid)
        else { return nil }
        return snapshot
    }

    static func load(from url: URL, now: Date = Date()) -> Self? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) <= 512 * 1024,
              let data = try? Data(contentsOf: url) else { return nil }
        return self.decode(data, now: now)
    }
}

struct AccountUsageGroup: Decodable, Equatable, Identifiable {
    enum Provider: String, Decodable {
        case codex
        case antigravity

        var name: String {
            switch self {
            case .codex: "Codex"
            case .antigravity: "Antigravity"
            }
        }

        var metrics: [AccountUsageWindow.Metric] {
            switch self {
            case .codex: [.session, .weekly, .review]
            case .antigravity: [.gemini, .claude]
            }
        }
    }

    let provider: Provider
    let accounts: [AccountUsageRow]
    var id: Provider {
        self.provider
    }

    var isValid: Bool {
        self.accounts.count <= 500 && Set(self.accounts.map(\.id)).count == self.accounts.count &&
            self.accounts.allSatisfy { row in
                !row.id.isEmpty && !row.label.isEmpty && row.label.count <= 256 &&
                    !row.label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
                    Set(row.windows.map(\.metric)).count == row.windows.count &&
                    row.windows.allSatisfy { self.provider.metrics.contains($0.metric) } &&
                    row.hasConsistentState
            }
    }

    /// A partial reading is still useful. Count each account once, even if both windows are available.
    func statusCounts(at date: Date) -> [(state: AccountUsageRow.State, count: Int)] {
        let metrics = self.provider.metrics.prefix(2)
        let counts = self.accounts.reduce(into: [AccountUsageRow.State: Int]()) { counts, row in
            let missing = row.state == .ready && !metrics.contains { row.reading(for: $0, at: date) != nil }
            counts[missing ? .unavailable : row.state, default: 0] += 1
        }
        return AccountUsageRow.State.allCases.compactMap { state in
            counts[state].map { (state, $0) }
        }
    }

    /// Keep unavailable accounts in the denominator for coverage, never as fabricated quota.
    func summary(for metric: AccountUsageWindow.Metric, at date: Date) -> AccountUsageSummary {
        let readings = self.accounts.compactMap { $0.reading(for: metric, at: date) }
        return AccountUsageSummary(total: self.accounts.count, readings: readings)
    }
}

struct AccountUsageSummary {
    let total: Int
    let readings: [Double]
    var average: Double? {
        self.readings.isEmpty ? nil : self.readings.reduce(0, +) / Double(self.readings.count)
    }

    var coverage: String {
        "\(self.readings.count)/\(self.total)"
    }

    var percent: String {
        self.average.map { "\(Int($0.rounded()))%" } ?? "—"
    }
}

struct AccountUsageRow: Decodable, Identifiable, Equatable {
    enum State: String, Decodable, CaseIterable {
        case ready, signIn, disabled, unavailable

        var title: String {
            switch self {
            case .ready: L("Live")
            case .disabled: L("Disabled")
            case .signIn: L("Expired")
            case .unavailable: L("Unavailable")
            }
        }
    }

    let id: String
    let label: String
    let state: State
    var windows: [AccountUsageWindow]
    var cachedAt: Date?

    enum CodingKeys: String, CodingKey { case id, label, state, windows, cachedAt }

    var hasConsistentState: Bool {
        switch self.state {
        case .ready: !self.windows.isEmpty && self.cachedAt == nil
        case .disabled: self.windows.isEmpty && self.cachedAt == nil
        case .signIn, .unavailable: self.windows.isEmpty == (self.cachedAt == nil)
        }
    }

    func reading(for metric: AccountUsageWindow.Metric, at date: Date) -> Double? {
        guard self.state == .ready else { return nil }
        guard let value = self.windows.first(where: { $0.metric == metric })?.value(at: date) else { return nil }
        if metric == .session, self.windows.first(where: { $0.metric == .weekly })?.value(at: date) == 0 {
            return 0
        }
        return value
    }

    var status: String? {
        self.state == .ready ? nil : self.state.title
    }
}

struct AccountUsageWindow: Decodable, Identifiable, Equatable {
    enum Metric: String, Decodable {
        case session = "Session"
        case weekly = "Weekly"
        case review = "Code review"
        case gemini = "Gemini"
        case claude = "Claude"

        var title: String {
            L(self.rawValue)
        }
    }

    let metric: Metric
    let remaining: Double?
    let resetAt: Date?
    var id: Metric {
        self.metric
    }

    var title: String {
        self.metric.title
    }

    enum CodingKeys: String, CodingKey { case metric = "title", remaining, resetAt }

    func value(at date: Date) -> Double? {
        guard let remaining, (0...100).contains(remaining), self.resetAt.map({ $0 > date }) ?? true else { return nil }
        return remaining
    }
}

struct AccountUsageListLayout {
    let rowHeight: CGFloat
    let height: CGFloat

    init(count: Int, screenHeight: CGFloat) {
        // Leave room for the switcher, both provider headings, menu actions and system margins.
        let available = max(160, screenHeight - 360)
        let headings: CGFloat = 66
        let fit = floor((available - headings) / CGFloat(max(1, count)))
        self.rowHeight = min(28, max(19, fit))
        self.height = min(available, headings + CGFloat(count) * self.rowHeight)
    }
}
