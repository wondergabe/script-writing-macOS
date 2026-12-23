import AppKit
import Combine
import ScriptCore
import SwiftUI

final class ScriptWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSDraggingDestination {
    let editor = EditorViewController()
    private let content = NSViewController()
    private var cards: NSView!
    private(set) var startView: NSView!
    private let elementPicker = NSPopUpButton()
    private let modePicker = NSSegmentedControl(labels: ["Script", "Cards"], trackingMode: .selectOne, target: nil, action: nil)
    private var watching: Set<AnyCancellable> = []
    private weak var script: ScriptDocument?

    init(document: ScriptDocument, elements: [Element]) {
        script = document
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        super.init(window: window)
        window.delegate = self
        window.minSize = NSSize(width: 760, height: 480)
        window.tabbingMode = .automatic
        window.registerForDraggedTypes([.fileURL])
        window.toolbarStyle = .unified

        buildContent()
        document.sharing.$notice.compactMap { $0 }.sink { [weak self] text in
            guard let window = self?.window, window.isVisible, text != "Sharing has stopped." else { return }
            let alert = NSAlert()
            alert.messageText = "This script is no longer shared with you"
            alert.informativeText = text
            alert.beginSheetModal(for: window)
        }.store(in: &watching)
        let split = NSSplitViewController()
        let sidebar = NSHostingController(rootView: SidebarView(model: editor.model))
        sidebar.sizingOptions = [] // the window decides its size, not the list
        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 200
        side.maximumThickness = 400
        split.addSplitViewItem(side)
        split.addSplitViewItem(NSSplitViewItem(viewController: content))
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size ?? NSSize(width: 1280, height: 860)
        let size = NSSize(width: min(1160, screen.width - 40), height: min(860, screen.height - 40))
        split.view.frame = NSRect(origin: .zero, size: size)
        window.contentViewController = split
        window.setContentSize(size)
        split.splitView.setPosition(250, ofDividerAt: 0)
        window.center()
        shouldCascadeWindows = true

        let toolbar = NSToolbar(identifier: "ScriptToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.centeredItemIdentifiers = [Item.mode]
        window.toolbar = toolbar

        editor.text.load(elements)
        editor.updateSummary()
        window.initialFirstResponder = editor.text
        window.makeFirstResponder(editor.text)
        editor.model.$kind.sink { [weak self] in self?.showKind($0) }.store(in: &watching)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    private func buildContent() {
        let root = NSView()
        content.view = root
        content.addChild(editor)
        let status = NSHostingView(rootView: StatusBar(model: editor.model))
        status.sizingOptions = []
        let board = NSHostingView(rootView: CardsView(model: editor.model) { [weak self] id in
            self?.setMode(cards: false)
            self?.editor.text.show(element: id)
        })
        board.sizingOptions = []
        cards = board
        cards.isHidden = true
        let start = NSHostingView(rootView: StartView(model: editor.model))
        start.sizingOptions = [.intrinsicContentSize]
        start.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        startView = start
        for v in [editor.view, cards!, status, start] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        for v in [editor.view, cards!] {
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                v.topAnchor.constraint(equalTo: root.topAnchor), v.bottomAnchor.constraint(equalTo: status.topAnchor),
            ])
        }
        // Below the first line of the page, however far it is zoomed.
        let clear = start.topAnchor.constraint(greaterThanOrEqualTo: root.safeAreaLayoutGuide.topAnchor, constant: 190)
        let middle = start.centerYAnchor.constraint(equalTo: editor.view.centerYAnchor, constant: 30)
        middle.priority = .defaultLow
        editor.model.$zoom.sink { clear.constant = 104 * $0 + 48 }.store(in: &watching)
        editor.model.$isBlank.combineLatest(editor.model.$showingCards).sink { [weak start] blank, cards in
            start?.isHidden = !blank || cards
        }.store(in: &watching)
        statusHeight = status.heightAnchor.constraint(equalToConstant: 28)
        status.clipsToBounds = true
        NSLayoutConstraint.activate([
            clear, middle, start.bottomAnchor.constraint(lessThanOrEqualTo: status.topAnchor, constant: -8), start.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor), status.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor), statusHeight,
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 480),
        ])
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { script?.undoManager }
    func windowDidResignKey(_ notification: Notification) { editor.text.hidePopup() }

    // MARK: Dropping files anywhere in the window

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { ScriptImport.files(sender).isEmpty ? [] : .copy }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool { ScriptImport.drop(sender) }

    // MARK: Toolbar

    private enum Item {
        static let element = NSToolbarItem.Identifier("element")
        static let mode = NSToolbarItem.Identifier("mode")
        static let title = NSToolbarItem.Identifier("title")
        static let report = NSToolbarItem.Identifier("report")
        static let share = NSToolbarItem.Identifier("share")
        static let export = NSToolbarItem.Identifier("export")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Item.element, .flexibleSpace, Item.mode, .flexibleSpace, Item.title, Item.report, .space, Item.export, Item.share]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        func button(_ label: String, _ symbol: String, _ action: Selector, _ target: AnyObject?) {
            item.label = label
            item.toolTip = label
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.isBordered = true
            item.action = action
            item.target = target
        }
        switch id {
        case Item.element:
            elementPicker.removeAllItems()
            for kind in MainMenu.writingKinds + MainMenu.otherKinds {
                elementPicker.addItem(withTitle: kind.title)
                elementPicker.lastItem?.representedObject = kind.rawValue
            }
            elementPicker.target = self
            elementPicker.action = #selector(pickElement)
            elementPicker.setAccessibilityLabel("Element type")
            item.view = elementPicker
            item.label = "Element"
            item.toolTip = "Element type of the current line"
            showKind(editor.model.kind)
        case Item.mode:
            modePicker.target = self
            modePicker.action = #selector(pickMode)
            modePicker.selectedSegment = 0
            item.view = modePicker
            item.label = "View"
        case Item.title: button("Title Page", "doc.text", #selector(editTitlePage(_:)), self)
        case Item.report: button("Script Report", "chart.bar", #selector(showReport(_:)), self)
        case Item.share:
            let host = NSHostingView(rootView: ShareButton(model: script?.sharing ?? SharingModel()) { [weak self] in self?.writeTogether(nil) })
            item.view = host
            item.label = "Write Together"
            shareView = host
        case Item.export:
            let export = NSMenuToolbarItem(itemIdentifier: id)
            export.label = "Export"
            export.toolTip = "Export or print"
            export.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Export")
            export.showsIndicator = false
            let menu = NSMenu()
            func add(_ title: String, _ symbol: String, _ action: Selector) {
                let i = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                i.target = script
            }
            add("PDF…", "doc.richtext", #selector(ScriptDocument.exportPDF(_:)))
            add("Final Draft…", "doc.badge.arrow.up", #selector(ScriptDocument.exportFDX(_:)))
            menu.addItem(.separator())
            add("Print…", "printer", #selector(NSDocument.printDocument(_:)))
            export.menu = menu
            return export
        default: return nil
        }
        return item
    }

    private func showKind(_ kind: ElementKind) {
        let i = elementPicker.indexOfItem(withRepresentedObject: kind.rawValue)
        if i >= 0 { elementPicker.selectItem(at: i) }
    }

    @objc private func pickElement() {
        guard let raw = elementPicker.selectedItem?.representedObject as? String, let kind = ElementKind(rawValue: raw) else { return }
        editor.text.setKindOfSelection(kind)
        window?.makeFirstResponder(editor.text)
    }

    @objc private func pickMode() { setMode(cards: modePicker.selectedSegment == 1) }

    // MARK: Views

    private func setMode(cards show: Bool) {
        if show, editor.text.isFocusing { toggleFocus(nil) }
        window?.makeFirstResponder(nil) // commits a synopsis that is still being typed
        editor.updateSummary()
        cards.isHidden = !show
        editor.model.showingCards = show
        editor.view.isHidden = show
        elementPicker.isEnabled = !show
        modePicker.selectedSegment = show ? 1 : 0
        if !show { window?.makeFirstResponder(editor.text) }
    }

    @objc func showScript(_ sender: Any?) { setMode(cards: false) }
    @objc func showCards(_ sender: Any?) { setMode(cards: true) }
    @objc func zoomIn(_ sender: Any?) { editor.zoom += 0.125 }
    @objc func zoomOut(_ sender: Any?) { editor.zoom -= 0.125 }
    @objc func zoomActual(_ sender: Any?) { editor.zoom = 1 }

    /// Hides everything but the page and fades the rest of the script.
    @objc func toggleFocus(_ sender: Any?) {
        let on = !editor.text.isFocusing
        if on, !cards.isHidden { setMode(cards: false) }
        editor.text.isFocusing = on
        statusHeight.constant = on ? 0 : 28
        if let side = (window?.contentViewController as? NSSplitViewController)?.splitViewItems.first {
            if on { hadSidebar = !side.isCollapsed }
            side.animator().isCollapsed = on || !hadSidebar
        }
        window?.makeFirstResponder(editor.text)
    }

    private var hadSidebar = true
    private var statusHeight: NSLayoutConstraint!

    @objc func checkFormat(_ sender: Any?) {
        if editor.text.isFocusing { toggleFocus(nil) }
        editor.model.checking = true
    }

    @objc func jotDown(_ sender: Any?) {
        let text = editor.text, p = NSPopover()
        text.hidePopup()
        text.scrollRangeToVisible(text.selectedRange())
        p.behavior = .transient
        let host = NSHostingController(rootView: JotView { [weak self, weak p] thought in
            p?.close()
            self?.editor.text.jot(thought)
            self?.window?.makeFirstResponder(self?.editor.text)
        })
        p.contentViewController = host
        p.contentSize = host.view.fittingSize // otherwise it opens tall and shrinks away from the caret
        jotting = p
        p.show(relativeTo: text.caretRect, of: text, preferredEdge: .maxY)
        p.contentViewController?.view.window?.makeKey() // so that typing goes into it and not the script
    }

    private(set) var jotting: NSPopover?

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleFocus(_:)): item.state = editor.text.isFocusing ? .on : .off
        case #selector(jotDown(_:)): return cards.isHidden
        case #selector(showScript(_:)): item.state = cards.isHidden ? .on : .off
        case #selector(showCards(_:)): item.state = cards.isHidden ? .off : .on
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(zoomActual(_:)): return cards.isHidden
        default: break
        }
        return true
    }

    private weak var shareView: NSView?
    private var popover: NSPopover?

    @objc func writeTogether(_ sender: Any?) {
        guard let script else { return }
        if let popover, popover.isShown { popover.close(); return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = NSHostingController(rootView: SharePanel(model: script.sharing, script: script))
        popover = p
        if let shareView, shareView.window != nil {
            p.show(relativeTo: shareView.bounds, of: shareView, preferredEdge: .minY)
        } else if let view = window?.contentView {
            p.show(relativeTo: NSRect(x: view.bounds.maxX - 40, y: view.bounds.maxY - 1, width: 1, height: 1), of: view, preferredEdge: .minY)
        }
    }

    private func present<V: View>(_ make: (@escaping () -> Void) -> V) {
        guard let host = window?.contentViewController else { return }
        weak var shown: NSViewController?
        let controller = NSHostingController(rootView: make { if let shown { host.dismiss(shown) } })
        shown = controller
        host.presentAsSheet(controller)
    }

    @objc func editTitlePage(_ sender: Any?) {
        guard let script else { return }
        present { close in
            TitlePageForm(page: script.titlePage, onSave: { script.setTitlePage($0); close() }, onCancel: close)
        }
    }

    @objc func showReport(_ sender: Any?) {
        editor.updateSummary()
        let stats = ScriptStatistics(editor.text.elements, pages: editor.model.pageCount)
        present { close in ReportView(stats: stats, onClose: close) }
    }
}
