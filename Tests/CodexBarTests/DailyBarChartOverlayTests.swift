import SwiftUI
import Testing
@testable import CodexBar

@MainActor
struct DailyBarChartOverlayTests {
    @Test
    func `hover keeps gaps and supports both exit policies`() {
        var selected: String? = "first"
        let binding = Binding(get: { selected }, set: { selected = $0 })
        let frame = CGRect(x: 0, y: 0, width: 100, height: 50)
        let bars = ChartBarHoverSelection.bars(plotFrame: frame, unitIntervals: [0...50, 50...100])
        let dates = [(key: "first", date: Date()), (key: "second", date: Date())]
        func hover(_ location: CGPoint?, clearsOnExit: Bool = true) {
            DailyBarChartOverlay.updateSelection(
                location: location,
                geometry: (frame, bars),
                dates: dates,
                selectedKey: binding,
                clearsSelectionOnExit: clearsOnExit)
        }
        hover(CGPoint(x: 75, y: 25))
        #expect(selected == "second")
        hover(CGPoint(x: 50, y: 25))
        #expect(selected == "second")
        hover(CGPoint(x: 75, y: 60))
        #expect(selected == "second")
        hover(nil, clearsOnExit: false)
        #expect(selected == "second")
        hover(nil)
        #expect(selected == nil)
    }
}
