import CodexBarCore
import Foundation

extension SettingsStore {
    private static let quotaBurndownSelectedSeriesKey = "quotaBurndownSelectedSeriesByProvider"
    private static let planUtilizationSelectedSeriesKey = "planUtilizationSelectedSeriesByProvider"

    /// Local presentation state remembering the last selected burndown tab per provider.
    func selectedQuotaBurndownSeriesID(for provider: UsageProvider) -> String? {
        self.persistedPlanUsageSeriesID(for: provider, key: Self.quotaBurndownSelectedSeriesKey)
    }

    func setSelectedQuotaBurndownSeriesID(_ seriesID: String?, for provider: UsageProvider) {
        self.setPersistedPlanUsageSeriesID(seriesID, for: provider, key: Self.quotaBurndownSelectedSeriesKey)
    }

    /// Local presentation state remembering the last selected plan utilization history tab per provider.
    func selectedPlanUtilizationSeriesID(for provider: UsageProvider) -> String? {
        self.persistedPlanUsageSeriesID(for: provider, key: Self.planUtilizationSelectedSeriesKey)
    }

    func setSelectedPlanUtilizationSeriesID(_ seriesID: String?, for provider: UsageProvider) {
        self.setPersistedPlanUsageSeriesID(seriesID, for: provider, key: Self.planUtilizationSelectedSeriesKey)
    }

    private func persistedPlanUsageSeriesID(for provider: UsageProvider, key: String) -> String? {
        guard let stored = self.userDefaults.dictionary(forKey: key),
              let raw = stored[provider.rawValue] as? String
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func setPersistedPlanUsageSeriesID(_ seriesID: String?, for provider: UsageProvider, key: String) {
        var stored: [String: String] = [:]
        if let existing = self.userDefaults.dictionary(forKey: key) {
            for (existingKey, value) in existing {
                guard let stringValue = value as? String else { continue }
                let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    stored[existingKey] = trimmed
                }
            }
        }
        let normalized = seriesID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalized, !normalized.isEmpty {
            stored[provider.rawValue] = normalized
        } else {
            stored.removeValue(forKey: provider.rawValue)
        }
        if stored.isEmpty {
            self.userDefaults.removeObject(forKey: key)
        } else {
            self.userDefaults.set(stored, forKey: key)
        }
    }
}
