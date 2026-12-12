#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Optional, local inputs for one credit cycle. Keep drafts as entered, but never send them to Higgsfield.
package struct HiggsfieldCreditCycle: Codable, Equatable, Sendable {
    package var allowance = ""
    package var extraCredits = ""
    package var resetDate = ""

    package init() {}

    static func workspaceKey(_ workspaceID: String) -> String {
        SHA256.hash(data: Data(workspaceID.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
    }

    package static func selectedKey(environment: [String: String]) -> String? {
        HiggsfieldSession.selectedWorkspace(environment).map(self.workspaceKey)
    }

    /// The date is an exclusive local calendar boundary. Never roll it forward or infer it from billing.
    func scriptSettings(now: Date = Date(), timeZone: TimeZone = .current) -> [String: String] {
        guard let limit = Self.amount(self.allowance), limit > 0,
              let extra = Self.amount(self.extraCredits),
              let day = SettingsValue.cleaned(self.resetDate), day.utf8.count == 10,
              day.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) })
        else { return [:] }
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [4, 2, 2],
              let year = Int(parts[0]), let month = Int(parts[1]), let dayOfMonth = Int(parts[2])
        else { return [:] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(year: year, month: month, day: dayOfMonth)
        guard components.isValidDate(in: calendar), let reset = calendar.date(from: components),
              reset > now, let lastDay = calendar.date(byAdding: .day, value: 31, to: calendar.startOfDay(for: now)),
              reset <= lastDay else { return [:] }
        return [
            "CYCLE_ALLOWANCE": String(limit),
            "CYCLE_EXTRA": String(extra),
            "CYCLE_RESET": String(Int(reset.timeIntervalSince1970)),
        ]
    }

    private static func amount(_ input: String) -> Double? {
        guard let text = SettingsValue.cleaned(input),
              text.utf8.allSatisfy({ $0 == 46 || (48...57).contains($0) }),
              !text.hasSuffix("."), let value = Double(text), value.isFinite else { return nil }
        return value
    }
}

package enum HiggsfieldSettingsKey: ProviderSettingsSectionKey {
    package static let providerID = ProviderInstanceID.higgsfield
    package typealias Section = [String: HiggsfieldCreditCycle]
}

extension ProviderConfig {
    package var higgsfieldCreditCycles: HiggsfieldSettingsKey.Section {
        get { self.extensionValue(forKey: "higgsfieldCreditCycles") ?? [:] }
        set { self.setExtensionValue(newValue.isEmpty ? nil : newValue, forKey: "higgsfieldCreditCycles") }
    }
}
