import AppKit
import ScriptCore

/// One tall container for the whole script. Lines may not enter the bands between pages, so text
/// jumps from the bottom of one sheet to the top of the next while staying a single text flow.
final class PageContainer: NSTextContainer {
    /// Forbidden vertical stretches, in order, in container coordinates.
    var bands: [ClosedRange<CGFloat>] = []

    override var isSimpleRectangularTextContainer: Bool { false }

    override func lineFragmentRect(forProposedRect proposed: NSRect, at index: Int,
                                   writingDirection: NSWritingDirection, remaining: UnsafeMutablePointer<NSRect>?) -> NSRect {
        var rect = proposed
        var low = 0, high = bands.count
        while low < high { // first band that ends below the top of the line
            let mid = (low + high) / 2
            if bands[mid].upperBound > rect.minY + 0.5 { high = mid } else { low = mid + 1 }
        }
        if low < bands.count, rect.maxY > bands[low].lowerBound + 0.5 { rect.origin.y = bands[low].upperBound }
        return super.lineFragmentRect(forProposedRect: rect, at: index, writingDirection: writingDirection, remaining: remaining)
    }
}

/// Where sheets sit in the editor.
struct SheetGeometry {
    static let gap: CGFloat = 22
    static let side: CGFloat = 28
    var paper: Paper

    var stride: CGFloat { paper.height + Self.gap }
    var viewWidth: CGFloat { paper.width + 2 * Self.side }
    func height(pages: Int) -> CGFloat { CGFloat(pages) * stride + Self.gap }
    /// Top of a row of text, in container coordinates.
    func y(page: Int, row: Int) -> CGFloat { CGFloat(page) * stride + Metrics.margin + CGFloat(row) * Metrics.lineHeight }
    func sheet(_ page: Int) -> NSRect {
        NSRect(x: Self.side, y: Self.gap + CGFloat(page) * stride, width: paper.width, height: paper.height)
    }

    func bands(_ pages: [Page]) -> [ClosedRange<CGFloat>] {
        var out: [ClosedRange<CGFloat>] = []
        var from: CGFloat = -1000
        for (n, page) in pages.enumerated() {
            let lead = page.lines.first??.isGenerated == true ? 1 : 0
            let top = y(page: n, row: lead)
            if top > from { out.append(from...top) }
            var rows = page.lines.count
            if rows > 0, let last = page.lines[rows - 1], last.isGenerated, rows > 1 { rows -= 1 }
            // Leave the last sheet open to its bottom margin, so that new lines have somewhere to go.
            from = y(page: n, row: n == pages.count - 1 ? paper.lines : max(rows, 1))
        }
        for n in pages.count..<(pages.count + 2) {
            out.append(from...y(page: n, row: 0))
            from = y(page: n, row: paper.lines)
        }
        return out
    }
}
