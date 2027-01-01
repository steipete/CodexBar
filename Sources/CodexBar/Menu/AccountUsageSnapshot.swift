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

    /// Keep unavailable accounts in the denominator for coverage, never as fabricated quota.
    func summary(for metric: AccountUsageWindow.Metric, at date: Date) -> AccountUsageSummary {
        let readings = self.accounts.compactMap { row in
            row.state == .ready ? row.windows.first { $0.metric == metric }?.value(at: date) : nil
        }
        return AccountUsageSummary(total: self.accounts.count, readings: readings)
    }

    func displaying(_ metric: AccountUsageWindow.Metric, at date: Date) -> Self {
        Self(provider: self.provider, accounts: self.accounts.map { row in
            var copy = row
            copy.windows = row.windows.map { window in
                AccountUsageWindow(metric: window.metric, remaining: window.value(at: date), resetAt: window.resetAt)
            }
            copy.selectedMetric = metric
            return copy
        })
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
    enum State: String, Decodable {
        case ready, disabled, signIn, unavailable
    }

    let id: String
    let label: String
    let state: State
    var windows: [AccountUsageWindow]
    var cachedAt: Date?
    var selectedMetric: AccountUsageWindow.Metric?

    enum CodingKeys: String, CodingKey { case id, label, state, windows, cachedAt }

    var hasConsistentState: Bool {
        switch self.state {
        case .ready: !self.windows.isEmpty && self.cachedAt == nil
        case .disabled: self.windows.isEmpty && self.cachedAt == nil
        case .signIn, .unavailable: self.windows.isEmpty == (self.cachedAt == nil)
        }
    }

    var remaining: Double? {
        guard self.state == .ready else { return nil }
        guard let selectedMetric else { return self.windows.first?.remaining }
        return self.windows.first { $0.metric == selectedMetric }?.remaining
    }

    var status: String? {
        switch self.state {
        case .ready: self.remaining == nil ? L("No data") : nil
        case .disabled: L("Disabled")
        case .signIn: L("Expired")
        case .unavailable: L("Unavailable")
        }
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
