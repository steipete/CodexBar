import Charts
import CodexBarCore
import SwiftUI

@MainActor
struct PlanUtilizationHistoryChartMenuView: View {
    private enum Layout {
        static let chartHeight: CGFloat = 130
        static let detailHeight: CGFloat = 16
        static let emptyStateHeight: CGFloat = chartHeight + detailHeight
        static let maxPoints = 30
        static let xDomain = -0.5...(Double(maxPoints) - 0.5)
        static let maxAxisLabels = 4
        static let barWidth: CGFloat = 6
    }

    struct SeriesSelection: Hashable {
        let name: PlanUtilizationSeriesName
        let windowMinutes: Int

        var id: String {
            "\(self.name.rawValue):\(self.windowMinutes)"
        }
    }

    struct VisibleSeries: Identifiable, Equatable {
        let selection: SeriesSelection
        let title: String
        let history: PlanUtilizationSeriesHistory

        var id: String {
            self.selection.id
        }
    }

    private struct EntryPointAccumulator {
        let effectiveBoundaryDate: Date
        let displayBoundaryDate: Date
        let observedAt: Date
        let usedPercent: Double
        let hasObservedResetBoundary: Bool
    }

    private struct ResetBoundaryLattice {
        let referenceBoundaryDate: Date
        let windowInterval: TimeInterval
    }

    private struct Point: Identifiable {
        let id: Date
        let index: Int
        let date: Date
        let usedPercent: Double
        let isObserved: Bool
    }

    private struct Model {
        let points: [Point]
        let axisIndexes: [Double]
        let barColor: Color
        let trackColor: Color
    }

    let visibleSeries: [VisibleSeries]
    private let modelsBySeriesID: [String: Model]
    private let emptyModel: Model
    private let width: CGFloat
    private let onSelectSeries: ((String) -> Void)?

    @State private var selectedSeriesID: String?
    @State private var selectedPointID: Date?

    init(
        provider: UsageProvider,
        histories: [PlanUtilizationSeriesHistory],
        snapshot: UsageSnapshot? = nil,
        width: CGFloat,
        referenceDate: Date = Date(),
        initialSelectedSeriesID: String? = nil,
        onSelectSeries: ((String) -> Void)? = nil)
    {
        let visibleSeries = Self.visibleSeries(
            histories: histories,
            provider: provider,
            snapshot: snapshot)
        self.visibleSeries = visibleSeries
        self.modelsBySeriesID = Dictionary(uniqueKeysWithValues: visibleSeries.map {
            ($0.id, Self.makeModel(history: $0.history, provider: provider, referenceDate: referenceDate))
        })
        self.emptyModel = Self.makeModel(history: nil, provider: provider, referenceDate: referenceDate)
        self.width = width
        self.onSelectSeries = onSelectSeries
        self._selectedSeriesID = State(initialValue: Self.resolvedSelectedSeriesID(
            initialSelectedSeriesID,
            in: visibleSeries))
    }

    private static func resolvedSelectedSeriesID(_ preferredID: String?, in series: [VisibleSeries]) -> String? {
        guard let preferredID, series.contains(where: { $0.id == preferredID }) else { return nil }
        return preferredID
    }

    var body: some View {
        let effectiveSelectedSeries = self.visibleSeries.first(where: { $0.id == self.selectedSeriesID })
            ?? self.visibleSeries.first
        let model = effectiveSelectedSeries.flatMap { self.modelsBySeriesID[$0.id] } ?? self.emptyModel

        let picker = Picker(selection: Binding(
            get: { effectiveSelectedSeries?.id ?? "" },
            set: { newValue in
                guard self.visibleSeries.contains(where: { $0.id == newValue }) else { return }
                guard newValue != effectiveSelectedSeries?.id else { return }
                self.selectedSeriesID = newValue
                self.selectedPointID = nil
                self.onSelectSeries?(newValue)
            })) {
                ForEach(self.visibleSeries) { series in
                    Text(series.title).tag(series.id)
                }
            } label: {
                EmptyView()
            }
            .labelsHidden()

        VStack(alignment: .leading, spacing: 10) {
            if self.visibleSeries.count > 1 {
                // Four family labels exceed the native segmented control's minimum width.
                if self.visibleSeries.count > 3 {
                    picker.pickerStyle(.menu).controlSize(.small)
                } else {
                    picker.pickerStyle(.segmented)
                }
            }

            if model.points.isEmpty {
                ZStack {
                    Text(Self.emptyStateText(title: effectiveSelectedSeries?.title))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: Layout.emptyStateHeight)
            } else {
                let selected = self.selectedPointID.flatMap { id in model.points.first { $0.id == id } }
                Chart { self.utilizationChartContent(model: model, selected: selected) }
                    .chartXScale(
                        domain: Layout.xDomain,
                        range: .plotDimension(padding: ChartAxisLabelLayout.dateLabelEdgePadding))
                    .chartYAxis(.hidden)
                    .chartYScale(domain: 0...100)
                    .chartXAxis {
                        AxisMarks(values: model.axisIndexes) { value in
                            AxisGridLine().foregroundStyle(Color.clear)
                            AxisTick().foregroundStyle(Color.clear)
                            AxisValueLabel(anchor: ChartAxisLabelLayout.barCenteredAnchor) {
                                if let raw = value.as(Double.self) {
                                    let index = Int(raw.rounded())
                                    if model.points.indices.contains(index) {
                                        let label = model.points[index].date
                                            .formatted(.dateTime.month(.abbreviated).day())
                                        ChartAxisLabelLayout.dateLabel(Text(label))
                                    }
                                }
                            }
                        }
                    }
                    .chartLegend(.hidden)
                    .frame(height: Layout.chartHeight)
                    .accessibilityLabel(L("Plan utilization chart"))
                    .accessibilityValue(String(format: L("%d utilization samples"), model.points.count))
                    .chartOverlay { proxy in
                        GeometryReader { geo in
                            MouseLocationReader { location in
                                self.updateSelection(location: location, model: model, proxy: proxy, geo: geo)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                    }

                Text(Self.detailLine(point: selected ?? model.points.last))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: Layout.detailHeight, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minWidth: self.width, maxWidth: .infinity, alignment: .topLeading)
        .task(id: self.visibleSeries.map(\.id).joined(separator: ",")) {
            guard let firstVisibleSeries = self.visibleSeries.first,
                  !self.visibleSeries.contains(where: { $0.id == self.selectedSeriesID }) else { return }
            self.selectedSeriesID = firstVisibleSeries.id
            self.selectedPointID = nil
        }
        .codexBarLocalized()
    }

    nonisolated static func visibleSeries(
        histories: [PlanUtilizationSeriesHistory],
        provider: UsageProvider,
        snapshot: UsageSnapshot?) -> [VisibleSeries]
    {
        let metadata = ProviderDescriptorRegistry.metadata[provider]
        // Provider-specific by design: Antigravity pool observations have no session/weekly cadence.
        let usesObservations = provider == .antigravity && UsageStore.antigravityHistoryUsesObservations(
            snapshot: snapshot, histories: histories)
        let allowedNames = usesObservations ? nil : self.visibleSeriesNames(provider: provider, snapshot: snapshot)
        var historiesBySelection: [SeriesSelection: PlanUtilizationSeriesHistory] = [:]
        for history in histories {
            guard !history.entries.isEmpty, history.hasSupportedCadence,
                  history.name.isQuotaObservation == usesObservations else { continue }
            let effectiveName = Self.effectiveSeriesName(provider: provider, history: history)
            guard allowedNames?.contains(effectiveName) ?? true else { continue }

            let canonicalWindowMinutes = effectiveName.canonicalWindowMinutes(history.windowMinutes)
            let selection = SeriesSelection(name: effectiveName, windowMinutes: canonicalWindowMinutes)
            let entries = historiesBySelection[selection].map {
                Self.mergedEntries($0.entries + history.entries)
            } ?? history.entries
            historiesBySelection[selection] = PlanUtilizationSeriesHistory(
                name: effectiveName,
                windowMinutes: canonicalWindowMinutes,
                entries: entries)
        }

        return historiesBySelection.values
            .sorted { lhs, rhs in
                let lhsOrder = self.seriesSortOrder(lhs.name)
                let rhsOrder = self.seriesSortOrder(rhs.name)
                if lhsOrder != rhsOrder {
                    return lhsOrder < rhsOrder
                }
                if lhs.windowMinutes != rhs.windowMinutes {
                    return lhs.windowMinutes < rhs.windowMinutes
                }
                return lhs.name.rawValue < rhs.name.rawValue
            }
            .map { history in
                VisibleSeries(
                    selection: SeriesSelection(name: history.name, windowMinutes: history.windowMinutes),
                    title: self.seriesTitle(
                        name: history.name,
                        metadata: metadata,
                        windowMinutes: history.windowMinutes),
                    history: history)
            }
    }

    /// Histories recorded before duration-based classification stored a 43,200-minute Codex window
    /// under its payload slot (session for primary, weekly for secondary). Fold those into the
    /// monthly series so the chart does not split or hide the window's history.
    private nonisolated static func effectiveSeriesName(
        provider: UsageProvider,
        history: PlanUtilizationSeriesHistory) -> PlanUtilizationSeriesName
    {
        if history.name.isQuotaObservation || history.name.isAntigravityStructuredSecondary {
            return history.name
        }
        let presentation = ProviderDescriptorRegistry.descriptor(for: provider).presentation
        let normalized = presentation.normalizePlanUtilizationSeries(
            self.providerSeries(history.name),
            windowMinutes: history.windowMinutes)
        return self.historySeries(normalized)
    }

    nonisolated static func mergedEntries(
        _ entries: [PlanUtilizationHistoryEntry]) -> [PlanUtilizationHistoryEntry]
    {
        var seen: Set<PlanUtilizationHistoryEntry> = []
        return entries.filter { entry in
            seen.insert(entry).inserted
        }
    }

    private nonisolated static func visibleSeriesNames(
        provider: UsageProvider,
        snapshot: UsageSnapshot?) -> Set<PlanUtilizationSeriesName>?
    {
        guard let snapshot else { return nil }

        var names = ProviderDescriptorRegistry.descriptor(for: provider).presentation
            .planUtilizationSeries(snapshot: snapshot)
            .map { Set($0.map(self.historySeries)) }
        // Provider-specific by design: retain the shared weekly-only utilization policy; burndown shows all cadences.
        if provider == .antigravity,
           UsageStore.antigravityClaudeGPTQuotaSummarySamples(
               snapshot: snapshot, capturedAt: snapshot.updatedAt)
               .contains(where: { $0.name == .antigravityClaudeGPTWeekly })
        {
            names?.insert(.antigravityClaudeGPTWeekly)
        }
        return names
    }

    private nonisolated static func providerSeries(
        _ series: PlanUtilizationSeriesName) -> ProviderPlanUtilizationSeries
    {
        switch series {
        case .session: .session
        case .weekly: .weekly
        case .opus: .tertiary
        case .monthly: .monthly
        default: .weekly
        }
    }

    private nonisolated static func historySeries(
        _ series: ProviderPlanUtilizationSeries) -> PlanUtilizationSeriesName
    {
        switch series {
        case .session: .session
        case .weekly: .weekly
        case .tertiary: .opus
        case .monthly: .monthly
        }
    }

    private nonisolated static func makeModel(
        history: PlanUtilizationSeriesHistory?,
        provider: UsageProvider,
        referenceDate: Date) -> Model
    {
        let series = history.map { self.seriesPoints(history: $0, referenceDate: referenceDate) } ?? []
        let points = series.suffix(Layout.maxPoints).enumerated().map { offset, point in
            Point(
                id: point.id,
                index: offset,
                date: point.date,
                usedPercent: point.usedPercent,
                isObserved: point.isObserved)
        }
        let color = ProviderAccentPalette.color(for: provider)
        let barColor = Color(red: color.red, green: color.green, blue: color.blue)
        let trackColor = MenuHighlightStyle.progressTrack(false)

        return Model(
            points: points,
            axisIndexes: self.axisIndexes(points: points, windowMinutes: history?.windowMinutes ?? 0),
            barColor: barColor,
            trackColor: trackColor)
    }

    private nonisolated static func seriesPoints(
        history: PlanUtilizationSeriesHistory,
        referenceDate: Date) -> [Point]
    {
        if history.windowMinutes == 0, history.name.isQuotaObservation {
            // These are actual capture times, not inferred reset cycles. Never manufacture gaps.
            let observations = Dictionary(
                history.entries.lazy.map { ($0.capturedAt, $0.usedPercent) },
                uniquingKeysWith: { _, latest in latest })
            return observations.sorted { $0.key < $1.key }.map { date, percent in
                Point(id: date, index: 0, date: date, usedPercent: percent, isObserved: true)
            }
        }
        guard history.windowMinutes > 0 else { return [] }
        let windowInterval = Double(history.windowMinutes) * 60
        let resetBoundaryLattice = self.resetBoundaryLattice(
            entries: history.entries,
            windowMinutes: history.windowMinutes)
        var strongestObservedPointByPeriod: [Date: EntryPointAccumulator] = [:]

        for entry in history.entries {
            let candidate = self.observedPointCandidate(
                for: entry,
                windowMinutes: history.windowMinutes,
                resetBoundaryLattice: resetBoundaryLattice)

            if let existing = strongestObservedPointByPeriod[candidate.effectiveBoundaryDate],
               !self.shouldPreferObservedPoint(candidate, over: existing)
            {
                continue
            }
            strongestObservedPointByPeriod[candidate.effectiveBoundaryDate] = candidate
        }

        let buckets = strongestObservedPointByPeriod.values
            .sorted { $0.effectiveBoundaryDate < $1.effectiveBoundaryDate }
        let currentBoundary = self.currentPeriodBoundaryDate(
            for: referenceDate,
            windowMinutes: history.windowMinutes,
            resetBoundaryLattice: resetBoundaryLattice)
        var points: [Point] = []
        for (index, bucket) in buckets.enumerated() {
            points.append(Point(
                id: bucket.effectiveBoundaryDate,
                index: 0,
                date: bucket.displayBoundaryDate,
                usedPercent: bucket.usedPercent,
                isObserved: true))

            let next = buckets.dropFirst(index + 1).first?.effectiveBoundaryDate
            var cursor = bucket.effectiveBoundaryDate.addingTimeInterval(windowInterval)
            while next.map({ cursor < $0 }) ?? (cursor <= currentBoundary) {
                points.append(Point(id: cursor, index: 0, date: cursor, usedPercent: 0, isObserved: false))
                cursor = cursor.addingTimeInterval(windowInterval)
            }
        }
        return points
    }

    private nonisolated static func observedPointCandidate(
        for entry: PlanUtilizationHistoryEntry,
        windowMinutes: Int,
        resetBoundaryLattice: ResetBoundaryLattice?) -> EntryPointAccumulator
    {
        let rawResetBoundaryDate = entry.resetsAt.map(self.normalizedBoundaryDate)
        let effectiveBoundaryDate: Date = if let rawResetBoundaryDate, let resetBoundaryLattice {
            self.closestPeriodBoundaryDate(
                to: rawResetBoundaryDate,
                resetBoundaryLattice: resetBoundaryLattice)
        } else {
            self.currentPeriodBoundaryDate(
                for: entry.capturedAt,
                windowMinutes: windowMinutes,
                resetBoundaryLattice: resetBoundaryLattice)
        }
        return EntryPointAccumulator(
            effectiveBoundaryDate: effectiveBoundaryDate,
            displayBoundaryDate: rawResetBoundaryDate ?? effectiveBoundaryDate,
            observedAt: entry.capturedAt,
            usedPercent: max(0, min(100, entry.usedPercent)),
            hasObservedResetBoundary: rawResetBoundaryDate != nil)
    }

    private nonisolated static func resetBoundaryLattice(
        entries: [PlanUtilizationHistoryEntry],
        windowMinutes: Int) -> ResetBoundaryLattice?
    {
        guard let latestObservedResetBoundaryDate = entries.lazy
            .compactMap(\.resetsAt)
            .map(self.normalizedBoundaryDate)
            .max()
        else {
            return nil
        }
        return ResetBoundaryLattice(
            referenceBoundaryDate: latestObservedResetBoundaryDate,
            windowInterval: Double(windowMinutes) * 60)
    }

    private nonisolated static func normalizedBoundaryDate(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
    }

    private nonisolated static func shouldPreferObservedPoint(
        _ candidate: EntryPointAccumulator,
        over existing: EntryPointAccumulator) -> Bool
    {
        if candidate.usedPercent != existing.usedPercent {
            return candidate.usedPercent > existing.usedPercent
        }
        if candidate.hasObservedResetBoundary != existing.hasObservedResetBoundary {
            return candidate.hasObservedResetBoundary
        }
        if candidate.displayBoundaryDate != existing.displayBoundaryDate {
            return candidate.displayBoundaryDate > existing.displayBoundaryDate
        }
        return candidate.observedAt >= existing.observedAt
    }

    private nonisolated static func currentPeriodBoundaryDate(
        for referenceDate: Date,
        windowMinutes: Int,
        resetBoundaryLattice: ResetBoundaryLattice?) -> Date
    {
        if let resetBoundaryLattice {
            return self.periodBoundaryDate(
                containing: referenceDate,
                resetBoundaryLattice: resetBoundaryLattice)
        }
        return self.syntheticBoundaryDate(for: referenceDate, windowMinutes: windowMinutes)
    }

    private nonisolated static func closestPeriodBoundaryDate(
        to rawBoundaryDate: Date,
        resetBoundaryLattice: ResetBoundaryLattice) -> Date
    {
        let offset = rawBoundaryDate.timeIntervalSince(resetBoundaryLattice.referenceBoundaryDate)
        let periodOffset = (offset / resetBoundaryLattice.windowInterval).rounded()
        return resetBoundaryLattice.referenceBoundaryDate
            .addingTimeInterval(periodOffset * resetBoundaryLattice.windowInterval)
    }

    private nonisolated static func periodBoundaryDate(
        containing capturedAt: Date,
        resetBoundaryLattice: ResetBoundaryLattice) -> Date
    {
        let offset = capturedAt.timeIntervalSince(resetBoundaryLattice.referenceBoundaryDate)
        let periodOffset = ceil(offset / resetBoundaryLattice.windowInterval)
        return resetBoundaryLattice.referenceBoundaryDate
            .addingTimeInterval(periodOffset * resetBoundaryLattice.windowInterval)
    }

    private nonisolated static func syntheticBoundaryDate(for date: Date, windowMinutes: Int) -> Date {
        let bucketSeconds = Double(windowMinutes) * 60
        let bucketIndex = floor(date.timeIntervalSince1970 / bucketSeconds)
        return Date(timeIntervalSince1970: (bucketIndex + 1) * bucketSeconds)
    }

    private nonisolated static func axisIndexes(points: [Point], windowMinutes: Int) -> [Double] {
        guard !points.isEmpty else { return [] }
        let calendar = Calendar.current
        let candidateIndexes = points.indices.filter { index in
            windowMinutes > 300 || index == 0 || !calendar.isDate(
                points[index].date,
                inSameDayAs: points[index - 1].date)
        }

        let occupiedFraction = Double(points.count) / Double(Layout.maxPoints)
        let proportionalBudget = Int(ceil(Double(Layout.maxAxisLabels) * occupiedFraction))
        let labelBudget = max(1, min(Layout.maxAxisLabels, proportionalBudget, candidateIndexes.count))

        if labelBudget == 1 {
            return [Double(candidateIndexes[0])]
        }

        let step = Double(candidateIndexes.count - 1) / Double(labelBudget - 1)
        var selectedIndexes = (0..<labelBudget).map { position in
            let candidateOffset = Int((Double(position) * step).rounded())
            return candidateIndexes[candidateOffset]
        }
        let trailingLabelCutoff = Int(floor(Double(points.count) * 0.8))
        if let last = selectedIndexes.last, last >= trailingLabelCutoff {
            selectedIndexes.removeLast()
        }

        if points.count == Layout.maxPoints, let lastVisibleIndex = points.indices.last {
            selectedIndexes.append(lastVisibleIndex)
        }

        return selectedIndexes.map(Double.init)
    }

    private nonisolated static func seriesTitle(
        name: PlanUtilizationSeriesName,
        metadata: ProviderMetadata?,
        windowMinutes: Int) -> String
    {
        switch name {
        case .antigravityGemini:
            metadata?.sessionLabel ?? "Gemini"
        case .antigravityClaudeGPT:
            metadata?.weeklyLabel ?? "Claude + GPT"
        case .antigravityClaudeGPTSession:
            "\(L("Claude/GPT")) \(L("5h"))"
        case .antigravityClaudeGPTWeekly:
            L("Claude/GPT")
        case .session:
            // Provider-specific by design: Antigravity's structured session lane uses a compact 5h tab label.
            if metadata?.id == .antigravity {
                L("5h")
            } else {
                localizedSessionQuotaLabel(metadata?.sessionLabel ?? "Session", windowMinutes: windowMinutes)
            }
        case .weekly:
            // Provider-specific by design: Antigravity uses a neutral compact Weekly tab label matching Codex/Claude.
            if metadata?.id == .antigravity {
                L("Weekly")
            } else {
                L(metadata?.weeklyLabel ?? "Weekly")
            }
        case .monthly:
            metadata?.opusLabel ?? "Monthly"
        case .opus:
            metadata?.opusLabel ?? "Opus"
        default:
            self.fallbackTitle(for: name.rawValue)
        }
    }

    private nonisolated static func fallbackTitle(for rawValue: String) -> String {
        let words = rawValue
            .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .split(separator: " ")
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private nonisolated static func seriesSortOrder(_ name: PlanUtilizationSeriesName) -> Int {
        switch name {
        case .session, .antigravityGemini:
            0
        case .weekly, .antigravityClaudeGPT:
            1
        case .antigravityClaudeGPTSession, .monthly, .opus:
            2
        case .antigravityClaudeGPTWeekly:
            3
        default:
            100
        }
    }

    nonisolated static func emptyStateText(title: String?) -> String {
        if let title {
            return String(format: L("No %@ utilization data yet."), title.lowercased())
        }
        return L("No utilization data yet.")
    }

    #if DEBUG
    struct ModelSnapshot: Equatable {
        let pointCount: Int
        let axisIndexes: [Double]
        let xDomain: ClosedRange<Double>?
        let selectedSeries: String?
        let visibleSeries: [String]
        let visibleSeriesTitles: [String]
        let usedPercents: [Double]
        let pointDates: [String]
    }

    nonisolated static func _modelSnapshotForTesting(
        selectedSeriesRawValue: String? = nil,
        histories: [PlanUtilizationSeriesHistory],
        provider: UsageProvider,
        snapshot: UsageSnapshot? = nil,
        referenceDate: Date? = nil) -> ModelSnapshot
    {
        let visibleSeries = self.visibleSeries(histories: histories, provider: provider, snapshot: snapshot)
        let selectedSeries = visibleSeries.first(where: { $0.id == selectedSeriesRawValue }) ?? visibleSeries.first
        let model = self.makeModel(
            history: selectedSeries?.history,
            provider: provider,
            referenceDate: referenceDate ?? histories.flatMap(\.entries).map(\.capturedAt).max() ?? Date())
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return ModelSnapshot(
            pointCount: model.points.count,
            axisIndexes: model.axisIndexes,
            xDomain: model.points.isEmpty ? nil : Layout.xDomain,
            selectedSeries: selectedSeries?.id,
            visibleSeries: visibleSeries.map(\.id),
            visibleSeriesTitles: visibleSeries.map(\.title),
            usedPercents: model.points.map(\.usedPercent),
            pointDates: model.points.map { formatter.string(from: $0.date) })
    }

    nonisolated static func _detailLineForTesting(
        selectedSeriesRawValue: String? = nil,
        histories: [PlanUtilizationSeriesHistory],
        provider: UsageProvider,
        snapshot: UsageSnapshot? = nil,
        referenceDate: Date? = nil) -> String
    {
        let visibleSeries = self.visibleSeries(histories: histories, provider: provider, snapshot: snapshot)
        let selectedSeries = visibleSeries.first(where: { $0.id == selectedSeriesRawValue }) ?? visibleSeries.first
        let model = self.makeModel(
            history: selectedSeries?.history,
            provider: provider,
            referenceDate: referenceDate ?? histories.flatMap(\.entries).map(\.capturedAt).max() ?? Date())
        return self.detailLine(point: model.points.last)
    }

    #endif

    private func xValue(for index: Int) -> PlottableValue<Double> {
        .value(L("Series"), Double(index))
    }

    @ChartContentBuilder
    private func utilizationChartContent(model: Model, selected: Point?) -> some ChartContent {
        ForEach(model.points) { point in
            BarMark(
                x: self.xValue(for: point.index),
                yStart: .value(L("Capacity Start"), 0),
                yEnd: .value(L("Capacity End"), 100),
                width: .fixed(Layout.barWidth))
                .foregroundStyle(model.trackColor)
            BarMark(
                x: self.xValue(for: point.index),
                yStart: .value(L("Utilization Start"), 0),
                yEnd: .value(L("Utilization End"), point.usedPercent),
                width: .fixed(Layout.barWidth))
                .foregroundStyle(model.barColor)
        }
        if let selected {
            RuleMark(x: self.xValue(for: selected.index))
                .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }

    private func updateSelection(
        location: CGPoint?,
        model: Model,
        proxy: ChartProxy,
        geo: GeometryProxy)
    {
        guard let location else {
            if self.selectedPointID != nil {
                self.selectedPointID = nil
            }
            return
        }

        guard let plotAnchor = proxy.plotFrame else { return }
        let plotFrame = geo[plotAnchor]
        guard plotFrame.contains(location) else {
            if self.selectedPointID != nil {
                self.selectedPointID = nil
            }
            return
        }

        let xInPlot = location.x - plotFrame.origin.x
        guard let xValue: Double = proxy.value(atX: xInPlot) else { return }

        let best = model.points.min { abs(Double($0.index) - xValue) < abs(Double($1.index) - xValue) }

        // Stay on the last selected bar when cursor is in the gap between bars; only switch
        // selection when the cursor is over the bar's own visual body.
        if let best, let barX = proxy.position(forX: Double(best.index)) {
            guard ChartBarHoverSelection.accepts(
                distanceFromBarCenter: abs(location.x - (plotFrame.origin.x + barX)),
                barHalfWidth: Layout.barWidth / 2,
                selectableCount: model.points.count)
            else { return }
        }

        if self.selectedPointID != best?.id {
            self.selectedPointID = best?.id
        }
    }
}

extension PlanUtilizationHistoryChartMenuView {
    private nonisolated static func detailLine(point: Point?) -> String {
        guard let point else {
            return "-"
        }

        let dateLabel = self.detailDateLabel(for: point.date)

        let used = max(0, min(100, point.usedPercent))
        if !point.isObserved {
            return "\(dateLabel): -"
        }
        let usedText = used.formatted(.number.precision(.fractionLength(0...1)))
        return L("%@: %@%% used", dateLabel, usedText)
    }

    private nonisolated static func detailDateLabel(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = codexBarLocalizedLocale()
        formatter.timeZone = TimeZone.current
        formatter.setLocalizedDateFormatFromTemplate("MMM d, h:mm a")
        var rendered = formatter.string(from: date).replacingOccurrences(of: "\u{202F}", with: " ")
        let amSymbol = formatter.amSymbol ?? ""
        let pmSymbol = formatter.pmSymbol ?? ""
        if !amSymbol.isEmpty {
            rendered = rendered.replacingOccurrences(of: amSymbol, with: amSymbol.lowercased())
        }
        if !pmSymbol.isEmpty {
            rendered = rendered.replacingOccurrences(of: pmSymbol, with: pmSymbol.lowercased())
        }
        return rendered
    }
}
