import Foundation

public struct UsageChartScale: Equatable, Sendable {
    /// Most of the chart height ordinary days may use while a spike is capped.
    private static let maximumOrdinaryFraction = 0.7
    /// Room kept between ordinary days and any capped spike, so its tip stays visible.
    private static let minimumSpikeGap = 0.15

    /// The true peak, including capped spikes, so labels never understate it.
    public let maximum: Double
    /// The tallest ordinary value while spikes are capped. Nil keeps the plain linear scale.
    public let ordinaryMaximum: Double?

    public init(values: [Double]) {
        self.init(values: values, capsSpikes: false)
    }

    public init(values: [Double], capsSpikes: Bool) {
        let positive = values.filter { $0.isFinite && $0 > 0 }
        self.maximum = positive.max() ?? 0
        self.ordinaryMaximum = capsSpikes ? Self.ordinaryMaximum(sorted: positive.sorted()) : nil
    }

    public func isCapped(_ value: Double) -> Bool {
        guard let ordinaryMaximum, value.isFinite else { return false }
        return value > ordinaryMaximum
    }

    public func fraction(for value: Double) -> Double {
        guard self.maximum > 0, value.isFinite, value > 0 else { return 0 }
        guard let ordinaryMaximum else { return min(value / self.maximum, 1) }
        let ordinaryFraction = self.ordinaryFraction(ordinaryMaximum)
        // Ordinary days share one linear scale, so their relative heights stay exact.
        guard value > ordinaryMaximum else { return value / ordinaryMaximum * ordinaryFraction }
        return min(1, max(cbrt(value / self.maximum), ordinaryFraction + Self.minimumSpikeGap))
    }

    /// The cube root lifts ordinary days without hiding how far away the spike is: days close to zero stay low.
    private func ordinaryFraction(_ ordinaryMaximum: Double) -> Double {
        min(Self.maximumOrdinaryFraction, cbrt(ordinaryMaximum / self.maximum))
    }

    /// Caps only rare values far outside the usual range (Tukey's outer fence) that are also at least twice
    /// the tallest ordinary value, so small changes never count as spikes. Steady, growing, and frequently
    /// heavy histories keep the linear scale.
    private static func ordinaryMaximum(sorted: [Double]) -> Double? {
        guard sorted.count >= 5 else { return nil }
        let lower = Self.quantile(0.25, sorted: sorted)
        let upper = Self.quantile(0.75, sorted: sorted)
        let fence = upper + 3 * (upper - lower)
        let rarest = sorted.count - max(1, sorted.count / 10)
        let firstSpike = (rarest..<sorted.count).first { sorted[$0] > fence && sorted[$0] / 2 >= sorted[$0 - 1] }
        return firstSpike.map { sorted[$0 - 1] }
    }

    private static func quantile(_ quantile: Double, sorted: [Double]) -> Double {
        let position = quantile * Double(sorted.count - 1)
        let index = Int(position)
        let next = min(index + 1, sorted.count - 1)
        return sorted[index] + (sorted[next] - sorted[index]) * (position - Double(index))
    }
}
