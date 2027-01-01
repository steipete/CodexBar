import AppKit
import CodexBarCore

enum ClaudeSessionBar {
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "claudeSwitcherSessionBars")
    }

    static func readings(_ snapshots: [TokenAccountUsageSnapshot], now: Date = Date()) -> [UUID: Double] {
        var result: [UUID: Double] = [:]
        for row in snapshots where row.error == nil {
            guard let snapshot = row.snapshot else { continue }
            result[row.id] = self.remaining(in: snapshot, now: now)
        }
        return result
    }

    static func remaining(in snapshot: UsageSnapshot, now: Date) -> Double? {
        guard let session = snapshot.primary?.measured,
              session.windowMinutes == 300, (0...100).contains(session.usedPercent)
        else { return nil }

        // Match the menu card when the weekly limit blocks a freshly reset session.
        let projection = RateWindow.bindingQuotaProjection(
            primary: session,
            bindingLanes: [snapshot.secondary].compactMap(\.self),
            now: now)
        if let projection { return 100 - projection.usedPercent }
        guard session.resetsAt.map({ $0 > now }) ?? true else { return nil }
        return session.remainingPercent
    }
}

final class PaddedToggleButton: NSButton {
    var drawsSessionBar = false
    var sessionRemaining: Double?

    override func draw(_ dirtyRect: NSRect) {
        if self.drawsSessionBar { self.drawSessionBar() }
        super.draw(dirtyRect)
    }

    private func drawSessionBar() {
        let rect = self.bounds.insetBy(dx: 0.75, dy: 0.75)
        guard rect.width > 0, rect.height > 0 else { return }
        let shape = NSBezierPath(roundedRect: rect, xRadius: 5.5, yRadius: 5.5)
        let selected = self.state == .on
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor.labelColor.withAlphaComponent(self.sessionRemaining == nil ? 0.035 : 0.085).setFill()
        rect.fill()
        if let remaining = self.sessionRemaining {
            let color: NSColor = remaining <= 10 ? .systemRed : remaining <= 25 ? .systemOrange : .controlAccentColor
            color.withAlphaComponent(selected ? 0.53 : 0.28).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: rect.width * remaining / 100, height: rect.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        if selected {
            NSColor.controlAccentColor.setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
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
