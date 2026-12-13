import CodexBarCore
import Foundation

extension UsageMenuCardView.Model {
    static func visibleProviderDetails(
        input: Input,
        replacedRows: [String: Set<String>]) -> (sections: [ProviderDetailSection], rawTitles: [String?])
    {
        let policy = ProviderDescriptorRegistry.descriptor(for: input.provider).presentation.optionalDetails
        let hideOptional = !input.showOptionalCreditsAndExtraUsage
        if hideOptional, policy.hidesAllWithoutOptionalUsage { return ([], []) }

        // Provider-specific by design: Grok and Claude replace reset rows with the live section.
        let replacesReset = input.provider == .grok || input.provider == .claude
        let details = (input.snapshot?.details ?? []).compactMap { section -> ProviderDetailSection? in
            if let title = section.title {
                if !input.costSummaryInlineEnabled, policy.costSummaryTitles.contains(title) { return nil }
                if hideOptional, policy.hiddenTitlesWithoutOptionalUsage.contains(title) { return nil }
            }
            let labels = section.title.flatMap { replacedRows[$0] }
            guard replacesReset || labels != nil else { return section }
            let rows = section.rows.filter { row in
                labels?.contains(row.label) != true && !(replacesReset && row.label == "Limit Reset Credits")
            }
            guard !rows.isEmpty || section.chart != nil,
                  let filtered = try? ProviderDetailSection(title: section.title, rows: rows, chart: section.chart)
            else { return nil }
            // Provider-specific by design: Claude draws cloud credits separately and formats Duet deadlines.
            guard input.provider == .claude else { return filtered }
            if filtered.title == ClaudeCloudCreditsSnapshot.detailTitle { return nil }
            if filtered.title == ClaudeDuetCreditSnapshot.detailTitle {
                return Self.visibleClaudeDuetCredit(filtered, now: input.now)
            }
            return filtered
        }
        let pairs = details.flatMap { rawSection in
            let localized = input.provider == .sub2api
                ? Self.sub2APILocalizedDetails([rawSection]) : [rawSection]
            return Self.localizedProviderDetails(localized, provider: input.provider).map {
                (section: $0, rawTitle: rawSection.title)
            }
        }
        let visible = pairs.compactMap { pair -> (section: ProviderDetailSection, rawTitle: String?)? in
            guard input.hidePersonalInfo else { return pair }
            let section = pair.section
            let rows = section.rows.compactMap { row in
                try? ProviderDetailSection.Row(
                    id: row.id,
                    label: PersonalInfoRedactor.redactEmails(in: row.label, isEnabled: true) ?? row.label,
                    value: PersonalInfoRedactor.redactEmails(in: row.value, isEnabled: true) ?? row.value,
                    secondaryValue: PersonalInfoRedactor.redactEmails(
                        in: row.secondaryValue,
                        isEnabled: true),
                    progress: row.progress,
                    severity: row.severity,
                    usageValue: row.usageValue)
            }
            let chart = section.chart.flatMap { chart in
                let points = chart.points.compactMap { point in
                    try? ProviderDetailSection.Chart.Point(
                        label: PersonalInfoRedactor.redactEmails(in: point.label, isEnabled: true) ?? point.label,
                        value: point.value)
                }
                return try? ProviderDetailSection.Chart(
                    kind: chart.kind,
                    title: PersonalInfoRedactor.redactEmails(in: chart.title, isEnabled: true),
                    unit: chart.unit,
                    points: points)
            }
            let redacted = try? ProviderDetailSection(
                title: PersonalInfoRedactor.redactEmails(in: section.title, isEnabled: true),
                rows: rows,
                chart: chart)
            return redacted.map { (section: $0, rawTitle: pair.rawTitle) }
        }
        return (visible.map(\.section), visible.map(\.rawTitle))
    }

    private static func visibleClaudeDuetCredit(
        _ section: ProviderDetailSection,
        now: Date) -> ProviderDetailSection?
    {
        guard let row = section.rows.first,
              let timing = ClaudeDuetCreditSnapshot.detailTiming(in: row),
              timing.deadline > now
        else { return nil }

        let date = UsageFormatter.resetDescription(from: timing.deadline, now: now)
        guard let localizedRow = try? ProviderDetailSection.Row(
            id: row.id,
            label: row.label,
            value: row.value,
            secondaryValue: timing.expires ? L("Expires %@", date) : L("Resets %@", date),
            progress: row.progress,
            severity: row.severity,
            usageValue: row.usageValue)
        else { return nil }
        return try? ProviderDetailSection(
            title: section.title,
            rows: [localizedRow] + section.rows.dropFirst(),
            chart: section.chart)
    }
}
