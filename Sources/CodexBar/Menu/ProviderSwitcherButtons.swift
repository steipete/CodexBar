import AppKit
import CodexBarCore

struct ClaudeSessionBar: Equatable {
    let session: Double?
    let weekly: Double?

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "claudeSwitcherSessionBars")
    }

    static func readings(_ snapshots: [TokenAccountUsageSnapshot], now: Date = Date()) -> [UUID: Self] {
        var result: [UUID: Self] = [:]
        for row in snapshots where row.error == nil {
            guard let snapshot = row.snapshot else { continue }
            result[row.id] = self.reading(in: snapshot, now: now)
        }
        return result
    }

    static func reading(in snapshot: UsageSnapshot, now: Date) -> Self {
        func valid(_ window: RateWindow?, minutes: Int) -> RateWindow? {
            guard let window = window?.measured,
                  window.windowMinutes == minutes, (0...100).contains(window.usedPercent),
                  window.resetsAt.map({ $0 > now }) ?? true else { return nil }
            return window
        }
        let week = valid(snapshot.secondary, minutes: 7 * 24 * 60)
        let session = valid(snapshot.primary, minutes: 5 * 60)
        let remaining = session.map { window in
            let projection = RateWindow.bindingQuotaProjection(
                primary: window, bindingLanes: [week].compactMap(\.self), now: now)
            return 100 - (projection?.usedPercent ?? window.usedPercent)
        }
        return Self(session: remaining, weekly: week?.remainingPercent)
    }

    var description: String {
        [("5h", self.session), ("7d", self.weekly)].map { label, value in
            let percent = value.map { L("%@ remaining", UsageFormatter.percentString($0)) } ?? L("Unavailable")
            return L(label) + " " + percent
        }.joined(separator: " · ")
    }
}

final class PaddedToggleButton: NSButton {
    var quota: ClaudeSessionBar?

    override func draw(_ dirtyRect: NSRect) {
        guard let quota = self.quota else {
            super.draw(dirtyRect)
            return
        }
        let rect = self.bounds.insetBy(dx: 0.75, dy: 0.75)
        guard rect.width > 0, rect.height > 0 else { return }
        let shape = NSBezierPath(roundedRect: rect, xRadius: 5.5, yRadius: 5.5)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        rect.fill()
        let upper = self.isFlipped ? rect.minY : rect.midY
        let lower = self.isFlipped ? rect.midY : rect.minY
        self.drawLane(quota.session, label: L("5h"), color: .systemBlue, y: upper, rect: rect)
        self.drawLane(quota.weekly, label: L("7d"), color: .systemPurple, y: lower, rect: rect)
        let nameWidth = rect.width - (rect.width >= 110 ? 72 : 48)
        if nameWidth > 12 {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let name = NSAttributedString(string: self.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: self.state == .on ? .semibold : .medium),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: style,
            ])
            let height = ceil(name.size().height)
            name.draw(in: NSRect(x: rect.minX + 8, y: rect.midY - height / 2, width: nameWidth, height: height))
        }
        NSGraphicsContext.restoreGraphicsState()
        if self.state == .on {
            NSColor.controlAccentColor.setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
        }
    }

    private func drawLane(_ value: Double?, label: String, color: NSColor, y: CGFloat, rect: NSRect) {
        let height = rect.height / 2
        if let value {
            color.withAlphaComponent(self.state == .on ? 0.32 : 0.22).setFill()
            NSRect(x: rect.minX, y: y, width: rect.width * value / 100, height: height).fill()
        }
        let percent = value.map(UsageFormatter.percentString) ?? "—"
        let text = NSAttributedString(string: percent, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ])
        let baseline = y + (height - text.size().height) / 2
        text.draw(at: NSPoint(x: rect.maxX - text.size().width - 7, y: baseline))
        if rect.width >= 110 {
            let caption = NSAttributedString(string: label, attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
            caption.draw(at: NSPoint(x: rect.maxX - 54, y: baseline))
        }
    }

    let contentPadding = NSEdgeInsets(top: 4, left: 7, bottom: 4, right: 7)

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(
            width: size.width + self.contentPadding.left + self.contentPadding.right,
            height: size.height + self.contentPadding.top + self.contentPadding.bottom)
    }
}

class ProviderIconToggleButton: NSButton {
    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private var paddingConstraints: [NSLayoutConstraint] = []
    private var isConfiguring = false // Batch invalidation during setup

    var contentPadding: NSEdgeInsets {
        didSet {
            self.paddingConstraints.first { $0.firstAttribute == .top }?.constant = self.contentPadding.top
            self.paddingConstraints.first { $0.firstAttribute == .leading }?.constant = self.contentPadding.left
            self.paddingConstraints.first { $0.firstAttribute == .trailing }?.constant = -self.contentPadding.right
            self.paddingConstraints.first { $0.firstAttribute == .bottom }?.constant = -self.contentPadding.bottom
            if !self.isConfiguring { self.invalidateIntrinsicContentSize() }
        }
    }

    override var title: String {
        get { "" }
        set {
            super.title = ""
            super.alternateTitle = ""
            super.attributedTitle = NSAttributedString(string: "")
            super.attributedAlternateTitle = NSAttributedString(string: "")
            self.titleField.stringValue = newValue
            self.setAccessibilityLabel(newValue)
            if !self.isConfiguring { self.invalidateIntrinsicContentSize() }
        }
    }

    override var image: NSImage? {
        get { nil }
        set {
            super.image = nil
            super.alternateImage = nil
            self.iconView.image = newValue
            if !self.isConfiguring { self.invalidateIntrinsicContentSize() }
        }
    }

    func setContentTintColor(_ color: NSColor?) {
        self.iconView.contentTintColor = color
        self.titleField.textColor = color
    }

    func setTitleFontSize(_ size: CGFloat) {
        self.titleField.font = NSFont.systemFont(ofSize: size)
    }

    override var intrinsicContentSize: NSSize {
        let size = self.stack.fittingSize
        return NSSize(
            width: size.width + self.contentPadding.left + self.contentPadding.right,
            height: size.height + self.contentPadding.top + self.contentPadding.bottom)
    }

    init(title: String, image: NSImage, target: AnyObject?, action: Selector?, stacked: Bool) {
        self.contentPadding = stacked
            ? NSEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
            : NSEdgeInsets(top: 4, left: 7, bottom: 4, right: 7)
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.isConfiguring = true // Batch invalidations during setup
        self.configure(stacked: stacked)
        self.title = title
        self.image = image
        self.isConfiguring = false
        self.invalidateIntrinsicContentSize() // Single invalidation after setup
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private func configure(stacked: Bool) {
        self.bezelStyle = .regularSquare
        self.isBordered = false
        self.setButtonType(.toggle)
        self.controlSize = .small
        self.wantsLayer = true
        self.setAccessibilityRole(.button)

        self.iconView.imageScaling = .scaleNone
        self.iconView.translatesAutoresizingMaskIntoConstraints = false
        self.titleField.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize - (stacked ? 2 : 0))
        self.titleField.alignment = stacked ? .center : .left
        self.titleField.lineBreakMode = .byTruncatingTail
        if stacked {
            self.titleField.maximumNumberOfLines = 1
            self.titleField.usesSingleLineMode = true
        } else {
            self.titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            self.titleField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        self.setContentTintColor(NSColor.secondaryLabelColor)

        self.stack.orientation = stacked ? .vertical : .horizontal
        self.stack.alignment = stacked ? .centerX : .centerY
        self.stack.spacing = stacked ? 0 : 1
        self.stack.translatesAutoresizingMaskIntoConstraints = false
        self.stack.addArrangedSubview(self.iconView)
        self.stack.addArrangedSubview(self.titleField)
        self.addSubview(self.stack)

        let iconWidth = self.iconView.widthAnchor.constraint(equalToConstant: 16)
        let iconHeight = self.iconView.heightAnchor.constraint(equalToConstant: 16)
        let iconSizeConstraints = [iconWidth, iconHeight]

        let top = self.stack.topAnchor.constraint(
            greaterThanOrEqualTo: self.topAnchor,
            constant: self.contentPadding.top)
        // Stacked icons fill an even layout width to avoid half-point centers.
        let leading = stacked
            ? self.stack.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: self.contentPadding.left)
            : self.stack.leadingAnchor.constraint(
                greaterThanOrEqualTo: self.leadingAnchor, constant: self.contentPadding.left)
        let trailing = stacked
            ? self.stack.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -self.contentPadding.right)
            : self.stack.trailingAnchor.constraint(
                lessThanOrEqualTo: self.trailingAnchor, constant: -self.contentPadding.right)
        let centerY = self.stack.centerYAnchor.constraint(equalTo: self.centerYAnchor)
        let bottom = self.stack.bottomAnchor.constraint(
            lessThanOrEqualTo: self.bottomAnchor,
            constant: -self.contentPadding.bottom)
        self.paddingConstraints = [top, leading, trailing, bottom]
        if !stacked {
            let centerX = self.stack.centerXAnchor.constraint(equalTo: self.centerXAnchor)
            centerX.priority = .defaultHigh
            self.paddingConstraints.append(centerX)
        }
        self.paddingConstraints.append(centerY)
        NSLayoutConstraint.activate(self.paddingConstraints + iconSizeConstraints)
    }
}

final class InlineIconToggleButton: ProviderIconToggleButton {
    init(title: String, image: NSImage, target: AnyObject?, action: Selector?) {
        super.init(title: title, image: image, target: target, action: action, stacked: false)
    }
}

final class StackedToggleButton: ProviderIconToggleButton {
    init(title: String, image: NSImage, target: AnyObject?, action: Selector?) {
        super.init(title: title, image: image, target: target, action: action, stacked: true)
    }
}
