import Foundation

extension Date {
    func relativeDescription(now: Date = .now) -> String {
        let seconds = abs(now.timeIntervalSince(self))
        if seconds < 15 {
            return L("just now")
        }
        let formatter = RelativeDateTimeFormatter()
        // The words appear within a translated sentence, so they need its language, not the one of macOS.
        formatter.locale = codexBarLocalizedResourceLocale()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: self, relativeTo: now)
    }
}
