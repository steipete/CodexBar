import Charts
import SwiftUI

struct DailyBarChartOverlay: View {
    let proxy: ChartProxy
    let dates: [(key: String, date: Date)]
    @Binding var selectedKey: String?
    var clearsSelectionOnExit = true

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let key = self.selectedKey,
                   let index = self.dates.firstIndex(where: { $0.key == key }),
                   let rect = self.hoverGeometry(geo: geo)?.bars[index].frame
                {
                    Rectangle()
                        .fill(Color(nsColor: .labelColor).opacity(0.1))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }
                MouseLocationReader { location in
                    Self.updateSelection(
                        location: location,
                        geometry: self.hoverGeometry(geo: geo),
                        dates: self.dates,
                        selectedKey: self.$selectedKey,
                        clearsSelectionOnExit: self.clearsSelectionOnExit)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
        }
    }

    static func updateSelection(
        location: CGPoint?,
        geometry: (plotFrame: CGRect, bars: [ChartBarHoverSelection.Bar])?,
        dates: [(key: String, date: Date)],
        selectedKey: Binding<String?>,
        clearsSelectionOnExit: Bool)
    {
        guard let location else {
            if clearsSelectionOnExit, selectedKey.wrappedValue != nil { selectedKey.wrappedValue = nil }
            return
        }
        guard let geometry,
              let selection = ChartBarHoverSelection.selection(
                  at: location,
                  plotFrame: geometry.plotFrame,
                  bars: geometry.bars)
        else { return }
        let key = dates[selection.index].key
        if selectedKey.wrappedValue != key { selectedKey.wrappedValue = key }
    }

    private func hoverGeometry(geo: GeometryProxy)
        -> (plotFrame: CGRect, bars: [ChartBarHoverSelection.Bar])?
    {
        guard let plotAnchor = self.proxy.plotFrame else { return nil }
        let plotFrame = geo[plotAnchor]
        guard let bars = ChartBarHoverSelection.calendarDayBars(
            dates: self.dates.map(\.date),
            plotFrame: plotFrame,
            position: { self.proxy.position(forX: $0) })
        else { return nil }
        return (plotFrame, bars)
    }
}
