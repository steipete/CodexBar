import CodexBarCore
import Foundation

struct QuotaBurndownModel: Equatable, Sendable {
    private static let resetEquivalenceTolerance: TimeInterval = 2 * 60

    struct Sample: Equatable, Sendable {
        let date: Date
        let remainingPercent: Double
    }

    let start: Date
    let reset: Date
    let samples: [Sample]
    let ideal: [Sample]

    init?(
        history: PlanUtilizationSeriesHistory,
        window: RateWindow,
        now: Date,
        usageDecreaseTolerance: Double = 0)
    {
        guard window.usedPercent.isFinite,
              !window.isSyntheticPlaceholder,
              let windowMinutes = window.windowMinutes,
              windowMinutes > 0,
              let reset = window.resetsAt,
              reset.timeIntervalSinceReferenceDate.isFinite,
              now.timeIntervalSinceReferenceDate.isFinite
        else { return nil }

        let duration = Double(windowMinutes) * 60
        guard duration.isFinite, duration > 0 else { return nil }

        let start = reset.addingTimeInterval(-duration)
        guard start.timeIntervalSinceReferenceDate.isFinite,
              start <= now,
              now < reset
        else { return nil }

        let historicalSamples = history.entries.filter { entry in
            guard entry.capturedAt >= start,
                  entry.capturedAt <= now,
                  entry.capturedAt.timeIntervalSinceReferenceDate.isFinite,
                  entry.usedPercent.isFinite,
                  entry.resetsAt.map({
                      abs($0.timeIntervalSince(reset)) <= Self.resetEquivalenceTolerance
                  }) ?? true
            else { return false }
            return true
        }

        var currentSegment: [PlanUtilizationHistoryEntry] = []
        for sample in historicalSamples + [.init(capturedAt: now, usedPercent: window.usedPercent, resetsAt: reset)] {
            if let last = currentSegment.last {
                if sample.capturedAt == last.capturedAt {
                    currentSegment[currentSegment.count - 1] = sample
                    continue
                }
                let tolerance = sample.resetsAt != nil && sample.resetsAt == last.resetsAt
                    ? usageDecreaseTolerance : 0
                if last.usedPercent - sample.usedPercent > tolerance {
                    currentSegment.removeAll(keepingCapacity: true)
                }
            }
            currentSegment.append(sample)
        }

        self.start = start
        self.reset = reset
        self.samples = currentSegment.map { sample in
            Sample(
                date: sample.capturedAt,
                remainingPercent: (100 - sample.usedPercent).clamped(to: 0...100))
        }
        self.ideal = [
            Sample(date: start, remainingPercent: 100),
            Sample(date: reset, remainingPercent: 0),
        ]
    }
}
