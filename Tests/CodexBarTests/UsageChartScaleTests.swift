import CodexBarCore
import Testing

struct UsageChartScaleTests {
    @Test
    func `sub dollar maximum fills the chart`() {
        let scale = UsageChartScale(values: [0.10, 0.25, 0.50])

        #expect(scale.maximum == 0.50)
        #expect(scale.fraction(for: 0.50) == 1)
        #expect(scale.fraction(for: 0.25) == 0.5)
    }

    @Test
    func `scale ignores invalid and nonpositive values`() {
        let scale = UsageChartScale(values: [.nan, .infinity, -10, 0, 4])

        #expect(scale.maximum == 4)
        #expect(scale.fraction(for: .nan) == 0)
        #expect(scale.fraction(for: -1) == 0)
        #expect(scale.fraction(for: 8) == 1)
    }

    /// Synthetic month: mostly small days, a few busier ones, and one runaway day.
    private static let spikyMonth: [Double] = Array(repeating: 100, count: 20)
        + [250, 300, 350, 400, 450, 500, 600, 750, 900, 2400]

    @Test
    func `capping a spike keeps ordinary days proportional and the true peak`() {
        let scale = UsageChartScale(values: Self.spikyMonth, capsSpikes: true)

        #expect(scale.maximum == 2400)
        #expect(scale.ordinaryMaximum == 900)
        #expect(scale.isCapped(2400))
        #expect(!scale.isCapped(900))
        #expect(scale.fraction(for: 2400) == 1)
        #expect(abs(scale.fraction(for: 900) - 0.7) < 1e-9)
        #expect(abs(scale.fraction(for: 600) - 2 * scale.fraction(for: 300)) < 1e-9)
    }

    @Test
    func `days close to zero stay low beside a huge spike`() {
        let scale = UsageChartScale(values: [1, 2, 1, 3, 2, 1, 2, 3, 3000], capsSpikes: true)

        #expect(scale.ordinaryMaximum == 3)
        #expect(abs(scale.fraction(for: 3) - 0.1) < 1e-9)
        #expect(scale.fraction(for: 0) == 0)
    }

    @Test
    func `different spikes keep different heights above ordinary days`() {
        let values = Array(repeating: 100.0, count: 20) + [1200, 2400]
        let scale = UsageChartScale(values: values, capsSpikes: true)

        #expect(scale.fraction(for: 2400) == 1)
        #expect(scale.fraction(for: 1200) < 1)
        #expect(scale.fraction(for: 1200) > scale.fraction(for: 100))
    }

    @Test
    func `small changes stay ordinary beside a real spike`() {
        let values = Array(repeating: 100.0, count: 27) + [105, 110, 4500]
        let scale = UsageChartScale(values: values, capsSpikes: true)

        #expect(scale.ordinaryMaximum == 110)
        #expect(!scale.isCapped(105))
        #expect(!scale.isCapped(110))
        #expect(scale.isCapped(4500))
        #expect(abs(scale.fraction(for: 110) - 1.1 * scale.fraction(for: 100)) < 1e-9)
    }

    @Test
    func `regular heavy days stay ordinary beside a far larger one`() {
        let values = Array(repeating: 50.0, count: 25) + [900, 900, 900, 900, 9000]
        let scale = UsageChartScale(values: values, capsSpikes: true)

        #expect(scale.ordinaryMaximum == 900)
        #expect(scale.isCapped(9000))
    }

    @Test
    func `values only initializer stays usable as a function`() {
        let makeScale: ([Double]) -> UsageChartScale = UsageChartScale.init(values:)

        #expect(makeScale(Self.spikyMonth) == UsageChartScale(values: Self.spikyMonth, capsSpikes: false))
    }

    @Test
    func `spikes stay linear unless capping is requested`() {
        let scale = UsageChartScale(values: Self.spikyMonth)

        #expect(scale.ordinaryMaximum == nil)
        #expect(!scale.isCapped(2400))
        #expect(scale.fraction(for: 600) == 0.25)
    }

    @Test(arguments: [
        [],
        [1, 2, 900],
        Array(repeating: 50, count: 30),
        (1...30).map { Double($0) * 30 },
        Array(repeating: 50, count: 29) + [60],
        Array(repeating: 50, count: 25) + Array(repeating: 900, count: 5),
    ] as [[Double]])
    func `histories without a rare extreme spike keep the linear scale`(values: [Double]) {
        #expect(UsageChartScale(values: values, capsSpikes: true) == UsageChartScale(values: values))
    }
}
