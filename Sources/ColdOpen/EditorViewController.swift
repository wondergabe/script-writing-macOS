import AppKit
import Combine
import ScriptCore

/// What the sidebar, cards and status bar show about the script.
final class ScriptModel: ObservableObject {
    @Published var items: [OutlineItem] = []
    @Published var currentItem: Int?
    @Published var page = 1
    @Published var pageCount = 1
    @Published var words = 0
    @Published var kind: ElementKind = .sceneHeading
    @Published var showingCards = false
    weak var editor: EditorViewController?
}

private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        if let width = documentView?.frame.width, width < r.width { r.origin.x = (width - r.width) / 2 }
        return r
    }
}

final class EditorViewController: NSViewController {
    let text = PageTextView.make()
    let model = ScriptModel()
    private let scroll = NSScrollView()
    private var pending: DispatchWorkItem?

    override func loadView() {
        let clip = CenteringClipView()
        clip.drawsBackground = true
        clip.backgroundColor = Styling.desk
        scroll.contentView = clip
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Styling.desk
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.5
        scroll.maxMagnification = 3
        view = scroll

        model.editor = self
        text.paper = .preferred
        text.onContentChange = { [weak self] in self?.scheduleSummary() }
        text.onSelectionChange = { [weak self] in self?.selectionChanged() }
        NotificationCenter.default.addObserver(self, selector: #selector(paperChanged), name: .paperChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let zoom = UserDefaults.standard.double(forKey: "zoom")
        scroll.magnification = zoom > 0 ? zoom : 1.25
    }

    @objc private func scrolled() { text.hidePopup() }

    @objc private func paperChanged() {
        text.paper = .preferred
        updateSummary()
    }

    var zoom: CGFloat {
        get { scroll.magnification }
        set {
            let middle = NSPoint(x: text.bounds.midX, y: scroll.contentView.bounds.midY)
            scroll.setMagnification(newValue, centeredAt: middle)
            UserDefaults.standard.set(Double(scroll.magnification), forKey: "zoom")
        }
    }

    /// The outline and counts can lag a moment behind fast typing; the page itself never does.
    private func scheduleSummary() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.updateSummary() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    func updateSummary() {
        pending?.cancel()
        let elements = text.elements
        let printed = Paginator(paper: text.paper).paginate(elements)
        var items = OutlineItem.items(elements)
        for i in items.indices {
            items[i].page = printed.pageOfElement[items[i].elements.lowerBound] + 1
            items[i].eighths = printed.eighths(items[i].elements, paper: text.paper)
        }
        if model.items != items { model.items = items }
        model.pageCount = printed.pages.count
        model.words = elements.reduce(0) { $0 + ($1.kind.isPrinted ? ScriptStatistics.wordCount($1.text) : 0) }
        selectionChanged()
    }

    private func selectionChanged() {
        let index = text.currentElement
        let item = model.items.last { $0.elements.lowerBound <= index }?.id
        if model.currentItem != item { model.currentItem = item }
        let page = min(text.currentPage + 1, max(model.pageCount, 1))
        if model.page != page { model.page = page }
        let kind = text.currentKind
        if model.kind != kind { model.kind = kind }
    }

    func moveItem(from: Int, to: Int) {
        updateSummary()
        guard model.items.indices.contains(from) else { return }
        var order = Array(model.items.indices)
        order.move(fromOffsets: IndexSet(integer: from), toOffset: to)
        text.reorder(model.items, order: order)
        updateSummary()
    }

    func setSynopsis(_ value: String, itemID: Int) {
        updateSummary()
        guard let item = model.items.first(where: { $0.id == itemID }) else { return }
        text.setSynopsis(value, of: item)
        updateSummary()
    }
}

private extension Array {
    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moved = source.map { self[$0] }
        let target = destination - source.count { $0 < destination }
        for i in source.reversed() { remove(at: i) }
        insert(contentsOf: moved, at: target)
    }
}
