import CodexBarCore
import Foundation

extension UsageMenuCardView.Model {
    static func kiroUsageNotes(input: Input) -> [String] {
        guard let method = input.snapshot?.loginMethod(for: .kiro)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !method.isEmpty else { return [] }
        return ["\(L("Auth")): \(method)"]
    }

    static func kiroPlan(snapshot: UsageSnapshot?) -> String? {
        guard let plan = snapshot?.detailRow(label: "Plan")?.value, !plan.isEmpty else { return nil }
        return plan
    }
}
