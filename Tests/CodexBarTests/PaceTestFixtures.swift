import CodexBarCore
import Foundation

func paceWindow(_ usedPercent: Double, minutes: Int?, resetsAt: Date?) -> RateWindow {
    RateWindow(usedPercent: usedPercent, windowMinutes: minutes, resetsAt: resetsAt, resetDescription: nil)
}
