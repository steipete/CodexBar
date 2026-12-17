import AppKit
import CoreText

extension MenuBarLayoutRenderer {
    /// Marks a family tag (`C/G`) that a shared row window label introduced, so stacked rows can align it.
    static let familyTagKey = NSAttributedString.Key("CodexBarFamilyTag")

    /// The window a value's label names, compared by length rather than by its translated label: a generic Weekly %
    /// or Weekly meter and a named weekly allowance can spell their prefixes differently in one language (`W` and `S`).
    static func rowCadence(
        _ token: MenuBarLayoutToken,
        label: String,
        data: MenuBarLayoutRenderData) -> String
    {
        let minutes: Int? = switch token {
        case let .extraPercent(id): data.extraWindow(id)?.window?.windowMinutes
        case let .percent(window), let .progressBar(window): self.window(window, data: data)?.windowMinutes
        default: nil
        }
        return minutes.map { "\($0) min" } ?? label
    }

    /// Aligns one family tag per stacked row (`5h 0% C/G 1%` over `W 24% C/G 0%`) so the families read as columns.
    static func alignFamilyTags(in title: NSMutableAttributedString) {
        let text = title.string as NSString
        var starts: [Int] = []
        let whole = NSRange(location: 0, length: title.length)
        title.enumerateAttribute(self.familyTagKey, in: whole) { value, range, _ in
            if value != nil { starts.append(range.location) }
        }
        let lines = Set(starts.map { text.lineRange(for: NSRange(location: $0, length: 0)).location })
        guard starts.count > 1, lines.count == starts.count,
              starts.count == text.components(separatedBy: "\n").count else { return }
        let widths = starts.map { start -> CGFloat in
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            let leading = title.attributedSubstring(from: NSRange(
                location: line.location,
                length: start - line.location))
            return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(leading), nil, nil, nil))
        }
        guard let width = widths.max() else { return }
        // A thin separator reads as cramped once the tags form a column; widen it slightly on every row.
        let columnGap: CGFloat = 2
        for (start, leadingWidth) in zip(starts, widths) {
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            guard start > line.location else { continue }
            let kern = (title.attribute(.kern, at: start - 1, effectiveRange: nil) as? CGFloat) ?? 0
            title.addAttribute(
                .kern,
                value: kern + width - leadingWidth + columnGap,
                range: NSRange(location: start - 1, length: 1))
        }
    }
}
