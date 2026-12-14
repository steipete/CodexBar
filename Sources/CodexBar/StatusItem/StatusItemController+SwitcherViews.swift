import AppKit
import CodexBarCore
import QuartzCore

enum ProviderSwitcherSelection: Hashable {
    case overview
    case provider(ProviderInstanceID)
}

final class ProviderSwitcherView: NSView {
    private struct Segment {
        let selection: ProviderSwitcherSelection
        let image: NSImage?
        let title: String
    }

    fileprivate struct QuotaIndicator {
        let track: NSView
        let fill: NSView
        var fillWidthConstraint: NSLayoutConstraint
        var fillRatio: CGFloat
    }

    private let segments: [Segment]
    private let onSelect: (ProviderSwitcherSelection) -> Void
    private let weeklyRemainingProvider: (ProviderInstanceID) -> Double?
    private var buttons: [NSButton] = []
    private var quotaIndicators: [ObjectIdentifier: QuotaIndicator] = [:]
    private var hoverTrackingArea: NSTrackingArea?
    private var desiredWidths: [CGFloat] = []
    private let selectedBackground = NSColor.controlAccentColor.cgColor
    private let unselectedBackground = NSColor.clear.cgColor
    private let selectedTextColor = NSColor.white
    private let unselectedTextColor = NSColor.secondaryLabelColor
    private let stackedIcons: Bool
    private let rowCount: Int
    private let rowSpacing: CGFloat
    private let rowHeight: CGFloat
    private let preferredWidth: CGFloat
    private var hoveredButtonTag: Int?
    private var pressedButtonTag: Int?
    private var selectedSegmentIndex: Int?
    private static let minimumGap: CGFloat = 1
    private static let quotaIndicatorHeight: CGFloat = 2
    private static let quotaIndicatorBottomInset: CGFloat = 2
    private static let quotaIndicatorHorizontalInset: CGFloat = 8

    var providerIDs: [ProviderInstanceID] {
        self.segments.compactMap(\.selection.instanceID)
    }

    init(
        providers: [UsageProvider],
        pluginProviders: [UserProviderPlugin] = [],
        providerOrder: [ProviderInstanceID]? = nil,
        selected: ProviderSwitcherSelection?,
        includesOverview: Bool,
        width: CGFloat,
        showsIcons: Bool,
        iconProvider: (UsageProvider) -> NSImage,
        pluginIconProvider: (UserProviderPlugin) -> NSImage = { _ in NSImage() },
        weeklyRemainingProvider: @escaping (ProviderInstanceID) -> Double?,
        onSelect: @escaping (ProviderSwitcherSelection) -> Void)
    {
        var segments = providers.map { provider in
            let fullTitle = ProviderDescriptorRegistry.descriptor(for: provider).metadata.displayName
            let icon = showsIcons ? iconProvider(provider) : nil
            icon?.isTemplate = true
            // Avoid any resampling: we ship exact 16pt/32px assets for crisp rendering.
            icon?.size = NSSize(width: 16, height: 16)
            return Segment(
                selection: .provider(provider.instanceID),
                image: icon,
                title: fullTitle)
        }
        segments.append(contentsOf: pluginProviders.map { plugin in
            Segment(
                selection: .provider(plugin.manifest.id),
                image: showsIcons ? Self.pluginSwitcherImage(plugin, iconProvider: pluginIconProvider) : nil,
                title: plugin.manifest.name)
        })
        if let providerOrder {
            let bySelection = Dictionary(segments.map { ($0.selection, $0) }, uniquingKeysWith: { first, _ in first })
            segments = providerOrder.compactMap { bySelection[.provider($0)] }
        }
        if includesOverview {
            let overviewIcon = showsIcons ? Self.overviewIcon() : nil
            overviewIcon?.isTemplate = true
            overviewIcon?.size = NSSize(width: 16, height: 16)
            segments.insert(
                Segment(
                    selection: .overview,
                    image: overviewIcon,
                    title: L("Overview")),
                at: 0)
        }
        self.segments = segments
        self.onSelect = onSelect
        self.weeklyRemainingProvider = weeklyRemainingProvider
        self.stackedIcons = showsIcons && self.segments.count > 3
        self.rowCount = Self.switcherRowCount(width: width, count: segments.count, stackedIcons: self.stackedIcons)
        self.rowSpacing = self.stackedIcons ? 4 : 2
        self.rowHeight = Self.switcherButtonHeight(stackedIcons: self.stackedIcons, rowCount: self.rowCount)
        let height: CGFloat = self.rowHeight * CGFloat(self.rowCount)
            + self.rowSpacing * CGFloat(max(0, self.rowCount - 1))
        self.preferredWidth = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        self.wantsLayer = true
        self.layer?.masksToBounds = false

        for (index, segment) in self.segments.enumerated() {
            let button: NSButton
            if self.stackedIcons, let image = segment.image {
                let stacked = StackedToggleButton(
                    title: segment.title,
                    image: image,
                    target: self,
                    action: #selector(self.handleSelection(_:)))
                if self.rowCount >= 4 {
                    stacked.setTitleFontSize(NSFont.smallSystemFontSize - 3)
                }
                button = stacked
            } else if let image = segment.image {
                button = InlineIconToggleButton(
                    title: segment.title,
                    image: image,
                    target: self,
                    action: #selector(self.handleSelection(_:)))
            } else {
                button = PaddedToggleButton(
                    title: segment.title,
                    target: self,
                    action: #selector(self.handleSelection(_:)))
            }
            button.tag = index
            if !showsIcons {
                button.image = nil
                button.imagePosition = .noImage
            }

            button.bezelStyle = .regularSquare
            button.isBordered = false
            button.controlSize = .small
            button.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            button.setButtonType(.toggle)
            button.contentTintColor = self.unselectedTextColor
            button.alignment = .center
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            button.state = (selected == segment.selection) ? .on : .off
            button.toolTip = nil
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: self.rowHeight).isActive = true
            self.buttons.append(button)
            self.addSubview(button)
            self.addQuotaIndicator(
                to: button,
                selection: segment.selection,
                remainingPercent: self.remainingPercent(for: segment.selection))
        }
        self.selectedSegmentIndex = selected.flatMap { selected in
            self.segments.firstIndex { $0.selection == selected }
        }

        self.applyLayout()
        if width > 0 {
            self.frame.size.width = width
        }
        self.updateButtonStyles()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.updateButtonStyles()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window = self.window {
            window.acceptsMouseMovedEvents = true
        } else if self.hoveredButtonTag != nil {
            self.hoveredButtonTag = nil
            self.updateButtonStyles()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()

        if let hoverTrackingArea {
            self.removeTrackingArea(hoverTrackingArea)
        }

        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [
                .activeAlways,
                .inVisibleRect,
                .mouseEnteredAndExited,
                .mouseMoved,
            ],
            owner: self,
            userInfo: nil)
        self.addTrackingArea(trackingArea)
        self.hoverTrackingArea = trackingArea
    }

    override func mouseMoved(with event: NSEvent) {
        let location = self.convert(event.locationInWindow, from: nil)
        let hoveredTag = self.button(at: location)?.tag
        guard hoveredTag != self.hoveredButtonTag else { return }
        self.hoveredButtonTag = hoveredTag
        self.updateButtonStyles()
    }

    override func mouseExited(with event: NSEvent) {
        guard self.hoveredButtonTag != nil else { return }
        self.hoveredButtonTag = nil
        self.updateButtonStyles()
    }

    // MARK: - Click handling

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        // NSMenu's tracking run loop occasionally drops NSButton target-action dispatch when the
        // menu is rebuilt under the cursor (e.g. after switching back from a provider tab to
        // Overview). The overrides in this section hit-test the parent view, then drive
        // selection from mouseDown/mouseUp here so the click never has to round-trip through
        // NSButton's tracking loop. See issue #867.
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Route child hits through the parent instead of entering NSButton's tracking loop.
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        _ = self.handleMenuTrackingMouseDown(event)
    }

    override func mouseUp(with event: NSEvent) {
        _ = self.handleMenuTrackingMouseUp(event)
    }

    @discardableResult
    func handleMenuTrackingMouseDown(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown else { return false }
        let location = self.locationInView(for: event)
        guard let pressedTag = self.button(at: location)?.tag,
              self.segments.indices.contains(pressedTag)
        else {
            return false
        }
        self.pressedButtonTag = pressedTag
        return true
    }

    @discardableResult
    func handleMenuTrackingMouseUp(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseUp else { return false }
        defer { self.pressedButtonTag = nil }
        guard let pressedTag = self.pressedButtonTag else { return false }
        let location = self.locationInView(for: event)
        guard let releasedTag = self.button(at: location)?.tag,
              releasedTag == pressedTag
        else {
            return true
        }
        // Commit only after the matching release. The controller schedules structural menu
        // replacement after this callback returns so AppKit can finish the tracking transaction.
        self.applySelection(at: pressedTag)
        return true
    }

    private func locationInView(for event: NSEvent) -> NSPoint {
        guard let eventWindow = event.window,
              let viewWindow = self.window,
              eventWindow !== viewWindow
        else {
            return self.convert(event.locationInWindow, from: nil)
        }
        let screenLocation = eventWindow.convertPoint(toScreen: event.locationInWindow)
        return self.convert(viewWindow.convertPoint(fromScreen: screenLocation), from: nil)
    }

    func handleKeyboardSelection(at index: Int) -> Bool {
        guard self.segments.indices.contains(index) else { return false }
        self.applySelection(at: index)
        return true
    }

    private func applySelection(at index: Int) {
        let selection = self.segments[index].selection
        let changed = self.selectedSegmentIndex != index
        self.updateSelection(selection)
        if changed { self.onSelect(selection) }
    }

    private func applyLayout() {
        guard !self.buttons.isEmpty else { return }
        let columns = Self.layoutCount(for: self.buttons.count, rows: self.rowCount)
        if !self.stackedIcons || self.rowCount == 1 {
            self.desiredWidths = self.buttons.map(Self.maxToggleWidth(for:))
        }
        let requiredWidth = self.stackedIcons ? nil : self.desiredWidths.max()
        let (outerPadding, maxAllowedWidth) = Self.switcherLayoutMetrics(
            for: self.preferredWidth,
            count: columns,
            requiredSegmentWidth: requiredWidth)
        let widths: [CGFloat]
        if self.stackedIcons, self.rowCount == 1 {
            widths = self.applyNonUniformSegmentWidths(outerPadding: outerPadding)
        } else {
            let uniformWidth = self.applyUniformSegmentWidth(
                requiredWidth: requiredWidth,
                maxAllowedWidth: maxAllowedWidth)
            if self.rowCount > 1 {
                self.applyMultiRowLayout(columns: columns, outerPadding: outerPadding, uniformWidth: uniformWidth)
                return
            }
            widths = uniformWidth > 0 ? Array(repeating: uniformWidth, count: self.buttons.count) : []
        }

        if self.buttons.count == 2 || self.buttons.count == 3 {
            var constraints: [NSLayoutConstraint] = []
            for (index, button) in self.buttons.enumerated() {
                if index == 0 {
                    constraints.append(button.leadingAnchor.constraint(
                        equalTo: self.leadingAnchor,
                        constant: outerPadding))
                } else if index == self.buttons.count - 1 {
                    constraints.append(button.trailingAnchor.constraint(
                        equalTo: self.trailingAnchor,
                        constant: -outerPadding))
                } else {
                    constraints.append(button.centerXAnchor.constraint(equalTo: self.centerXAnchor))
                }
                constraints.append(button.centerYAnchor.constraint(equalTo: self.centerYAnchor))
            }
            for (left, right) in zip(self.buttons, self.buttons.dropFirst()) {
                let gap = right.leadingAnchor.constraint(
                    greaterThanOrEqualTo: left.trailingAnchor,
                    constant: Self.minimumGap)
                gap.priority = .defaultHigh
                constraints.append(gap)
            }
            NSLayoutConstraint.activate(constraints)
            return
        }

        if self.buttons.count >= 4 {
            let widths = widths.isEmpty ? self.buttons.map { ceil($0.fittingSize.width) } : widths
            let layoutWidth = self.preferredWidth > 0 ? self.preferredWidth : self.bounds.width
            let availableWidth = max(0, layoutWidth - outerPadding * 2)
            let gaps = widths.count - 1
            let computedGap = max(Self.minimumGap, (availableWidth - widths.reduce(0, +)) / CGFloat(gaps))
            let rowContainer = self.makeRowContainer(outerPadding: outerPadding)

            var xOffset: CGFloat = 0
            for (index, button) in self.buttons.enumerated() {
                let vertical = self.stackedIcons
                    ? button.topAnchor.constraint(equalTo: rowContainer.topAnchor)
                    : button.centerYAnchor.constraint(equalTo: rowContainer.centerYAnchor)
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: rowContainer.leadingAnchor, constant: xOffset),
                    vertical,
                ])
                xOffset += widths[index] + computedGap
            }
            return
        }

        if let first = self.buttons.first {
            NSLayoutConstraint.activate([
                first.centerXAnchor.constraint(equalTo: self.centerXAnchor),
                first.centerYAnchor.constraint(equalTo: self.centerYAnchor),
            ])
        }
    }

    private func makeRowContainer(outerPadding: CGFloat) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(container)

        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: self.topAnchor),
            container.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: outerPadding),
            container.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -outerPadding),
        ])
        return container
    }

    private func applyMultiRowLayout(columns: Int, outerPadding: CGFloat, uniformWidth: CGFloat) {
        let layoutWidth = self.preferredWidth > 0 ? self.preferredWidth : self.bounds.width
        let availableWidth = max(0, layoutWidth - outerPadding * 2)
        let gaps = max(1, columns - 1)
        let totalWidth = uniformWidth * CGFloat(columns)
        let computedGap = max(Self.minimumGap, (availableWidth - totalWidth) / CGFloat(gaps))
        let gridContainer = self.makeRowContainer(outerPadding: outerPadding)

        var rowViews: [NSView] = []
        var rowConstraints: [NSLayoutConstraint] = []
        for index in 0..<self.rowCount {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            gridContainer.addSubview(row)
            rowConstraints.append(row.leadingAnchor.constraint(equalTo: gridContainer.leadingAnchor))
            rowConstraints.append(row.trailingAnchor.constraint(equalTo: gridContainer.trailingAnchor))
            rowConstraints.append(row.heightAnchor.constraint(equalToConstant: self.rowHeight))
            if let previous = rowViews.last {
                rowConstraints.append(row.topAnchor.constraint(
                    equalTo: previous.bottomAnchor,
                    constant: self.rowSpacing))
            } else {
                rowConstraints.append(row.topAnchor.constraint(equalTo: gridContainer.topAnchor))
            }
            if index == self.rowCount - 1 {
                rowConstraints.append(row.bottomAnchor.constraint(equalTo: gridContainer.bottomAnchor))
            }
            rowViews.append(row)
        }
        NSLayoutConstraint.activate(rowConstraints)

        let base = self.buttons.count / self.rowCount
        let extra = self.buttons.count % self.rowCount
        var start = 0
        for (index, rowView) in rowViews.enumerated() {
            let end = start + base + (index < extra ? 1 : 0)
            for (columnIndex, button) in self.buttons[start..<end].enumerated() {
                let xOffset = CGFloat(columnIndex) * (uniformWidth + computedGap)
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: gridContainer.leadingAnchor, constant: xOffset),
                    button.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),
                ])
            }
            start = end
        }
    }

    private static func switcherRowCount(
        width: CGFloat,
        count: Int,
        stackedIcons: Bool) -> Int
    {
        guard count > 1 else { return 1 }
        let maxRows = min(4, count)
        let fourRowThreshold = 15
        let minimumComfortableAverage: CGFloat = stackedIcons ? 50 : 54
        if count >= fourRowThreshold { return maxRows }
        for rows in 1...maxRows {
            let perRow = self.layoutCount(for: count, rows: rows)
            let metrics = self.switcherLayoutMetrics(
                for: width, count: perRow)
            if metrics.maxAllowedSegmentWidth >= minimumComfortableAverage { return rows }
        }

        return maxRows
    }

    private static func layoutCount(for count: Int, rows: Int) -> Int {
        (count + rows - 1) / rows
    }

    private static func switcherButtonHeight(stackedIcons: Bool, rowCount: Int) -> CGFloat {
        guard stackedIcons else { return 30 }
        return rowCount >= 3 ? 39 : 36
    }

    private static func switcherLayoutMetrics(
        for width: CGFloat,
        count: Int,
        requiredSegmentWidth: CGFloat? = nil) -> (outerPadding: CGFloat, maxAllowedSegmentWidth: CGFloat)
    {
        // Preserve the card inset unless the buttons need more room. Uniform widths use even points.
        let minimum = requiredSegmentWidth.map { ceil($0 / 2) * 2 } ?? (count >= 5 ? 50 : 54)
        func allowedWidth(padding: CGFloat) -> CGFloat {
            let available = width - padding * 2 - Self.minimumGap * CGFloat(count - 1)
            return floor(max(0, available) / CGFloat(count))
        }
        for padding: CGFloat in [16, 10] {
            let allowed = allowedWidth(padding: padding)
            if allowed >= minimum { return (padding, allowed) }
        }
        return (6, allowedWidth(padding: 6))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: self.preferredWidth, height: self.frame.size.height)
    }

    func updateSelection(_ selection: ProviderSwitcherSelection) {
        var selectedIndex: Int?
        for (index, button) in self.buttons.enumerated() {
            let isSelected = self.segments[index].selection == selection
            if isSelected {
                selectedIndex = index
            }
            button.state = isSelected ? .on : .off
        }
        self.selectedSegmentIndex = selectedIndex
        self.updateButtonStyles()
    }

    func updateQuotaIndicators() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        for (index, button) in self.buttons.enumerated() {
            let segment = self.segments[index]
            let remaining = self.remainingPercent(for: segment.selection)

            let key = ObjectIdentifier(button)
            if let remaining {
                if var indicator = self.quotaIndicators[key] {
                    let newRatio = Self.quotaIndicatorRatio(remainingPercent: remaining)
                    if newRatio != indicator.fillRatio {
                        indicator.fillWidthConstraint.isActive = false
                        indicator.fillWidthConstraint = Self.quotaIndicatorFillWidthConstraint(
                            fill: indicator.fill, track: indicator.track, ratio: newRatio)
                        indicator.fillWidthConstraint.isActive = true
                        indicator.fillRatio = newRatio
                        self.quotaIndicators[key] = indicator
                    }
                    // A new accent color must not wait for usage to move.
                    indicator.fill.layer?.backgroundColor = Self.quotaIndicatorColor(for: segment.selection).cgColor
                } else {
                    self.addQuotaIndicator(to: button, selection: segment.selection, remainingPercent: remaining)
                }
            } else if let indicator = self.quotaIndicators.removeValue(forKey: key) {
                indicator.track.removeFromSuperview()
                continue
            }
            self.updateQuotaIndicatorVisibility(for: button)
        }
    }

    private func remainingPercent(for selection: ProviderSwitcherSelection) -> Double? {
        selection.instanceID.flatMap(self.weeklyRemainingProvider)
    }

    @objc private func handleSelection(_ sender: NSButton) {
        guard self.segments.indices.contains(sender.tag) else { return }
        self.applySelection(at: sender.tag)
    }

    private func updateButtonStyles() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        for button in self.buttons {
            let isSelected = button.state == .on
            let isHovered = self.hoveredButtonTag == button.tag
            button.contentTintColor = isSelected ? self.selectedTextColor : self.unselectedTextColor
            button.layer?.backgroundColor = if isSelected {
                self.selectedBackground
            } else if isHovered {
                self.hoverPlateColor()
            } else {
                self.unselectedBackground
            }
            self.updateQuotaIndicatorVisibility(for: button)
            (button as? StackedToggleButton)?.setContentTintColor(button.contentTintColor)
            (button as? InlineIconToggleButton)?.setContentTintColor(button.contentTintColor)
        }
    }

    private func hoverPlateColor() -> CGColor {
        if self.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua {
            return NSColor.black.withAlphaComponent(0.095).cgColor
        }
        return NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }

    private static func maxToggleWidth(for button: NSButton) -> CGFloat {
        let originalState = button.state
        defer { button.state = originalState }

        button.state = .off
        button.layoutSubtreeIfNeeded()
        let offWidth = button.fittingSize.width

        button.state = .on
        button.layoutSubtreeIfNeeded()
        let onWidth = button.fittingSize.width

        return max(offWidth, onWidth)
    }

    private func applyUniformSegmentWidth(requiredWidth: CGFloat?, maxAllowedWidth: CGFloat) -> CGFloat {
        let desired: CGFloat
        if let requiredWidth {
            desired = requiredWidth
        } else {
            let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            let titleWidth = self.segments.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }
                .max() ?? 0
            desired = ceil(titleWidth) + 8 + 1 // Horizontal padding plus one point of slack.
        }
        let evenDesired = ceil(desired / 2) * 2
        let evenAllowed = floor(maxAllowedWidth / 2) * 2
        let finalWidth = evenAllowed > 0 ? min(evenDesired, evenAllowed) : evenDesired
        if finalWidth > 0 {
            for button in self.buttons {
                button.widthAnchor.constraint(equalToConstant: finalWidth).isActive = true
            }
        }

        return finalWidth
    }

    private func applyNonUniformSegmentWidths(outerPadding: CGFloat) -> [CGFloat] {
        let count = self.buttons.count
        let available = self.preferredWidth - outerPadding * 2 - Self.minimumGap * CGFloat(count - 1)
        guard available > 0 else { return [] }
        let desired = self.desiredWidths.map { ceil($0) }
        let desiredSum = desired.reduce(0, +)
        let avg = floor(available / CGFloat(count))
        let minWidth = max(24, min(40, avg))

        var widths: [CGFloat]
        if desiredSum <= available {
            widths = desired
        } else {
            let totalCapacity = max(0, desiredSum - minWidth * CGFloat(count))
            if totalCapacity <= 0 {
                widths = Array(repeating: available / CGFloat(count), count: count)
            } else {
                let overflow = desiredSum - available
                widths = desired.map { desiredWidth in
                    let capacity = max(0, desiredWidth - minWidth)
                    let shrink = overflow * (capacity / totalCapacity)
                    return desiredWidth - shrink
                }
            }
        }

        widths = widths.map { max(minWidth, floor($0 / 2) * 2) }
        var used = widths.reduce(0, +)

        while available - used >= 2 {
            if let best = widths.indices
                .filter({ desired[$0] - widths[$0] >= 2 })
                .max(by: { lhs, rhs in
                    (desired[lhs] - widths[lhs]) < (desired[rhs] - widths[rhs])
                })
            {
                widths[best] += 2
                used += 2
                continue
            }

            guard let best = widths.indices.min(by: { lhs, rhs in widths[lhs] < widths[rhs] }) else { break }
            widths[best] += 2
            used += 2
        }

        for (index, button) in self.buttons.enumerated() {
            button.widthAnchor.constraint(equalToConstant: widths[index]).isActive = true
        }

        return widths
    }

    private static func overviewIcon() -> NSImage {
        if let symbol = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil) {
            return symbol
        }
        return NSImage(size: NSSize(width: 16, height: 16))
    }

    fileprivate func button(at location: NSPoint) -> NSButton? {
        self.buttons.first { $0.frame.contains(location) }
    }
}

#if DEBUG
extension ProviderSwitcherView {
    func _test_mouseDownEvent(buttonTag: Int) -> NSEvent? {
        self._test_mouseEvent(buttonTag: buttonTag, type: .leftMouseDown)
    }

    func _test_mouseUpEvent(buttonTag: Int) -> NSEvent? {
        self._test_mouseEvent(buttonTag: buttonTag, type: .leftMouseUp)
    }

    func _test_quotaIndicatorMouseEvent(buttonTag: Int, type: NSEvent.EventType) -> NSEvent? {
        guard let button = self.buttons.first(where: { $0.tag == buttonTag }),
              let track = self.quotaIndicators[ObjectIdentifier(button)]?.track
        else {
            return nil
        }
        return self._test_mouseEvent(in: track, type: type)
    }

    private func _test_mouseEvent(buttonTag: Int, type: NSEvent.EventType) -> NSEvent? {
        guard let button = self.buttons.first(where: { $0.tag == buttonTag }) else { return nil }
        return self._test_mouseEvent(in: button, type: type)
    }

    private func _test_mouseEvent(in view: NSView, type: NSEvent.EventType) -> NSEvent? {
        self.updateConstraintsForSubtreeIfNeeded()
        self.layoutSubtreeIfNeeded()
        let point = self.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), from: view)
        return NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: type == .leftMouseDown ? 1 : 2,
            clickCount: 1,
            pressure: type == .leftMouseDown ? 1 : 0)
    }

    @discardableResult
    func _test_simulateMouseDown(buttonTag: Int) -> Bool {
        guard let event = self._test_mouseDownEvent(buttonTag: buttonTag) else { return false }
        return self.handleMenuTrackingMouseDown(event)
    }

    /// Simulates the parent-view event path used while NSMenu owns mouse tracking.
    @discardableResult
    func _test_simulateRuntimeClick(buttonTag: Int) -> Bool {
        guard self._test_simulateMouseDown(buttonTag: buttonTag),
              let event = self._test_mouseUpEvent(buttonTag: buttonTag),
              self.handleMenuTrackingMouseUp(event) else { return false }
        return self.selectedSegmentIndex == buttonTag
    }

    @discardableResult
    func _test_simulateRuntimeClickOnQuotaIndicator(buttonTag: Int) -> Bool {
        guard let mouseDown = self._test_quotaIndicatorMouseEvent(buttonTag: buttonTag, type: .leftMouseDown),
              self.handleMenuTrackingMouseDown(mouseDown),
              let mouseUp = self._test_quotaIndicatorMouseEvent(buttonTag: buttonTag, type: .leftMouseUp),
              self.handleMenuTrackingMouseUp(mouseUp)
        else {
            return false
        }
        return self.selectedSegmentIndex == buttonTag
    }

    @discardableResult
    func _test_simulateNativeAction(buttonTag: Int, state: NSControl.StateValue) -> Bool {
        guard let button = self.buttons.first(where: { $0.tag == buttonTag }) else { return false }
        button.state = state
        self.handleSelection(button)
        return true
    }

    func _test_buttonFrames() -> [NSRect] {
        self.buttons.map(\.frame)
    }

    func _test_segmentTitles() -> [String] {
        self.segments.map(\.title)
    }

    func _test_buttonFittingSizes() -> [NSSize] {
        self.buttons.map(\.fittingSize)
    }

    func _test_buttonDesiredWidths() -> [CGFloat] {
        self.desiredWidths
    }

    func _test_buttonContentFrames() -> [NSRect?] {
        self.buttons.map { button in
            button.subviews.first(where: { $0 is NSStackView })?.frame
        }
    }

    func _test_rowCount() -> Int {
        self.rowCount
    }

    func _test_rowHeight() -> CGFloat {
        self.rowHeight
    }

    func _test_setHoveredButtonTag(_ tag: Int?) {
        self.hoveredButtonTag = tag
        self.updateButtonStyles()
    }

    func _test_quotaIndicatorFillRatios() -> [CGFloat] {
        self.buttons.compactMap { button in
            self.quotaIndicators[ObjectIdentifier(button)]?.fillRatio
        }
    }

    func _test_quotaIndicatorVisibility() -> [(trackHidden: Bool, fillHidden: Bool)] {
        self.buttons.compactMap { button in
            self.quotaIndicators[ObjectIdentifier(button)].map { indicator in
                (indicator.track.isHidden, indicator.fill.isHidden)
            }
        }
    }

    func _test_quotaIndicatorFillFrames() -> [NSRect] {
        self.buttons.compactMap { button in
            self.quotaIndicators[ObjectIdentifier(button)]?.fill.frame
        }
    }

    func _test_quotaIndicatorTrackFrames() -> [NSRect] {
        self.buttons.compactMap { button in
            guard let track = self.quotaIndicators[ObjectIdentifier(button)]?.track else { return nil }
            return self.convert(track.bounds, from: track)
        }
    }

    func _test_quotaIndicatorConstraintIdentifiers() -> [ObjectIdentifier] {
        self.buttons.compactMap { button in
            self.quotaIndicators[ObjectIdentifier(button)].map { ObjectIdentifier($0.fillWidthConstraint) }
        }
    }
}
#endif

extension ProviderSwitcherView {
    private func addQuotaIndicator(to view: NSView, selection: ProviderSwitcherSelection, remainingPercent: Double?) {
        guard let remainingPercent else { return }

        let track = NSView()
        track.wantsLayer = true
        track.layer?.backgroundColor = NSColor.tertiaryLabelColor.withAlphaComponent(0.22).cgColor
        track.layer?.cornerRadius = Self.quotaIndicatorHeight / 2
        track.layer?.masksToBounds = true
        track.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(track)

        let fill = NSView()
        fill.wantsLayer = true
        fill.layer?.backgroundColor = Self.quotaIndicatorColor(for: selection).cgColor
        fill.layer?.cornerRadius = Self.quotaIndicatorHeight / 2
        fill.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        fill.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(fill)

        let ratio = Self.quotaIndicatorRatio(remainingPercent: remainingPercent)
        let fillWidthConstraint = Self.quotaIndicatorFillWidthConstraint(fill: fill, track: track, ratio: ratio)

        NSLayoutConstraint.activate([
            track.leadingAnchor.constraint(
                equalTo: view.leadingAnchor,
                constant: Self.quotaIndicatorHorizontalInset),
            track.trailingAnchor.constraint(
                equalTo: view.trailingAnchor,
                constant: -Self.quotaIndicatorHorizontalInset),
            track.bottomAnchor.constraint(
                equalTo: view.bottomAnchor,
                constant: -Self.quotaIndicatorBottomInset),
            track.heightAnchor.constraint(equalToConstant: Self.quotaIndicatorHeight),
            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            fillWidthConstraint,
        ])

        self.quotaIndicators[ObjectIdentifier(view)] = QuotaIndicator(
            track: track,
            fill: fill,
            fillWidthConstraint: fillWidthConstraint,
            fillRatio: ratio)
        self.updateQuotaIndicatorVisibility(for: view)
    }

    private func updateQuotaIndicatorVisibility(for view: NSView) {
        guard let indicator = self.quotaIndicators[ObjectIdentifier(view)] else { return }
        // Keep the provider's quota visible while its tab is selected as well. The
        // indicator is the cross-provider status cue, not part of the selection chrome.
        indicator.track.isHidden = false
        indicator.fill.isHidden = indicator.fillRatio <= 0
    }

    private static func quotaIndicatorColor(for selection: ProviderSwitcherSelection) -> NSColor {
        guard let provider = selection.provider else { return .secondaryLabelColor }
        let color = ProviderAccentPalette.color(for: provider)
        return NSColor(deviceRed: color.red, green: color.green, blue: color.blue, alpha: 1)
    }

    fileprivate static func quotaIndicatorRatio(remainingPercent: Double) -> CGFloat {
        CGFloat(max(0, min(1, remainingPercent / 100)))
    }

    private static func quotaIndicatorFillWidthConstraint(
        fill: NSView,
        track: NSView,
        ratio: CGFloat)
        -> NSLayoutConstraint
    {
        guard ratio > 0 else {
            return fill.widthAnchor.constraint(equalToConstant: 0)
        }
        return fill.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: ratio)
    }
}

final class TokenAccountSwitcherView: NSView {
    private let onSelect: (Int) -> Task<Void, Never>?
    private var selectedIndex: Int
    private var buttons: [NSButton] = []
    private let preferredSize: NSSize
    private let rowSpacing: CGFloat = 4
    private let rowHeight: CGFloat = 26
    private let selectedBackground = NSColor.controlAccentColor.cgColor
    private let unselectedBackground = NSColor.clear.cgColor
    private let selectedTextColor = NSColor.white
    private let unselectedTextColor = NSColor.secondaryLabelColor

    init(
        accounts: [ProviderTokenAccount],
        selectedIndex: Int,
        width: CGFloat,
        onSelect: @escaping (Int) -> Task<Void, Never>?)
    {
        self.onSelect = onSelect
        self.selectedIndex = min(max(selectedIndex, 0), max(0, accounts.count - 1))
        let useTwoRows = accounts.count > 3
        let rows = useTwoRows ? 2 : 1
        let height = self.rowHeight * CGFloat(rows) + (useTwoRows ? self.rowSpacing : 0)
        self.preferredSize = NSSize(width: width, height: height)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        self.wantsLayer = true
        self.buildButtons(accounts: accounts, useTwoRows: useTwoRows)
        self.updateButtonStyles()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        self.preferredSize
    }

    override var fittingSize: NSSize {
        self.preferredSize
    }

    private func buildButtons(accounts: [ProviderTokenAccount], useTwoRows: Bool) {
        let perRow = (accounts.count + 1) / 2
        let rows = useTwoRows ? [accounts.prefix(perRow), accounts.dropFirst(perRow)] : [accounts[...]]

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = self.rowSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false

        for rowAccounts in rows {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.distribution = .fillEqually
            row.spacing = self.rowSpacing
            row.translatesAutoresizingMaskIntoConstraints = false

            for account in rowAccounts {
                let button = PaddedToggleButton(
                    title: account.displayName,
                    target: self,
                    action: #selector(self.handleSelect))
                button.tag = self.buttons.count
                button.toolTip = account.displayName
                button.isBordered = false
                button.setButtonType(.toggle)
                button.controlSize = .small
                button.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
                button.cell?.lineBreakMode = account.displayName.contains("@") ? .byTruncatingMiddle : .byTruncatingTail
                button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                button.wantsLayer = true
                button.layer?.cornerRadius = 6
                row.addArrangedSubview(button)
                self.buttons.append(button)
            }

            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        self.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: self.topAnchor),
            stack.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            stack.heightAnchor.constraint(equalToConstant: self.preferredSize.height),
        ])
    }

    private func updateButtonStyles() {
        for (index, button) in self.buttons.enumerated() {
            let selected = index == self.selectedIndex
            button.state = selected ? .on : .off
            button.layer?.backgroundColor = selected ? self.selectedBackground : self.unselectedBackground
            button.contentTintColor = selected ? self.selectedTextColor : self.unselectedTextColor
        }
    }

    @objc private func handleSelect(_ sender: NSButton) {
        _ = self.select(index: sender.tag)
    }

    @discardableResult
    private func select(index: Int) -> Task<Void, Never>? {
        guard self.buttons.indices.contains(index) else { return nil }
        self.selectedIndex = index
        self.updateButtonStyles()
        return self.onSelect(index)
    }

    #if DEBUG
    func _test_select(index: Int) -> Task<Void, Never>? {
        self.select(index: index)
    }
    #endif
}
