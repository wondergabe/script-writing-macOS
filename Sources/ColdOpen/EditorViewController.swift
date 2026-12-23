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
    /// What Tab would do now.
    @Published var tabKind: ElementKind = .action
    @Published var showingCards = false
    /// Nothing has been written yet.
    @Published var isBlank = true
    @Published var zoom: CGFloat = 1
    /// What the script has that isn't in standard format, leaving out the line being written while the list is closed.
    @Published var issues: [FormatIssue] = []
    @Published var ignored: [FormatIssue] = []
    @Published var checksOff: [FormatRule] = []
    @Published var checking = false
    @Published var notes: [ScriptNote] = []
    weak var editor: EditorViewController?
}

struct ScriptNote: Identifiable, Equatable {
    var id: Int
    var text: String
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
        text.onContentChange = { [weak self] in
            self?.checkBlank()
            self?.scheduleSummary()
        }
        text.onFix = { [weak self] in self?.fix($0) }
        text.onIgnore = { [weak self] in self?.ignore($0) }
        text.onSelectionChange = { [weak self] in self?.selectionChanged() }
        NotificationCenter.default.addObserver(self, selector: #selector(paperChanged), name: .paperChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.magnification = chosenZoom
        model.zoom = scroll.magnification
        NotificationCenter.default.addObserver(self, selector: #selector(pinched), name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
    }

    private var isPlaced = false
    private var fittedWidth: CGFloat = 0

    private var chosenZoom: CGFloat {
        let saved = UserDefaults.standard.double(forKey: "zoom")
        return saved > 0 ? saved : 1.25
    }

    /// In a window too narrow for the chosen zoom the page shrinks to fit, and grows back when there is room.
    private func fitWidth() {
        let width = scroll.contentView.frame.width
        guard width > 0, text.frame.width > 0, width != fittedWidth else { return }
        fittedWidth = width
        let fitting = max(scroll.minMagnification, min(chosenZoom, width / text.frame.width))
        if abs(fitting - scroll.magnification) > 0.001 { magnify(to: fitting) }
    }

    private func magnify(to value: CGFloat) {
        scroll.setMagnification(value, centeredAt: NSPoint(x: text.bounds.midX, y: scroll.contentView.bounds.midY))
        model.zoom = scroll.magnification
    }

    /// Starts at the very top, below the toolbar that pages scroll under.
    override func viewDidLayout() {
        super.viewDidLayout()
        fitWidth()
        guard !isPlaced, view.window != nil, scroll.contentInsets.top > 0 else { return }
        isPlaced = true
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: -scroll.contentView.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    @objc private func pinched() { zoom = scroll.magnification }

    private func checkBlank() {
        let blank = text.string.allSatisfy(\.isNewline) && text.string.count < 3
        if model.isBlank != blank { model.isBlank = blank }
    }

    func zoomToWidth() { zoom = scroll.contentView.frame.width / text.frame.width }

    @objc private func scrolled() { text.hidePopup() }

    @objc private func paperChanged() {
        text.paper = .preferred
        updateSummary()
    }

    var zoom: CGFloat {
        get { scroll.magnification }
        set {
            magnify(to: newValue)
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
        checkBlank()
        let elements = text.elements
        let printed = Paginator(paper: text.paper).paginate(elements)
        var items = OutlineItem.items(elements)
        for i in items.indices {
            items[i].page = printed.pageOfElement[items[i].elements.lowerBound] + 1
            items[i].eighths = printed.eighths(items[i].elements, paper: text.paper)
        }
        if model.items != items { model.items = items }
        let notes = elements.enumerated().filter { $1.kind == .note && !$1.text.isEmpty }.map { ScriptNote(id: $0.offset, text: $0.element.text) }
        if model.notes != notes { model.notes = notes }
        let off = FormatChoices.off
        let found = FormatChoices.split(FormatCheck.issues(elements, without: off))
        allIssues = found.shown
        if model.ignored != found.ignored { model.ignored = found.ignored }
        let list = FormatRule.allCases.filter(off.contains)
        if model.checksOff != list { model.checksOff = list }
        text.marks = Dictionary(allIssues.filter { !$0.isSuggestion }.map { ($0.elements.lowerBound, $0) }) { first, _ in first }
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
        let issues = model.checking ? allIssues : allIssues.filter { !$0.elements.contains(index) }
        if model.issues != issues { model.issues = issues }
        let kind = text.currentKind
        if model.kind != kind { model.kind = kind }
        if model.tabKind != text.tabResult { model.tabKind = text.tabResult }
    }

    private var allIssues: [FormatIssue] = []

    func fix(_ issue: FormatIssue) {
        updateSummary()
        guard let fix = issue.fix, allIssues.contains(issue) else { return }
        text.replace(elements: issue.elements, with: fix, named: "Fix Format")
        updateSummary()
    }

    func ignore(_ issue: FormatIssue) {
        FormatChoices.ignore(issue)
        updateSummary()
    }

    /// Everything that can be put right without a decision, as one step to undo.
    func fixAll(where wanted: @escaping (FormatIssue) -> Bool = { _ in true }) {
        updateSummary()
        let off = FormatChoices.off
        let allowed: (FormatIssue) -> Bool = { wanted($0) && !off.contains($0.rule) && !FormatChoices.split([$0]).shown.isEmpty }
        text.undoManager?.beginUndoGrouping()
        // In one piece when writing alone. With someone else in the script, line by line, so that their place and words are left alone.
        if text.session == nil {
            let here = text.currentElement
            let result = FormatCheck.fixed(text.elements, keep: here, where: allowed)
            text.replaceAround(result.elements, old: here, new: result.keep ?? here)
        }
        for _ in 0..<500 {
            guard let issue = FormatCheck.issues(text.elements, without: off).first(where: { $0.isCertain && $0.fix != nil && allowed($0) }) else { break }
            text.replace(elements: issue.elements, with: issue.fix!, named: "Fix Format")
        }
        text.undoManager?.endUndoGrouping()
        text.undoManager?.setActionName("Fix Format")
        updateSummary()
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
