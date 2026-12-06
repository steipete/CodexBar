import AppKit

extension MenuBarLayoutRenderer {
    /// Keep rich stacked rows on the same centered image canvas as monochrome rows.
    /// A native multiline title can change line spacing when baselineOffset is adjusted.
    static func richStackedStatusImage(
        title: NSAttributedString,
        verticalAdjustment: Int,
        appearance: NSAppearance) -> NSImage?
    {
        guard title.string.filter(\.isNewline).count == 1 else { return nil }
        let prepared = Self.prepareImageTitle(title, verticalAdjustment: verticalAdjustment)
        let size = NSSize(width: max(1, ceil(prepared.bounds.width)), height: 22)
        let image = NSImage(size: size, flipped: false) { _ in
            appearance.performAsCurrentDrawingAppearance {
                prepared.title.draw(with: prepared.rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
