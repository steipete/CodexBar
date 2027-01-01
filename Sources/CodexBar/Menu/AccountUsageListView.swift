import CodexBarCore
import SwiftUI

extension AccountUsageWindow.Metric {
    var tint: Color {
        switch self {
        case .session, .gemini: .blue
        case .weekly, .claude: .purple
        case .review: .secondary
        }
    }
}

struct AccountUsageListView: View {
    static let columnWidth: CGFloat = 62
    let rowHeight: CGFloat
    let group: AccountUsageGroup
    let hidePersonalInfo: Bool
    let now: Date
    let stale: Bool

    @State private var expanded: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(self.group.accounts.enumerated()), id: \.element.id) { index, account in
                    let label = PersonalInfoRedactor.redactAccountLabel(
                        account.label,
                        isEnabled: self.hidePersonalInfo,
                        ordinal: .init(index + 1))
                    let isExpanded = self.expanded.contains(account.id)
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(self.reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                if isExpanded {
                                    self.expanded.remove(account.id)
                                } else {
                                    self.expanded.insert(account.id)
                                }
                            }
                        } label: {
                            self.header(account, label: label, isExpanded: isExpanded)
                        }
                        .buttonStyle(.plain)
                        .help(label)
                        .accessibilityLabel(label)
                        .accessibilityValue(self.accessibilityValue(account))
                        .accessibilityHint(isExpanded ? L("Hide details") : L("Show details"))
                        if isExpanded {
                            self.details(account)
                                .padding(.leading, 32)
                                .padding(.trailing, 14)
                                .padding(.bottom, 10)
                        }
                    }
                    .background(isExpanded ? Color.primary.opacity(0.035) : Color.clear)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ account: AccountUsageRow, label: String, isExpanded: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 10)
            Text(label)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if let status = account.status {
                Text(status)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            } else {
                ForEach(self.group.provider.metrics.prefix(2), id: \.self) { metric in
                    self.gauge(metric, value: self.stale ? nil : account.reading(for: metric, at: self.now))
                }
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: self.rowHeight)
        .contentShape(Rectangle())
    }

    private func gauge(_ metric: AccountUsageWindow.Metric, value: Double?) -> some View {
        Text(value.map(UsageFormatter.percentString) ?? "—")
            .font(.caption.monospacedDigit().weight(.medium))
            .frame(width: Self.columnWidth, height: min(20, self.rowHeight - 3))
            .background(alignment: .leading) {
                if let value {
                    metric.tint.opacity(0.26).frame(width: Self.columnWidth * value / 100)
                }
            }
            .background(.primary.opacity(0.065))
            .clipShape(.rect(cornerRadius: 4))
    }

    private func accessibilityValue(_ account: AccountUsageRow) -> String {
        if let status = account.status { return status }
        if self.stale { return L("stale data") }
        return self.group.provider.metrics.prefix(2).map { metric in
            let reading = account.reading(for: metric, at: self.now)
                .map { L("%@ remaining", UsageFormatter.percentString($0)) } ?? L("Unavailable")
            return metric.title + " " + reading
        }.joined(separator: ", ")
    }

    private func details(_ account: AccountUsageRow) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if self.stale { Text(L("stale data")).foregroundStyle(.secondary) }
            if let cachedAt = account.cachedAt {
                Text(L("Cached values from %@.", cachedAt.formatted(date: .abbreviated, time: .shortened)))
                    .foregroundStyle(.secondary)
            }
            ForEach(account.windows) { window in
                let value = account.state == .ready
                    ? account.reading(for: window.metric, at: self.now) : window.value(at: self.now)
                VStack(spacing: 3) {
                    HStack {
                        Text(window.title).fontWeight(.medium)
                        if let reset = window.resetAt {
                            Text(L("Resets %@", UsageFormatter.resetDescription(from: reset, now: self.now)))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(value.map(UsageFormatter.percentString) ?? "—").monospacedDigit()
                    }
                    if let remaining = value, account.cachedAt == nil, !self.stale {
                        ProgressView(value: remaining, total: 100).controlSize(.small).tint(window.metric.tint)
                    }
                }
            }
            if account.state == .signIn, self.group.provider == .codex {
                Text(L("Codex session expired. Sign in again.")).foregroundStyle(.secondary)
            } else if let status = account.status {
                Text(status).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
