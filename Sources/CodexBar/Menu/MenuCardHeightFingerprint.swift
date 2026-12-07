import CodexBarCore
import Foundation

extension UsageMenuCardView.Model {
    func heightFingerprint(section: String, additional: [String] = []) -> String {
        let notesFingerprint = MenuCardHeightFingerprint.join(self.usageNotes.map {
            MenuCardHeightFingerprint.field("note", $0)
        })
        return MenuCardHeightFingerprint.join([
            "section=\(section)",
            "provider=\(self.provider.rawValue)",
            "localization=\(codexBarLocalizationSignature())",
            MenuCardHeightFingerprint.field("name", self.providerName),
            MenuCardHeightFingerprint.field("email", self.email),
            MenuCardHeightFingerprint.field("subtitle", self.subtitleText),
            MenuCardHeightFingerprint.field("lastKnownUsage", self.lastKnownUsageText),
            "subtitleStyle=\(self.subtitleStyle.heightFingerprint)",
            MenuCardHeightFingerprint.field("plan", self.planText),
            "planEmphasized=\(self.planEmphasis.isEmphasized)",
            MenuCardHeightFingerprint.field("placeholder", self.placeholder),
            MenuCardHeightFingerprint.field("credits", self.creditsText),
            "creditsRemaining=\(self.creditsRemaining.map(String.init(describing:)) ?? "nil")",
            "creditsShowProgress=\(self.creditsShowProgress)",
            MenuCardHeightFingerprint.field("creditsHint", self.creditsHintText),
            MenuCardHeightFingerprint.field("creditsCopy", self.creditsHintCopyText),
            "limitResetCredits=\(self.limitResetCredits?.heightFingerprint ?? "")",
            "cloudCredits=\(self.cloudCredits?.heightFingerprint ?? "")",
            "metrics=\(MenuCardHeightFingerprint.join(self.metrics.map(\.heightFingerprint)))",
            "notes=\(notesFingerprint)",
            "providerDetails=\(self.providerDetails.heightFingerprint)",
            MenuCardHeightFingerprint.field("throughputSummary", self.throughput?.summaryLine),
            "throughputAction=\(self.throughput?.presentation?.action != nil)",
            MenuCardHeightFingerprint.field("throughputLimit", self.throughput?.presentation?.limitLine),
            "chartSwitch=\(self.showsChartSwitch)",
            "dashboard=\(self.inlineUsageDashboard?.heightFingerprint ?? "")",
            "providerCost=\(self.providerCost?.heightFingerprint ?? "")",
            "tokenUsage=\(self.tokenUsage?.heightFingerprint ?? "")",
            "openaiAPI=\(self.openAIAPIUsage == nil ? "0" : "1")",
        ] + additional)
    }

    static func heightFingerprintField(_ name: String, _ value: String?) -> String {
        MenuCardHeightFingerprint.field(name, value)
    }
}

extension [ProviderDetailSection] {
    fileprivate var heightFingerprint: String {
        MenuCardHeightFingerprint.join(self.map { section in
            MenuCardHeightFingerprint.join([
                MenuCardHeightFingerprint.field("title", section.title),
                MenuCardHeightFingerprint.join(section.rows.map { row in
                    MenuCardHeightFingerprint.join([
                        MenuCardHeightFingerprint.field("id", row.id),
                        MenuCardHeightFingerprint.field("label", row.label),
                        MenuCardHeightFingerprint.field("value", row.value),
                        MenuCardHeightFingerprint.field("secondary", row.secondaryValue),
                        "progress=\(row.progress == nil ? "0" : "1")",
                    ])
                }),
                section.chart.map { chart in
                    MenuCardHeightFingerprint.join([
                        chart.kind.rawValue,
                        MenuCardHeightFingerprint.field("title", chart.title),
                        MenuCardHeightFingerprint.field("unit", chart.unit),
                        "points=\(chart.points.count)",
                    ])
                } ?? "chart=nil",
            ])
        })
    }
}

private enum MenuCardHeightFingerprint {
    private static let hashSalt = UUID()

    static func join(_ values: [String]) -> String {
        values.map { "\($0.count):\($0)" }.joined(separator: "|")
    }

    static func field(_ name: String, _ value: String?) -> String {
        guard let value else {
            return "\(name)=nil"
        }
        return "\(name)=\(Self.stringShape(value))"
    }

    private static func stringShape(_ value: String) -> String {
        var hasher = Hasher()
        hasher.combine(Self.hashSalt)
        hasher.combine(value)
        let digest = String(UInt(bitPattern: hasher.finalize()), radix: 16)
        return "chars:\(value.count),utf8:\(value.utf8.count),lines:\(Self.lineCount(value)),hash:\(digest)"
    }

    private static func lineCount(_ value: String) -> Int {
        guard !value.isEmpty else { return 0 }
        return value.utf8.reduce(1) { count, byte in
            byte == 10 ? count + 1 : count
        }
    }
}

extension UsageMenuCardView.Model.SubtitleStyle {
    fileprivate var heightFingerprint: String {
        switch self {
        case .info: "info"
        case .loading: "loading"
        case .error: "error"
        }
    }
}

extension UsageMenuCardView.Model.Metric {
    fileprivate var heightFingerprint: String {
        let presentation = self.linePresentation(title: self.title)
        return MenuCardHeightFingerprint.join([
            self.id,
            self.statusText == nil ? "status=0" : "status=1",
            // The title shares horizontal space with a wrapping reset label. Track it only
            // when that label exists so ordinary percentage ticks keep the fixed-row cache.
            presentation.resetText == nil
                ? "title=fixed"
                : MenuCardHeightFingerprint.field("title", presentation.titleText),
            // Reset and meta rows may wrap to a second line, so their text
            // content (not just presence) can change the measured card height.
            MenuCardHeightFingerprint.field("reset", presentation.resetText),
            MenuCardHeightFingerprint.field("meta", presentation.metaText),
            self.detailText == nil ? "detail=0" : "detail=1",
            MenuCardHeightFingerprint.field("dailyTarget", self.dailyTargetText),
            self.pacePercent == nil ? "pace=0" : "pace=1",
            self.paceOnTop ? "paceTop=1" : "paceTop=0",
            self.cardStyle ? "card=1" : "card=0",
            "warningMarkers=\(self.warningMarkerPercents.count)",
            "workdayMarkers=\(self.workdayMarkerPercents.count)",
        ])
    }
}

extension UsageMenuCardView.Model.ProviderCostSection {
    fileprivate var heightFingerprint: String {
        MenuCardHeightFingerprint.join([
            MenuCardHeightFingerprint.field("title", self.title),
            MenuCardHeightFingerprint.field("spend", self.spendLine),
            MenuCardHeightFingerprint.field("percentLine", self.percentLine),
            MenuCardHeightFingerprint.field("personalSpend", self.personalSpendLine),
            MenuCardHeightFingerprint.field("dailyTarget", self.dailyTargetText),
            self.percentUsed == nil ? "percent=0" : "percent=1",
        ])
    }
}

extension UsageMenuCardView.Model.TokenUsageSection {
    fileprivate var heightFingerprint: String {
        MenuCardHeightFingerprint.join([
            MenuCardHeightFingerprint.field("session", self.sessionLine),
            MenuCardHeightFingerprint.field("month", self.monthLine),
            MenuCardHeightFingerprint.field("metered", self.meteredLine),
            MenuCardHeightFingerprint.field("grokBot", self.grokBotLine),
            MenuCardHeightFingerprint.field("comparisons", self.comparisonLines.joined(separator: "|")),
            MenuCardHeightFingerprint.field("hint", self.hintLine),
            MenuCardHeightFingerprint.field("error", self.errorLine),
            MenuCardHeightFingerprint.field("errorCopy", self.errorCopyText),
        ])
    }
}

extension LimitResetCreditsPresentation {
    fileprivate var heightFingerprint: String {
        MenuCardHeightFingerprint.join([
            MenuCardHeightFingerprint.field("text", self.text),
            MenuCardHeightFingerprint.field("expirySummary", self.expirySummaryText),
        ])
    }
}

extension InlineUsageDashboardModel {
    fileprivate var heightFingerprint: String {
        MenuCardHeightFingerprint.join([
            MenuCardHeightFingerprint.field("accessibility", self.accessibilityLabel),
            MenuCardHeightFingerprint.field("chartTitle", self.chartTitle),
            self.valueStyle.heightFingerprint,
            MenuCardHeightFingerprint.join(self.kpis.map(\.heightFingerprint)),
            MenuCardHeightFingerprint.join(self.points.map(\.heightFingerprint)),
            MenuCardHeightFingerprint.join(self.quotaWindows.map(\.heightFingerprint)),
            MenuCardHeightFingerprint.join(self.detailLines.map { MenuCardHeightFingerprint.field("detail", $0) }),
        ])
    }
}

extension InlineUsageDashboardModel.QuotaWindow {
    fileprivate var heightFingerprint: String {
        MenuCardHeightFingerprint.join([
            MenuCardHeightFingerprint.field("qwTitle", self.title),
            MenuCardHeightFingerprint.field("qwRange", self.range),
            MenuCardHeightFingerprint.field("qwValue", self.value),
            MenuCardHeightFingerprint.field("qwNote", self.note),
        ])
    }
}

extension InlineUsageDashboardModel.KPI {
    fileprivate var heightFingerprint: String {
        MenuCardHeightFingerprint.join([
            MenuCardHeightFingerprint.field("title", self.title),
            MenuCardHeightFingerprint.field("value", self.value),
            self.emphasis ? "1" : "0",
        ])
    }
}

extension InlineUsageDashboardModel.Point {
    fileprivate var heightFingerprint: String {
        MenuCardHeightFingerprint.join([
            self.id,
            MenuCardHeightFingerprint.field("label", self.label),
            MenuCardHeightFingerprint.field("accessibilityValue", self.accessibilityValue),
        ])
    }
}

extension InlineUsageDashboardModel.ValueStyle {
    fileprivate var heightFingerprint: String {
        switch self {
        case .currencyUSD:
            "currencyUSD"
        case let .currency(symbol):
            "currency:\(symbol)"
        case .tokens:
            "tokens"
        case .points:
            "points"
        }
    }
}
