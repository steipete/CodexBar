import AppKit

extension MenuBarLayoutRenderer {
    /// Cells arrive in display order, down the left column and then down the right.
    static func composeProviderGrid(
        _ cells: [(name: String, row: MenuBarLayoutRenderedTitle)],
        gap: MenuBarLayoutGap) -> MenuBarLayoutRenderedTitle
    {
        precondition((2...4).contains(cells.count))
        if cells.count == 2 {
            return self.composeStackedProviderRows(
                top: cells[0].row,
                bottom: cells[1].row,
                topProviderName: cells[0].name,
                bottomProviderName: cells[1].name)
        }

        let titles = cells.map(\.row.attributedTitle)
        guard let first = titles.first(where: { $0.length > 0 }) else { return cells[0].row }
        let style = (first.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?
            .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        let leftWidth = titles.prefix(2).map { self.prepareImageTitle($0).bounds.width }.max() ?? 0
        // One shared tab stop fixes the right column's origin. AppKit measures the wider of its
        // two cells when it sizes the finished title, including inline icons and meters.
        style.tabStops = [NSTextTab(textAlignment: .left, location: ceil(leftWidth) + (gap == .tight ? 3 : 10))]
        style.baseWritingDirection = .leftToRight
        let separatorAttributes: [NSAttributedString.Key: Any] = [
            .font: first.attribute(.font, at: 0, effectiveRange: nil) ?? NSFont.systemFont(ofSize: 9),
            .foregroundColor: NSColor.controlTextColor,
            .paragraphStyle: style,
        ]
        let result = NSMutableAttributedString()
        for line in 0..<2 {
            if line > 0 { result.append(NSAttributedString(string: "\n", attributes: separatorAttributes)) }
            result.append(titles[line])
            let right = line + 2
            if right < titles.count, titles[right].length > 0 {
                result.append(NSAttributedString(string: "\t", attributes: separatorAttributes))
                result.append(titles[right])
            }
        }
        result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
        let adjustment = cells[0].row.verticalAdjustment
        return MenuBarLayoutRenderedTitle(
            attributedTitle: result,
            accessibilityLabel: cells.filter { $0.row.attributedTitle.length > 0 }
                .map { "\($0.name), \($0.row.accessibilityLabel)" }.joined(separator: ", "),
            leadingIcon: nil,
            statusImage: self.statusImage(
                title: result,
                foregroundColor: .controlTextColor,
                verticalAdjustment: adjustment),
            verticalAdjustment: adjustment)
    }
}
