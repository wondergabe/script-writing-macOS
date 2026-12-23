import AppKit
import ScriptCore

/// A small list under the insertion point. It never takes the keyboard from the script.
final class SuggestionPopup {
    private let panel: NSPanel
    private let list: ListView

    private(set) var isVisible = false
    var selection: Int { list.selection }
    /// Whether the writer has used the arrow keys to choose a row.
    private(set) var isChosen = false

    init(onPick: @escaping (Int) -> Void) {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        let back = NSVisualEffectView()
        back.material = .menu
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 11
        back.layer?.cornerCurve = .continuous
        back.layer?.masksToBounds = true
        list = ListView()
        list.onPick = onPick
        list.autoresizingMask = [.width, .height]
        back.addSubview(list)
        panel.contentView = back
    }

    /// With `choosing` off nothing is selected, so Return and Tab keep their usual meaning until an arrow key picks a row.
    func show(_ choices: [(label: String, detail: String)], choosing: Bool = true, at anchor: NSRect, in window: NSWindow) {
        isChosen = false
        list.choices = choices
        list.selection = choosing ? 0 : -1
        func width(_ s: String) -> CGFloat { s.isEmpty ? 0 : (s as NSString).size(withAttributes: ListView.text).width }
        let widest = choices.map { width($0.label) + ($0.detail.isEmpty ? 0 : width($0.detail) + 20) }.max() ?? 0
        let size = NSSize(width: max(140, ceil(widest) + 28), height: CGFloat(choices.count) * ListView.row + 10)
        var origin = NSPoint(x: anchor.minX - 10, y: anchor.minY - size.height - 4)
        if let screen = window.screen?.visibleFrame, origin.y < screen.minY { origin.y = anchor.maxY + 4 }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        list.frame = NSRect(origin: .zero, size: size)
        list.needsDisplay = true
        isVisible = true
        if !panel.isVisible { window.addChildWindow(panel, ordered: .above) }
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func move(_ by: Int) {
        guard !list.choices.isEmpty else { return }
        isChosen = true
        list.selection = (max(list.selection, by > 0 ? -1 : 0) + by + list.choices.count) % list.choices.count
        list.needsDisplay = true
    }

    private final class ListView: NSView {
        static let row: CGFloat = 24
        static let text: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        var choices: [(label: String, detail: String)] = []
        var selection = 0
        var onPick: ((Int) -> Void)?

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            for (i, choice) in choices.enumerated() {
                let rect = NSRect(x: 5, y: 5 + CGFloat(i) * Self.row, width: bounds.width - 10, height: Self.row)
                var attributes = Self.text
                if i == selection {
                    NSColor.selectedContentBackgroundColor.setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                    attributes[.foregroundColor] = NSColor.alternateSelectedControlTextColor
                }
                (choice.label as NSString).draw(at: NSPoint(x: rect.minX + 8, y: rect.minY + 4), withAttributes: attributes)
                if !choice.detail.isEmpty {
                    if i != selection { attributes[.foregroundColor] = NSColor.labelColor.withAlphaComponent(0.65) }
                    let w = (choice.detail as NSString).size(withAttributes: attributes).width
                    (choice.detail as NSString).draw(at: NSPoint(x: rect.maxX - w - 8, y: rect.minY + 4), withAttributes: attributes)
                }
            }
        }

        override func mouseDown(with event: NSEvent) {
            let i = Int((convert(event.locationInWindow, from: nil).y - 5) / Self.row)
            if choices.indices.contains(i) { onPick?(i) }
        }
    }
}
