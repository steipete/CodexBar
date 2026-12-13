import Foundation

enum CodexRateWindowNormalizer {
    static func normalize(
        primary: RateWindow?,
        secondary: RateWindow?)
        -> (primary: RateWindow?, secondary: RateWindow?)
    {
        let weeklyMinutes = 7 * 24 * 60
        if let primary, let secondary {
            // A second weekly window keeps its original slot, even when both are weekly.
            return primary.windowMinutes == weeklyMinutes && secondary.windowMinutes != weeklyMinutes
                ? (secondary, primary) : (primary, secondary)
        }
        let only = primary ?? secondary
        return only?.windowMinutes == weeklyMinutes ? (nil, only) : (only, nil)
    }
}
