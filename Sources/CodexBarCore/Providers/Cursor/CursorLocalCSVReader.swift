import Foundation

// MARK: - Cursor Local CSV Reader (tokscale compatible)

enum CursorLocalCSVReader {
    #if DEBUG
    @TaskLocal static var cacheHomeForTesting: URL?
    @TaskLocal static var observeBufferedLineBytesForTesting: (@Sendable (Int) -> Void)?
    #endif

    static func cachedCSVPaths(home: URL? = nil) -> [URL] {
        let base = self.cacheDirectory(home: home)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        return contents.filter {
            let n = $0.lastPathComponent
            return n.hasPrefix("usage") && n.hasSuffix(".csv") && !$0.path.contains("/archive/") && !n
                .hasPrefix("usage.backup")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func cacheDirectory(home: URL? = nil) -> URL {
        #if DEBUG
        if home == nil, let cacheHomeForTesting {
            return self.cacheDirectory(home: cacheHomeForTesting)
        }
        #endif
        return if let home {
            home.appendingPathComponent(".config/tokscale/cursor-cache", isDirectory: true)
        } else if let dir = ProcessInfo.processInfo.environment["TOKSCALE_CONFIG_DIR"] {
            URL(fileURLWithPath: dir).appendingPathComponent("cursor-cache", isDirectory: true)
        } else {
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/tokscale/cursor-cache", isDirectory: true)
        }
    }

    struct Row: Sendable {
        let date: Date
        let model: String
        let input: Int
        let cacheRead: Int
        let cacheWrite: Int
        let output: Int
        let totalTokens: Int?
        let cost: Double
    }

    static func parseFile(at url: URL, calendar: Calendar = .current) -> [Row] {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let source = text as NSString
        let length = source.length
        var cursor = 0
        func nextNonemptyLine() -> String? {
            while cursor < length {
                let separator = source.rangeOfCharacter(
                    from: .newlines, options: [], range: NSRange(location: cursor, length: length - cursor))
                let end = separator.location == NSNotFound ? length : separator.location
                let line = source.substring(with: NSRange(location: cursor, length: end - cursor))
                cursor = separator.location == NSNotFound ? length : NSMaxRange(separator)
                #if DEBUG
                self.observeBufferedLineBytesForTesting?(line.utf8.count)
                #endif
                if !line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            }
            return nil
        }
        guard let cols = nextNonemptyLine().map(self.parseCSVLine) else { return [] }
        let hasKind = cols.contains { $0.lowercased() == "kind" }
        struct Idx { let model: Int; let inW: Int; let inWo: Int; let read: Int; let out: Int; let cost: Int }
        // Trailing billing columns do not identify the cloud-agent schema.
        let idx = if hasKind, cols.contains(where: { $0.lowercased() == "cloud agent id" }) {
            Idx(model: 4, inW: 6, inWo: 7, read: 8, out: 9, cost: 11)
        } else if hasKind {
            Idx(model: 2, inW: 4, inWo: 5, read: 6, out: 7, cost: 9)
        } else {
            Idx(model: 1, inW: 2, inWo: 3, read: 4, out: 5, cost: 7)
        }
        let totalIdx = idx.cost - 1
        let hasTotal = cols.indices.contains(totalIdx) && cols[totalIdx].lowercased().contains("total")
        var rows: [Row] = []
        while let line = nextNonemptyLine() {
            let c = self.parseCSVLine(line)
            guard c.count > idx.cost else { continue }
            let model = c[idx.model]
            guard !model.isEmpty else { continue }
            let inW = self.parseInt(c[idx.inW])
            let input = self.parseInt(c[idx.inWo])
            let read = self.parseInt(c[idx.read])
            let out = self.parseInt(c[idx.out])
            let cost = self.parseCost(c[idx.cost])
            let totalTokens = hasTotal ? self.parseInt(c[totalIdx]) : nil
            guard let date = parseDate(c[0], calendar: calendar) else { continue }
            let write = max(0, inW - input)
            if input == 0, out == 0, read == 0, write == 0 { continue }
            rows.append(Row(
                date: date,
                model: model,
                input: input,
                cacheRead: read,
                cacheWrite: write,
                output: out,
                totalTokens: totalTokens,
                cost: cost))
        }
        return rows
    }

    static func makeDailyReport(
        from rows: [Row],
        calendar: Calendar = .current) -> CostUsageDailyReport
    {
        var byDay: [String: CostUsageDailyReport.Entry] = [:]
        var totalCost: Double = 0
        var totalTokens = 0
        for row in rows {
            let key = CostUsageLocalDay.key(from: row.date, calendar: calendar)
            let existing = byDay[key]
            // Honor the CSV's authoritative Total Tokens column when present;
            // otherwise derive from component columns.
            let tot = row.totalTokens ?? (row.input + row.output + row.cacheRead + row.cacheWrite)
            var bds = existing?.modelBreakdowns ?? []
            if let i = bds.firstIndex(where: { $0.modelName == row.model }) {
                let b = bds[i]
                bds[i] = CostUsageDailyReport.ModelBreakdown(
                    modelName: b.modelName,
                    costUSD: (b.costUSD ?? 0) + row.cost,
                    totalTokens: (b.totalTokens ?? 0) + tot,
                    requestCount: (b.requestCount ?? 0) + 1)
            } else {
                bds.append(CostUsageDailyReport.ModelBreakdown(
                    modelName: row.model,
                    costUSD: row.cost,
                    totalTokens: tot,
                    requestCount: 1))
            }
            byDay[key] = CostUsageDailyReport.Entry(
                date: key,
                inputTokens: (existing?.inputTokens ?? 0) + row.input,
                outputTokens: (existing?.outputTokens ?? 0) + row.output,
                cacheReadTokens: (existing?.cacheReadTokens ?? 0) + row.cacheRead,
                cacheCreationTokens: (existing?.cacheCreationTokens ?? 0) + row.cacheWrite,
                totalTokens: (existing?.totalTokens ?? 0) + tot,
                requestCount: (existing?.requestCount ?? 0) + 1,
                costUSD: (existing?.costUSD ?? 0) + row.cost,
                modelsUsed: nil,
                modelBreakdowns: bds)
            totalCost += row.cost
            totalTokens += tot
        }
        let sorted = byDay.values.sorted { $0.date < $1.date }
        let summary: CostUsageDailyReport.Summary? = sorted.isEmpty ? nil : .init(
            totalInputTokens: nil,
            totalOutputTokens: nil,
            totalTokens: totalTokens,
            totalCostUSD: totalCost)
        return CostUsageDailyReport(data: sorted, summary: summary)
    }

    private static func parseCSVLine(_ line: String) -> [String] {
        var cols: [String] = []
        var cur = ""
        var q = false
        for ch in line {
            if ch == "\"" { q.toggle() } else if ch == ",", !q {
                cols.append(cur); cur = ""
            } else { cur.append(ch) }
        }
        cols.append(cur)
        return cols
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\"\"", with: "\"") }
    }

    private static func parseInt(_ s: String) -> Int {
        Int(s.replacingOccurrences(of: ",", with: "")) ?? 0
    }

    private static func parseCost(_ t: String) -> Double {
        if t.isEmpty || t == "-" || t.lowercased() == "included" || t.lowercased() == "nan" { return 0 }
        return Double(t.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")) ?? 0
    }

    private static func parseDate(_ t: String, calendar: Calendar) -> Date? {
        if let d = ISO8601DateParser.parse(t) { return d }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            df.dateFormat = fmt
            if let d = df.date(from: t) {
                if fmt == "yyyy-MM-dd" {
                    // Keep date-only rows in the configured calendar's day (noon in that calendar),
                    // so UTC+13/14 users don't see the row shifted to the next local day.
                    var utcCal = Calendar(identifier: .gregorian)
                    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
                    var targetComps = utcCal.dateComponents([.year, .month, .day], from: d)
                    targetComps.hour = 12
                    return calendar.date(from: targetComps) ?? d
                }
                return d
            }
        }
        return nil
    }
}
