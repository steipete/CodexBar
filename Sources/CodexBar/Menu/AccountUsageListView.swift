import CodexBarCore
import SwiftUI

struct AccountUsageListView: View {
    let group: AccountUsageGroup
    let hidePersonalInfo: Bool

    @State private var expanded: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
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
                        .accessibilityLabel(label)
                        .accessibilityValue(account.remaining
                            .map { L("%@ remaining", UsageFormatter.percentString($0)) }
                            ?? account.status ?? L("Unknown"))
                        .accessibilityHint(isExpanded ? L("Hide details") : L("Show details"))
                        if isExpanded {
                            self.details(account)
                                .padding(.leading, 32)
                                .padding(.trailing, 14)
                                .padding(.bottom, 10)
                        }
                    }
                    .background(isExpanded ? Color.primary.opacity(0.035) : Color.clear)
                    Divider().padding(.leading, 32)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ account: AccountUsageRow, label: String, isExpanded: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 10)
            Text(label)
                .truncationMode(.middle)
            Spacer(minLength: 10)
            if let value = account.remaining {
                Text(UsageFormatter.percentString(value))
                    .monospacedDigit()
                    .foregroundStyle(value <= 10 ? Color.red : value <= 25 ? Color.orange : Color.primary)
                    .fixedSize()
            } else {
                Text(account.status ?? "—")
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private func details(_ account: AccountUsageRow) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let cachedAt = account.cachedAt {
                Text(L("Cached values from %@.", cachedAt.formatted(date: .abbreviated, time: .shortened)))
                    .foregroundStyle(.secondary)
            }
            ForEach(account.windows) { window in
                VStack(spacing: 3) {
                    HStack {
                        Text(window.title).fontWeight(.medium)
                        if let reset = window.resetAt {
                            Text(L("Resets %@", UsageFormatter.resetDescription(from: reset, now: Date())))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(window.remaining.map(UsageFormatter.percentString) ?? "—").monospacedDigit()
                    }
                    if let remaining = window.remaining {
                        ProgressView(value: remaining, total: 100).controlSize(.small)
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
