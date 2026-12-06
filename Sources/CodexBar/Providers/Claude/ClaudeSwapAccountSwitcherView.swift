import AppKit
import CodexBarCore

final class ClaudeSwapAccountSwitcherView: NSView {
    private let accounts: [ProviderAccountUsageSnapshot]
    private let onSelect: (ProviderAccountIdentity) -> Void
    private let onSelectOverview: (() -> Void)?
    private var buttons: [NSButton] = []
    private var pressedTag: Int?
    private var selectionPending: Bool
    private let preferredSize: NSSize

    init(
        display: ClaudeSwapAccountMenuDisplay,
        hidePersonalInfo: Bool,
        width: CGFloat,
        overviewSelected: Bool = false,
        onSelectOverview: (() -> Void)? = nil,
        onSelect: @escaping (ProviderAccountIdentity) -> Void)
    {
        self.accounts = display.accounts.sorted { (Int($0.id.opaqueID) ?? 0) < (Int($1.id.opaqueID) ?? 0) }
        self.onSelect = onSelect
        self.onSelectOverview = onSelectOverview
        self.selectionPending = display.switchingAccountID != nil
        let showsOverview = onSelectOverview != nil
        let rows = display.accounts.count + (showsOverview ? 1 : 0) > 3 ? 2 : 1
        self.preferredSize = NSSize(width: width, height: CGFloat(rows * 26 + (rows - 1) * 4))
        super.init(frame: NSRect(origin: .zero, size: self.preferredSize))

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        // Chip slot -1 is the leading Overview chip.
        let firstSlot = showsOverview ? -1 : 0
        let chipCount = self.accounts.count - firstSlot
        let columns = max(1, (chipCount + rows - 1) / rows)
        for start in stride(from: firstSlot, to: self.accounts.count, by: columns) {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 4
            for index in start..<min(start + columns, self.accounts.count) {
                guard index >= 0 else {
                    let button = makeAccountOverviewChip(target: self, action: #selector(self.handleSelect))
                    button.tag = index
                    button.state = overviewSelected ? .on : .off
                    button.layer?.backgroundColor = overviewSelected ? NSColor.controlAccentColor.cgColor : nil
                    button.contentTintColor = overviewSelected ? .white : .secondaryLabelColor
                    button.isEnabled = !self.selectionPending
                    row.addArrangedSubview(button)
                    self.buttons.append(button)
                    continue
                }
                let account = self.accounts[index]
                let isSelected = account.isActive && !overviewSelected
                let label = ClaudeSwapAccountMenuDisplay.label(for: account, hidePersonalInfo: hidePersonalInfo)
                let button = PaddedToggleButton(title: label, target: self, action: #selector(self.handleSelect))
                button.tag = index
                let help = ClaudeSwapAccountMenuDisplay.chipHelp(for: account, hidePersonalInfo: hidePersonalInfo)
                button.toolTip = help
                button.setAccessibilityLabel(help)
                button.isBordered = false
                button.setButtonType(.toggle)
                button.controlSize = .small
                button.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
                button.cell?.lineBreakMode = label.contains("@") ? .byTruncatingMiddle : .byTruncatingTail
                button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                button.wantsLayer = true
                button.layer?.cornerRadius = 6
                button.state = isSelected ? .on : .off
                button.layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.cgColor : nil
                button.contentTintColor = isSelected ? .white : .secondaryLabelColor
                button.isEnabled = !self.selectionPending
                row.addArrangedSubview(button)
                self.buttons.append(button)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            row.heightAnchor.constraint(equalToConstant: 26).isActive = true
        }
        self.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: self.topAnchor),
            stack.bottomAnchor.constraint(equalTo: self.bottomAnchor),
        ])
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

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let descendant = super.hitTest(point)
        if descendant != nil, descendant !== self {
            self.toolTip = (descendant as? NSButton)?.toolTip
            return self
        }
        self.toolTip = nil
        return descendant
    }

    override func mouseDown(with event: NSEvent) {
        self.pressedTag = self.tag(at: self.convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        defer { self.pressedTag = nil }
        guard let tag = self.pressedTag,
              self.tag(at: self.convert(event.locationInWindow, from: nil)) == tag
        else { return }
        self.select(tag: tag)
    }

    private func tag(at point: NSPoint) -> Int? {
        self.buttons.first(where: { self.convert($0.bounds, from: $0).contains(point) })?.tag
    }

    @objc private func handleSelect(_ sender: NSButton) {
        self.select(tag: sender.tag)
    }

    private func select(tag: Int) {
        if self.accounts.indices.contains(tag) {
            self.select(self.accounts[tag].id)
        } else if !self.selectionPending {
            self.onSelectOverview?()
        }
    }

    private func select(_ id: ProviderAccountIdentity) {
        guard !self.selectionPending, let account = self.accounts.first(where: { $0.id == id }) else { return }
        if ClaudeSwapAccountMenuDisplay.activatesAccount(account) {
            self.selectionPending = true
            for button in self.buttons {
                button.isEnabled = false
            }
        }
        self.onSelect(id)
    }

    #if DEBUG
    func _test_select(_ id: ProviderAccountIdentity) {
        self.select(id)
    }
    #endif
}
