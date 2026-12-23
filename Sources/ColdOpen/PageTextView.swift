import AppKit
import ScriptCore

/// The screenplay editor. The text always ends with one extra "\n" that the insertion point can't
/// pass, so every paragraph, even an empty last one, has a character that carries its element type.
final class PageTextView: NSTextView, NSTextStorageDelegate, NSLayoutManagerDelegate {
    static let elementsType = NSPasteboard.PasteboardType("com.wondergabe.coldopen.elements")

    var paper: Paper = .letter { didSet { geometry = SheetGeometry(paper: paper); repaginate(force: true) } }
    private(set) var geometry = SheetGeometry(paper: .letter)
    private(set) var elements: [Element] = []
    private(set) var starts: [Int] = []
    private(set) var pagination = Pagination(pages: [Page()], pageOfElement: [], linesOfElement: [])
    private var pageStarts: Set<Int> = []

    /// The first mistake in each paragraph that has one, shown as a dot in the margin.
    var marks: [Int: FormatIssue] = [:] { didSet { if marks != oldValue { needsDisplay = true } } }
    var onFix: ((FormatIssue) -> Void)?
    var onIgnore: ((FormatIssue) -> Void)?

    var onContentChange: (() -> Void)?
    var onSelectionChange: (() -> Void)?

    /// Set while the script is shared. Undo then belongs to the session, because other people's edits
    /// move the text that the standard undo would write back to.
    weak var session: CoWritingSession? {
        didSet {
            undoManager?.removeAllActions(withTarget: self)
            undoManager?.removeAllActions(withTarget: storage)
            allowsUndo = session == nil
        }
    }

    private func recordUndo(_ action: @escaping (PageTextView) -> Void) {
        guard session == nil else { return }
        undoManager?.registerUndo(withTarget: self, handler: action)
    }

    @objc func undo(_ sender: Any?) {
        if let session { session.undo() } else { undoManager?.undo() }
        // Taking back a conversion says the line was right as typed, so it isn't converted again.
        if let loosened, currentKind == .action, string_.substring(with: content(at: selectedRange().location)).trimmingCharacters(in: .whitespaces) == loosened {
            declined.insert(loosened)
            self.loosened = nil
        }
    }
    @objc func redo(_ sender: Any?) { if let session { session.redo() } else { undoManager?.redo() } }

    private lazy var popup = SuggestionPopup { [weak self] in self?.pick($0, thenReturn: true) }
    private var pageContainer: PageContainer { textContainer as! PageContainer }
    private var storage: NSTextStorage { textStorage! }
    private var string_: NSString { storage.string as NSString }

    // MARK: Setup

    static func make() -> PageTextView {
        let storage = NSTextStorage(string: "\n", attributes: Styling.attributes(ParagraphMeta(.sceneHeading)))
        let layout = NSLayoutManager()
        let container = PageContainer(size: NSSize(width: Paper.letter.width, height: 10_000_000))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = PageTextView(frame: NSRect(x: 0, y: 0, width: 668, height: 836), textContainer: container)
        view.retainedStorage = storage
        view.setUp()
        return view
    }

    private var retainedStorage: NSTextStorage?

    private func setUp() {
        storage.delegate = self
        layoutManager!.delegate = self
        layoutManager!.usesFontLeading = false
        textContainerInset = NSSize(width: SheetGeometry.side, height: SheetGeometry.gap)
        isVerticallyResizable = false
        isHorizontallyResizable = false
        autoresizingMask = []
        minSize = .zero
        drawsBackground = true
        backgroundColor = Styling.desk
        insertionPointColor = .controlAccentColor
        isRichText = true
        importsGraphics = false
        allowsUndo = true
        usesFontPanel = false
        usesRuler = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        inlinePredictionType = .no
        smartInsertDeleteEnabled = false
        isContinuousSpellCheckingEnabled = UserDefaults.standard.object(forKey: "spelling") as? Bool ?? true
        setAccessibilityLabel("Script")
        repaginate(force: true)
    }

    override func toggleContinuousSpellChecking(_ sender: Any?) {
        super.toggleContinuousSpellChecking(sender)
        UserDefaults.standard.set(isContinuousSpellCheckingEnabled, forKey: "spelling")
    }

    func load(_ elements: [Element]) {
        let list = elements.isEmpty ? [Element(.sceneHeading, "")] : elements
        let text = Styling.attributed(list)
        text.append(NSAttributedString(string: "\n", attributes: Styling.attributes(ParagraphMeta(list.last!))))
        storage.setAttributedString(text)
        edited = nil
        undoManager?.removeAllActions(withTarget: storage)
        repaginate(force: true)
        setSelectedRange(NSRange(location: 0, length: 0))
        onContentChange?()
    }

    // MARK: Paragraph lookup

    private func paragraph(at location: Int) -> NSRange {
        string_.paragraphRange(for: NSRange(location: min(location, storage.length - 1), length: 0))
    }

    /// The paragraph without its line ending.
    private func content(at location: Int) -> NSRange {
        var r = paragraph(at: location)
        if r.length > 0 { r.length -= 1 }
        return r
    }

    private func meta(at location: Int) -> ParagraphMeta { Styling.meta(storage, at: paragraph(at: location).location) }

    var currentKind: ElementKind { meta(at: selectedRange().location).kind }

    func elementIndex(at location: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= location { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    var currentElement: Int { elementIndex(at: selectedRange().location) }

    // MARK: Pages

    func repaginate(force: Bool = false) {
        (elements, starts) = Styling.elements(storage)
        let result = Paginator(paper: paper, mode: .editor).paginate(elements)
        pagination = result
        let bands = geometry.bands(result.pages)
        var tops: Set<Int> = []
        for page in result.pages {
            if let line = page.lines.lazy.compactMap({ $0 }).first(where: { !$0.isGenerated }), line.offset == 0 {
                tops.insert(starts[line.element])
            }
        }

        if force || bands != pageContainer.bands || tops != pageStarts {
            // Lay out again from the first page whose edges moved.
            var from = 0
            if !force {
                let old = pageContainer.bands
                let same = zip(old, bands).prefix { $0 == $1 }.count
                let page = max(0, min(same, result.pages.count) - 2)
                if let line = result.pages[page].lines.lazy.compactMap({ $0 }).first { from = starts[line.element] }
            }
            pageContainer.bands = bands
            pageStarts = tops
            let range = NSRange(location: from, length: storage.length - from)
            layoutManager!.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        let size = NSSize(width: geometry.viewWidth, height: geometry.height(pages: result.pages.count))
        if frame.size != size {
            pageContainer.size.width = paper.width
            setFrameSize(size)
        }
        needsDisplay = true
    }

    func layoutManager(_ layoutManager: NSLayoutManager, paragraphSpacingBeforeGlyphAt glyphIndex: Int,
                       withProposedLineFragmentRect rect: NSRect) -> CGFloat {
        let at = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard at < storage.length, !pageStarts.contains(at) else { return 0 }
        let kind = Styling.meta(storage, at: at).kind
        var lines = Metrics.of(kind).before
        if kind == .lyrics, at > 0 {
            let above = meta(at: at - 1).kind
            if !above.continuesSpeech, above != .character { lines = 1 }
        }
        return CGFloat(lines) * Metrics.lineHeight
    }

    /// Distance from the top of the view to the line where an element starts.
    func offset(ofElement index: Int) -> CGFloat {
        for (p, page) in pagination.pages.enumerated() {
            for (row, line) in page.lines.enumerated() {
                if let line, !line.isGenerated, line.element == index {
                    return geometry.y(page: p, row: row) + SheetGeometry.gap
                }
            }
        }
        return 0
    }

    /// The first element that starts at or below a height, and where it starts.
    private func firstVisible(below height: CGFloat) -> (element: Int, y: CGFloat)? {
        for p in max(0, Int((height - SheetGeometry.gap) / geometry.stride))..<max(pagination.pages.count, 1) where p < pagination.pages.count {
            for (row, line) in pagination.pages[p].lines.enumerated() {
                let y = geometry.y(page: p, row: row) + SheetGeometry.gap
                if y >= height, let line, !line.isGenerated, line.offset == 0 { return (line.element, y) }
            }
        }
        return nil
    }

    func show(element index: Int) {
        guard index < starts.count else { return }
        layoutManager!.ensureLayout(forCharacterRange: NSRange(location: 0, length: starts[index] + 1))
        setSelectedRange(NSRange(location: NSMaxRange(content(at: starts[index])), length: 0))
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: offset(ofElement: index) - 60 - clip.contentInsets.top), size: clip.bounds.size)).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
        window?.makeFirstResponder(self)
    }

    var currentPage: Int {
        let index = currentElement
        let offset = selectedRange().location - (starts.isEmpty ? 0 : starts[index])
        var found = index < pagination.pageOfElement.count ? pagination.pageOfElement[index] : 0
        while found + 1 < pagination.pages.count,
              let first = pagination.pages[found + 1].lines.lazy.compactMap({ $0 }).first(where: { !$0.isGenerated }),
              first.element == index, first.offset <= offset { found += 1 }
        return found
    }

    // MARK: Drawing

    override func drawBackground(in rect: NSRect) {
        Styling.desk.setFill()
        rect.fill()
        let small = Styling.attributes(ParagraphMeta(.action)).merging([.foregroundColor: Styling.faint]) { $1 }
        for (p, page) in pagination.pages.enumerated() {
            let sheet = geometry.sheet(p)
            guard sheet.insetBy(dx: -8, dy: -8).intersects(rect) else { continue }
            // A soft shadow from a few faint outlines, because a real blur is slow to redraw while typing.
            NSColor.black.withAlphaComponent(0.013).setFill()
            for spread in 1...6 {
                let s = CGFloat(spread)
                NSBezierPath(roundedRect: sheet.insetBy(dx: -s, dy: -s).offsetBy(dx: 0, dy: 1.5), xRadius: 2 + s, yRadius: 2 + s).fill()
            }
            let shape = NSBezierPath(roundedRect: sheet, xRadius: 2, yRadius: 2)
            Styling.paper.setFill()
            shape.fill()
            Styling.paperEdge.setStroke()
            shape.lineWidth = 0.5
            shape.stroke()

            func write(_ s: String, x: CGFloat, y: CGFloat) {
                (s as NSString).draw(at: NSPoint(x: sheet.minX + x, y: y), withAttributes: small)
            }
            if p > 0 {
                let label = "\(p + 1)."
                write(label, x: 540 - CGFloat(label.count) * 7.2, y: sheet.minY + 36)
            }
            for (row, line) in page.lines.enumerated() {
                guard let line else { continue }
                let y = geometry.y(page: p, row: row) + SheetGeometry.gap
                if line.isGenerated {
                    write(line.text, x: line.segments[0].x, y: y)
                    continue
                }
                if let number = line.sceneNumber {
                    write(number, x: 54, y: y)
                    write(number, x: 547, y: y)
                }
                guard line.element < elements.count else { continue }
                if line.offset == 0, marks[line.element] != nil, !isFocusing, line.element != currentElement {
                    NSColor.systemOrange.setFill()
                    NSBezierPath(ovalIn: markRect(y)).fill()
                }
                switch elements[line.element].kind {
                case .note:
                    Styling.noteFill.setFill()
                    NSRect(x: sheet.minX + 100, y: y, width: 448, height: 12).fill()
                case .pageBreak:
                    Styling.faint.withAlphaComponent(0.5).setFill()
                    NSRect(x: sheet.minX + 108, y: y + 6, width: 170, height: 0.5).fill()
                    NSRect(x: sheet.minX + 370, y: y + 6, width: 170, height: 0.5).fill()
                    write("PAGE BREAK", x: 288, y: y)
                case .character where elements[line.element].dual:
                    write("⇄", x: 236, y: y)
                default: break
                }
            }
        }
        drawCurrentLine()
    }

    // MARK: Focus

    /// Fades everything but the line or speech being written, and keeps it at a steady height in the window.
    var isFocusing = false {
        didSet {
            needsDisplay = true
            if isFocusing { holdCaretStill() }
        }
    }

    /// The paragraphs that belong with the current one: a cue and all of its speech.
    private var currentBlock: ClosedRange<Int> {
        var first = min(currentElement, max(elements.count - 1, 0)), last = first
        guard elements.indices.contains(first), elements[first].kind == .character || elements[first].kind.continuesSpeech else { return first...last }
        while first > 0, elements[first].kind.continuesSpeech { first -= 1 }
        while last + 1 < elements.count, elements[last + 1].kind.continuesSpeech { last += 1 }
        return first...last
    }

    override func draw(_ dirty: NSRect) {
        super.draw(dirty)
        guard isFocusing, !elements.isEmpty else { return }
        let block = currentBlock, top = offset(ofElement: block.lowerBound) - 3
        var bottom = CGFloat.greatestFiniteMagnitude
        if block.upperBound + 1 < elements.count {
            let next = block.upperBound + 1
            bottom = offset(ofElement: next) - CGFloat(Metrics.of(elements[next].kind).before) * Metrics.lineHeight + 1
        }
        Styling.paper.withAlphaComponent(0.65).setFill()
        for p in pagination.pages.indices {
            let sheet = geometry.sheet(p).insetBy(dx: 1, dy: 1)
            guard sheet.intersects(dirty) else { continue }
            // Compared before making a rectangle, which would turn a negative height into a positive one.
            for (from, to) in [(sheet.minY, min(top, sheet.maxY)), (max(bottom, sheet.minY), sheet.maxY)] where to > from {
                NSRect(x: sheet.minX, y: from, width: sheet.width, height: to - from).intersection(dirty).fill(using: .sourceOver)
            }
        }
    }

    private func holdCaretStill() {
        guard isFocusing, let clip = enclosingScrollView?.contentView, storage.length > 0 else { return }
        layoutManager!.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(selectedRange().location + 1, storage.length)))
        let y = caretPoint(min(selectedRange().location, storage.length - 1)).y - clip.bounds.height * 0.45
        clip.scroll(to: clip.constrainBoundsRect(NSRect(x: clip.bounds.minX, y: y, width: clip.bounds.width, height: clip.bounds.height)).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Faint words on an empty line that say what goes there.
    static func prompt(for kind: ElementKind) -> String {
        switch kind {
        case .sceneHeading: return "INT. or EXT., then the place and time"
        case .action: return "What happens? Or type a name and a colon to speak"
        case .character: return "Who is speaking?"
        case .dialogue: return "What do they say?"
        case .transition: return "CUT TO:"
        case .shot: return "CLOSE ON"
        case .centered: return "Centered text"
        case .lyrics: return "Lyrics"
        case .section: return "Name of the act or sequence"
        case .synopsis: return "What this scene is about"
        case .note: return "A note only you will see"
        case .omitted: return "Text to leave out"
        case .parenthetical, .pageBreak: return ""
        }
    }

    private static let chipFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)

    /// The label in the left margin that names the current line. Clicking it changes the element.
    private var chip: (rect: NSRect, title: String)? {
        let index = currentElement
        guard index < elements.count, elements[index].sceneNumber == nil else { return nil }
        let title = elements[index].kind.title
        let size = (title as NSString).size(withAttributes: [.font: Self.chipFont])
        let y = offset(ofElement: index)
        return (NSRect(x: SheetGeometry.side + 96 - size.width - 12, y: y - 1, width: size.width + 12, height: 14), title)
    }

    private func drawCurrentLine() {
        let index = currentElement
        if let chip {
            NSColor.controlAccentColor.withAlphaComponent(0.13).setFill()
            NSBezierPath(roundedRect: chip.rect, xRadius: 7, yRadius: 7).fill()
            (chip.title as NSString).draw(at: NSPoint(x: chip.rect.minX + 6, y: chip.rect.minY + 1),
                                          withAttributes: [.font: Self.chipFont, .foregroundColor: Styling.outline])
        }
        guard index < elements.count, elements[index].text.isEmpty, !hasMarkedText() else { return }
        let kind = elements[index].kind, m = Metrics.of(kind), text = Self.prompt(for: kind)
        let slack = Double(m.width - text.count) * Metrics.charWidth
        let x = m.left + (m.align == .left ? 0 : m.align == .right ? slack : slack / 2)
        (text as NSString).draw(at: NSPoint(x: SheetGeometry.side + x, y: offset(ofElement: index) - 2),
                                withAttributes: [.font: Styling.font([]), .foregroundColor: Styling.faint.withAlphaComponent(0.75)])
    }

    private func markRect(_ y: CGFloat) -> NSRect { NSRect(x: SheetGeometry.side + 91, y: y + 3, width: 6, height: 6) }

    private func showMark(at point: NSPoint) -> Bool {
        guard !isFocusing, let (index, issue) = marks.first(where: { $0.key != currentElement && markRect(offset(ofElement: $0.key)).insetBy(dx: -5, dy: -5).contains(point) }) else { return false }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(withTitle: issue.title, action: nil, keyEquivalent: "").isEnabled = false
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = issue
        }
        if issue.fix != nil { add(issue.action, #selector(fixMark(_:))) }
        if !issue.excerpt.isEmpty { add("Ignore", #selector(ignoreMark(_:))) }
        menu.popUp(positioning: nil, at: NSPoint(x: markRect(0).minX, y: offset(ofElement: index) + 14), in: self)
        return true
    }

    @objc private func fixMark(_ item: NSMenuItem) { if let issue = item.representedObject as? FormatIssue { onFix?(issue) } }
    @objc private func ignoreMark(_ item: NSMenuItem) { if let issue = item.representedObject as? FormatIssue { onIgnore?(issue) } }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if showMark(at: point) { return }
        if let chip, chip.rect.insetBy(dx: -3, dy: -3).contains(point) {
            let menu = NSMenu()
            for (n, kind) in (MainMenu.writingKinds + MainMenu.otherKinds).enumerated() {
                if n == MainMenu.writingKinds.count { menu.addItem(.separator()) }
                let item = NSMenuItem(title: kind.title, action: #selector(setElement(_:)), keyEquivalent: n < MainMenu.writingKinds.count ? "\(n + 1)" : "")
                item.representedObject = kind.rawValue
                item.target = self
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: chip.rect.minX, y: chip.rect.maxY + 2), in: self)
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: Keeping paragraphs whole

    /// Text edited since paragraphs were last made uniform.
    private var edited: NSRange?

    func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        edited = edited.map { NSUnionRange($0, editedRange) } ?? editedRange
        // Dictation, input methods and other outside changes may never call didChangeText.
        DispatchQueue.main.async { [weak self] in
            if let self, self.edited != nil { self.contentChanged() }
        }
    }

    /// The script as it is right now, for saving and exporting.
    func currentElements() -> [Element] {
        if edited != nil { contentChanged() }
        return elements
    }

    // Text from accessibility clients goes through the same rules as typing.
    override func setAccessibilitySelectedText(_ text: String?) {
        guard let text else { return }
        if text == "\n" || text == "\r" {
            insertNewline(nil)
        } else if text == "\t" {
            insertTab(nil)
        } else if text.contains(where: \.isNewline) {
            insertPlain(text)
        } else if text.isEmpty {
            if selectedRange().length > 0 { delete(nil) }
        } else {
            insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    override func setAccessibilityValue(_ value: Any?) {
        guard let text = (value as? NSAttributedString)?.string ?? value as? String else { return }
        selectAll(nil)
        setAccessibilitySelectedText(text)
    }

    /// Gives each edited paragraph the type of its first character. This waits until the edit is
    /// over, because changing attributes during one makes the text view misplace the insertion point.
    private func unifyParagraphs() {
        guard let range = edited, storage.length > 0 else { return }
        edited = nil
        let from = min(range.location, storage.length - 1)
        let all = string_.paragraphRange(for: NSRange(location: from, length: min(NSMaxRange(range), storage.length) - from))
        storage.beginEditing()
        var at = all.location
        while at < NSMaxRange(all) {
            let p = paragraph(at: at)
            let meta = Styling.meta(storage, at: p.location)
            var uniform = NSRange()
            let found = storage.attribute(.paragraphMeta, at: p.location, longestEffectiveRange: &uniform, in: p) as? ParagraphMeta
            if found == nil || uniform != p { storage.addAttributes(Styling.paragraph(meta), range: p) }
            at = NSMaxRange(p)
        }
        storage.enumerateAttribute(.font, in: all) { value, r, _ in
            let font = value as? NSFont
            if font?.familyName != Styling.font([]).familyName {
                storage.addAttribute(.font, value: Styling.font(font.map { Styling.style(of: [.font: $0]) } ?? []), range: r)
            }
        }
        storage.endEditing()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let end = max(0, storage.length - 1)
        let clamped = ranges.map { value -> NSValue in
            let r = value.rangeValue
            let start = min(r.location, end)
            return NSValue(range: NSRange(location: start, length: min(NSMaxRange(r), end) - start))
        }
        super.setSelectedRanges(clamped, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting {
            fixTypingAttributes()
            popupIfMoved()
            needsDisplay = true
            // A click already shows where the caret is; moving the page under the pointer would be a surprise.
            if ranges.count == 1, selectedRange().length == 0, NSApp?.currentEvent?.type != .leftMouseUp, NSApp?.currentEvent?.type != .leftMouseDown { holdCaretStill() }
            onSelectionChange?()
            session?.textChanged()
        }
    }

    private func fixTypingAttributes() {
        guard storage.length > 0 else { return }
        typingAttributes = Styling.attributes(meta(at: selectedRange().location), Styling.style(of: typingAttributes))
    }

    override func shouldChangeText(inRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        for value in ranges where NSMaxRange(value.rangeValue) > storage.length - 1 && value.rangeValue.length > 0 && replacementStrings != nil {
            return false // the closing "\n" stays
        }
        // Joining or splitting paragraphs overwrites the element type of the text after the edit.
        // Undo puts the text back first and then, from this, the type.
        if let strings = replacementStrings, let undo = undoManager, !undo.isUndoing, !undo.isRedoing, undo.isUndoRegistrationEnabled {
            for (value, text) in zip(ranges, strings) {
                let r = value.rangeValue
                if text.contains("\n") || string_.substring(with: r).contains("\n") {
                    let end = NSMaxRange(r), old = meta(at: end)
                    breakUndoCoalescing()
                    recordUndo { $0.apply(old, at: end) }
                }
            }
        }
        return super.shouldChangeText(inRanges: ranges, replacementStrings: replacementStrings)
    }

    override func didChangeText() {
        super.didChangeText()
        contentChanged()
    }

    private func contentChanged() {
        let before = pageContainer.bands, count = elements.count
        unifyParagraphs()
        repaginate()
        // Keeps each dot beside its line until the next check, a moment from now.
        let shift = elements.count - count
        if shift != 0, !marks.isEmpty {
            let here = currentElement - shift
            marks = Dictionary(marks.map { ($0.key > here ? $0.key + shift : $0.key, $0.value) }) { first, _ in first }
        }
        fixTypingAttributes()
        if before != pageContainer.bands, window?.firstResponder === self { scrollRangeToVisible(selectedRange()) }
        if window?.firstResponder === self { holdCaretStill() }
        onContentChange?()
        session?.showCarets()
        session?.textChanged()
    }

    // MARK: Writing together

    /// Puts someone else's edit into the text, leaving this person's place and view undisturbed.
    func apply(_ delta: Delta, result: LinearDoc) {
        let selection = selectedRange()
        let from = delta.map(selection.location, stayBefore: true)
        let to = selection.length == 0 ? from : max(from, delta.map(NSMaxRange(selection), stayBefore: true))
        popupCaret = delta.map(popupCaret, stayBefore: true)

        // Remember the paragraph at the top of the window, to keep it there.
        let clip = enclosingScrollView?.contentView
        var anchor: (location: Int, distance: CGFloat)?
        if let clip, let top = firstVisible(below: clip.bounds.minY), top.element < starts.count {
            anchor = (delta.map(starts[top.element]), clip.bounds.minY - top.y)
        }

        let blank = ParagraphMeta(.action)
        storage.beginEditing()
        var at = 0
        for step in delta.steps {
            switch step {
            case .keep(let n, let style, _):
                if let style {
                    let attributes = Styling.attributes(blank, TextStyle(rawValue: Int(style)))
                    let range = NSRange(location: at, length: n)
                    storage.addAttribute(.font, value: attributes[.font]!, range: range)
                    if let line = attributes[.underlineStyle] { storage.addAttribute(.underlineStyle, value: line, range: range) }
                    else { storage.removeAttribute(.underlineStyle, range: range) }
                }
                at += n
            case .drop(let n): storage.deleteCharacters(in: NSRange(location: at, length: n))
            case .text(let s, let style):
                storage.insert(NSAttributedString(string: s, attributes: Styling.attributes(blank, TextStyle(rawValue: Int(style)))), at: at)
                at += s.utf16.count
            case .line:
                storage.insert(NSAttributedString(string: "\n", attributes: Styling.attributes(blank)), at: at)
                at += 1
            }
        }
        storage.endEditing()

        // Give each paragraph the type its line ending says it has.
        let touched = edited
        storage.beginEditing()
        var start = 0
        for line in result.lines {
            let p = paragraph(at: start)
            let isTouched = touched.map { NSMaxRange($0) >= p.location && $0.location <= NSMaxRange(p) } ?? false
            if isTouched || LineMeta(Styling.meta(storage, at: p.location)) != line {
                storage.addAttributes(Styling.paragraph(ParagraphMeta(line)), range: p)
            }
            start = NSMaxRange(p)
        }
        storage.endEditing()
        edited = nil
        repaginate()
        setSelectedRange(NSRange(location: from, length: to - from))

        if let clip, let anchor {
            let y = offset(ofElement: elementIndex(at: anchor.location)) + anchor.distance
            if abs(y - clip.bounds.minY) > 0.5 {
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
                enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }
        onContentChange?()
    }

    private var caretViews: [Int: CaretFlag] = [:]

    func showCarets(_ list: [(person: Person, at: Int)]) {
        for (id, view) in caretViews where !list.contains(where: { $0.person.id == id }) {
            view.removeFromSuperview()
            caretViews[id] = nil
        }
        for (person, at) in list {
            let view = caretViews[person.id] ?? CaretFlag()
            if view.superview == nil { addSubview(view); caretViews[person.id] = view }
            view.show(person, at: caretPoint(min(at, storage.length - 1)))
        }
    }

    private func caretPoint(_ location: Int) -> NSPoint {
        let glyph = layoutManager!.glyphIndexForCharacter(at: location)
        let line = layoutManager!.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let x = line.minX + layoutManager!.location(forGlyphAt: glyph).x
        return NSPoint(x: x + textContainerOrigin.x, y: line.maxY - Metrics.lineHeight + textContainerOrigin.y)
    }

    /// Changes a paragraph's type, with undo.
    private func apply(_ new: ParagraphMeta, at location: Int) {
        let range = paragraph(at: location)
        let old = Styling.meta(storage, at: range.location)
        guard old != new else { return }
        breakUndoCoalescing()
        recordUndo { $0.apply(old, at: location) }
        storage.addAttributes(Styling.paragraph(new), range: range)
        contentChanged()
        onSelectionChange?()
    }

    @discardableResult
    private func replace(_ range: NSRange, with text: NSAttributedString) -> Bool {
        guard shouldChangeText(in: range, replacementString: text.string) else { return false }
        storage.replaceCharacters(in: range, with: text)
        didChangeText()
        return true
    }

    // MARK: Element types

    func setKind(_ kind: ElementKind, at location: Int, depth: Int = 1) {
        let old = meta(at: location)
        let range = content(at: location)
        let text = string_.substring(with: range)
        var original: String?
        var changed: NSAttributedString?
        let runs = Styling.runs(storage, range)

        if kind.isUppercase {
            original = old.original
            if text != text.uppercased() {
                original = text
                changed = Styling.attributed(runs.map { Run($0.text.uppercased(), $0.style) }, old)
            }
        } else if let typed = old.original, typed.uppercased() == text, runs.count == 1 {
            changed = Styling.attributed([Run(typed, runs[0].style)], old)
        }
        if kind == .parenthetical, !text.hasPrefix("(") {
            let inner = NSMutableAttributedString(attributedString: changed ?? storage.attributedSubstring(from: range))
            inner.insert(NSAttributedString(string: "(", attributes: Styling.attributes(old)), at: 0)
            inner.append(NSAttributedString(string: ")", attributes: Styling.attributes(old)))
            changed = inner
        } else if old.kind == .parenthetical, kind != .parenthetical, text.hasPrefix("("), text.hasSuffix(")"), text.count >= 2 {
            let inner = NSMutableAttributedString(attributedString: changed ?? storage.attributedSubstring(from: range))
            inner.deleteCharacters(in: NSRange(location: inner.length - 1, length: 1))
            inner.deleteCharacters(in: NSRange(location: 0, length: 1))
            changed = inner
        }

        let caret = selectedRange()
        if let changed {
            replace(range, with: changed)
            var shift = 0
            if kind == .parenthetical { shift = 1 } else if old.kind == .parenthetical { shift = -1 }
            if NSLocationInRange(caret.location, NSRange(location: range.location, length: range.length + 1)) {
                let end = range.location + changed.length - (kind == .parenthetical ? 1 : 0)
                setSelectedRange(NSRange(location: max(range.location, min(caret.location + shift, end)), length: 0))
            }
        }
        apply(ParagraphMeta(kind, dual: old.dual, sceneNumber: old.sceneNumber, depth: depth, original: original), at: range.location)
        fixTypingAttributes()
    }

    @objc func setElement(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = ElementKind(rawValue: raw) else { return }
        setKindOfSelection(kind)
    }

    func setKindOfSelection(_ kind: ElementKind) {
        let selection = selectedRange()
        let first = elementIndex(at: selection.location)
        let last = elementIndex(at: max(selection.location, NSMaxRange(selection) - 1))
        undoManager?.beginUndoGrouping()
        for index in (first...max(first, last)).reversed() { setKind(kind, at: starts[index]) }
        undoManager?.endUndoGrouping()
        undoManager?.setActionName("Change to \(kind.title)")
        updatePopup(opening: true)
    }

    @objc func toggleDualDialogue(_ sender: Any?) {
        var index = currentElement
        while index > 0, elements[index].kind.continuesSpeech { index -= 1 }
        guard elements[index].kind == .character else { NSSound.beep(); return }
        apply(ParagraphMeta(.character, dual: !elements[index].dual), at: starts[index])
    }

    @objc func numberScenes(_ sender: Any?) {
        var n = 0
        undoManager?.beginUndoGrouping()
        for (i, e) in elements.enumerated() where e.kind == .sceneHeading {
            n += 1
            apply(ParagraphMeta(.sceneHeading, sceneNumber: "\(n)", original: meta(at: starts[i]).original), at: starts[i])
        }
        undoManager?.endUndoGrouping()
        undoManager?.setActionName("Number Scenes")
    }

    @objc func removeSceneNumbers(_ sender: Any?) {
        undoManager?.beginUndoGrouping()
        for (i, e) in elements.enumerated() where e.sceneNumber != nil {
            apply(ParagraphMeta(.sceneHeading, original: meta(at: starts[i]).original), at: starts[i])
        }
        undoManager?.endUndoGrouping()
        undoManager?.setActionName("Remove Scene Numbers")
    }

    // MARK: Typing

    override func insertText(_ value: Any, replacementRange: NSRange) {
        var text = (value as? NSAttributedString)?.string ?? value as? String ?? ""
        for mark in ["\r", "\u{2029}", "\u{85}"] where text.contains(mark) { text = text.replacingOccurrences(of: mark, with: "\n") }
        let kind = currentKind
        if kind == .pageBreak { setKind(.action, at: selectedRange().location) }

        if text == "(", kind == .dialogue, content(at: selectedRange().location).length == 0 {
            setKind(.parenthetical, at: selectedRange().location)
            return
        }
        if text == ")", kind == .parenthetical, selectedRange().length == 0, selectedRange().location < storage.length,
           string_.character(at: selectedRange().location) == 41 {
            setSelectedRange(NSRange(location: selectedRange().location + 1, length: 0))
            return
        }
        if kind == .character {
            let cue = content(at: selectedRange().location)
            if cue.length == 0, followsSpeech {
                if text == "(" { setKind(.parenthetical, at: cue.location); return }
                // A whole phrase can arrive at once from dictation.
                if text.count > 4, isProse(text) || Loose.speech([Run(text)], known: people) != nil {
                    setKind(.action, at: cue.location)
                    insertText(value, replacementRange: replacementRange)
                    return
                }
            }
            if text == " ", finishCue(cue) { return }
            followCue(cue, typing: text)
        }
        fixTypingAttributes()
        super.insertText(kind.isUppercase ? text.uppercased() : text, replacementRange: replacementRange)
        let mayChange = kind == .action || (kind == .character && followsSpeech)
        if mayChange || kind == .sceneHeading { completeIntro(after: text) }
        if mayChange, currentKind == kind { detectElement(after: text) }
        if kind == .character, currentKind == .character { detectProse() }
        if kind == .action, currentKind == .action { detectSpeech(after: text) }
        updatePopup()
    }

    private static let typedHeading = try! NSRegularExpression(
        pattern: #"^((INT|EXT|EST)\.|(INT\.?/EXT\.?|EXT\.?/INT\.?|I\.?/E\.?) )$"#, options: .caseInsensitive)

    /// "int " without its period is still the start of a scene.
    private func completeIntro(after typed: String) {
        let range = content(at: selectedRange().location)
        guard typed == " ", range.length == 4, selectedRange().location == NSMaxRange(range) else { return }
        let text = string_.substring(with: range).uppercased()
        guard text == "INT " || text == "EXT " else { return }
        setKind(.sceneHeading, at: range.location)
        super.insertText(".", replacementRange: NSRange(location: range.location + 3, length: 0))
        setSelectedRange(NSRange(location: range.location + 5, length: 0))
    }

    /// What has been typed on a cue so far, before it was put in capitals. Nil once it can't be known.
    private var typedCue: String? = ""

    private func followCue(_ range: NSRange, typing text: String) {
        let shown = string_.substring(with: range), caret = selectedRange()
        if shown.isEmpty { typedCue = text; return }
        guard caret.length == 0, caret.location == NSMaxRange(range), let typed = typedCue, typed.uppercased().hasPrefix(shown) else { typedCue = nil; return }
        typedCue = typed.prefix(shown.count) + text
    }

    /// "Paolo sits" and "He nods" are sentences. "Paolo", "PAOLO", "paolo" and "Young girl", once she is in the script, are names.
    private func isProse(_ typed: String) -> Bool {
        let words = typed.split(separator: " ").map(String.init)
        guard words.count > 1, typed != typed.uppercased(), !typed.contains("("), !words[0].hasSuffix(".") else { return false }
        let sentence = words[0].first!.isUppercase && words[0].dropFirst().allSatisfy { !$0.isUppercase } && words[1].first!.isLowercase
        guard sentence || words.count > 4 else { return false }
        let upper = typed.uppercased()
        return !SmartType(elements, skipping: currentElement).speakers.contains { $0.hasPrefix(upper) }
    }

    /// A line that opened as the next speaker but is being filled with a sentence was meant as action.
    private func detectProse() {
        let range = content(at: selectedRange().location)
        guard followsSpeech, let typed = typedCue, typed.uppercased() == string_.substring(with: range), isProse(typed) else { return }
        typedCue = nil // so that undoing this sticks
        breakUndoCoalescing()
        put([Element(.action, typed)], over: range)
        undoManager?.setActionName("Change to Action")
    }

    /// "SAM: " on a cue is as good as Return.
    private func finishCue(_ range: NSRange) -> Bool {
        let text = string_.substring(with: range)
        let typed = typedCue.flatMap { $0.uppercased() == text ? $0 : nil } ?? text // an aside keeps its small letters
        guard text.hasSuffix(":"), selectedRange() == NSRange(location: NSMaxRange(range), length: 0),
              let said = Loose.speech([Run(typed + " ")], known: people) else { return false }
        breakUndoCoalescing()
        put(said, over: range)
        updatePopup(opening: true)
        return true
    }

    /// A known character's name alone in capitals on an action line was meant as a cue.
    private func detectCue(_ text: String, at location: Int) -> Bool {
        guard text.count < 40, text == text.uppercased(), text.contains(where: \.isLetter) else { return false }
        let name = SmartType.name(text)
        guard elements.contains(where: { $0.kind == .character && SmartType.name($0.text) == name }) else { return false }
        setKind(.character, at: location)
        return true
    }

    /// Turns action into a scene heading or transition as soon as it reads like one.
    private func detectElement(after typed: String) {
        let range = content(at: selectedRange().location)
        let text = string_.substring(with: range)
        // A whole phrase can arrive at once from dictation or paste.
        if typed.count > 4, text == typed, Fountain.isSceneHeading(text) {
            setKind(.sceneHeading, at: range.location)
            return
        }
        guard typed == "." || typed == " " || typed == ":" else { return }
        if Self.typedHeading.firstMatch(in: text, range: NSRange(location: 0, length: range.length)) != nil {
            setKind(.sceneHeading, at: range.location)
        } else if (text.hasSuffix(" TO:") && text == text.uppercased() && text.count < 40) || text == "FADE OUT." || text == "FADE TO BLACK." {
            setKind(.transition, at: range.location)
        }
    }

    /// The last line that was turned into a speech, as typed, and those the writer has changed back.
    private var loosened: String?
    private var declined: Set<String> = []

    /// "sam: " becomes SAM's cue with the caret in the speech below it.
    private func detectSpeech(after typed: String) {
        let caret = selectedRange(), range = content(at: caret.location)
        guard typed == " " || typed.count > 4, caret.length == 0, caret.location == NSMaxRange(range) else { return }
        let text = string_.substring(with: range)
        guard text.contains(":"), typed.count > 4 || text.hasSuffix(": "), !declined.contains(text.trimmingCharacters(in: .whitespaces)) else { return }
        guard let said = Loose.speech(Styling.runs(storage, range), known: people) else { return }
        breakUndoCoalescing()
        put(said, over: range)
        undoManager?.setActionName("Change to Dialogue")
        loosened = text.trimmingCharacters(in: .whitespaces)
    }

    /// Everyone who has spoken or been introduced by the action.
    private var people: Set<String> {
        let smart = SmartType(elements, skipping: currentElement)
        return Set(smart.characters + smart.introduced)
    }

    /// Puts whole paragraphs in place of others, leaving the caret at the end of them. `range` leaves out the last line ending.
    private func put(_ new: [Element], over range: NSRange) {
        guard let last = new.last else { return }
        let text = Styling.attributed(new)
        guard replace(range, with: text) else { return }
        let end = range.location + text.length
        // The line ending that was there still has the old type.
        if meta(at: end).kind != last.kind { apply(ParagraphMeta(last), at: end) }
        setSelectedRange(NSRange(location: end, length: 0))
        fixTypingAttributes()
    }

    /// Replaces paragraphs from outside the text, such as a formatting fix, without losing the writer's place.
    func replace(elements which: Range<Int>, with new: [Element], named name: String) {
        guard !which.isEmpty, which.upperBound <= starts.count else { return }
        let saved = selectedRange().location, before = storage.length
        var range = NSRange(location: starts[which.lowerBound], length: 0)
        range.length = NSMaxRange(content(at: starts[which.upperBound - 1])) - range.location
        undoManager?.beginUndoGrouping()
        breakUndoCoalescing()
        if new.isEmpty {
            if NSMaxRange(range) < storage.length - 1 { range.length += 1 }
            else if range.location > 0 { range.location -= 1; range.length += 1 }
            replace(range, with: NSAttributedString())
        } else {
            put(new, over: range)
        }
        undoManager?.endUndoGrouping()
        undoManager?.setActionName(name)
        setSelectedRange(NSRange(location: saved > NSMaxRange(range) ? saved + storage.length - before : min(saved, NSMaxRange(range)), length: 0))
        hidePopup()
    }

    /// Puts a corrected script in place, leaving one paragraph and the caret in it untouched. `old` and `new` are where it was and is.
    func replaceAround(_ list: [Element], old: Int, new: Int) {
        guard elements.indices.contains(old), list.indices.contains(new) else { return }
        func swap(_ range: Range<Int>, _ with: ArraySlice<Element>) {
            let was = elements[range]
            let head = zip(was, with).prefix { $0 == $1 }.count
            let tail = zip(was.dropFirst(head).reversed(), with.dropFirst(head).reversed()).prefix { $0 == $1 }.count
            let part = (range.lowerBound + head)..<(range.upperBound - tail), fresh = Array(with.dropFirst(head).dropLast(tail))
            if part.isEmpty { return } // whatever is left is fixed one at a time
            replace(elements: part, with: fresh, named: "Fix Format")
        }
        swap((old + 1)..<elements.count, list[(new + 1)...])
        swap(0..<old, list[..<new])
    }

    /// Files a thought as a note below the current line, or below the whole speech, without moving the caret.
    func jot(_ thought: String) {
        let thought = thought.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !thought.isEmpty, !starts.isEmpty else { return }
        let saved = selectedRange()
        let end = NSMaxRange(content(at: starts[currentBlock.upperBound]))
        let note = Styling.attributed([Element(.note, thought)])
        note.insert(NSAttributedString(string: "\n", attributes: Styling.attributes(meta(at: end))), at: 0)
        breakUndoCoalescing()
        undoManager?.beginUndoGrouping()
        replace(NSRange(location: end, length: 0), with: note)
        undoManager?.endUndoGrouping()
        undoManager?.setActionName("Jot Down")
        setSelectedRange(saved)
    }

    /// Where the caret is drawn, for pointing a popover at it.
    var caretRect: NSRect {
        NSRect(origin: caretPoint(min(selectedRange().location, storage.length - 1)), size: NSSize(width: 1, height: Metrics.lineHeight))
    }

    private func typeRaw(_ s: String) {
        fixTypingAttributes()
        super.insertText(s, replacementRange: selectedRange())
    }

    static func afterReturn(_ kind: ElementKind) -> ElementKind {
        switch kind {
        case .character, .parenthetical: return .dialogue
        case .dialogue: return .character // someone answers
        case .transition: return .sceneHeading
        case .section: return .sceneHeading
        case .lyrics: return .lyrics
        default: return .action
        }
    }

    static func afterTab(_ kind: ElementKind) -> ElementKind {
        switch kind {
        case .sceneHeading: return .action
        case .action: return .character
        case .character, .dialogue: return .parenthetical
        case .parenthetical: return .dialogue
        case .transition: return .sceneHeading
        default: return .action
        }
    }

    /// What Tab does where the caret is.
    var tabResult: ElementKind {
        let kind = currentKind
        guard content(at: selectedRange().location).length == 0 else { return Self.afterTab(kind) }
        return kind == .dialogue || kind == .parenthetical ? Self.afterTab(kind) : cycled(kind, by: 1)
    }

    private func cycled(_ kind: ElementKind, by step: Int) -> ElementKind {
        let cycle = followsSpeech ? Self.cycleAfterSpeech : Self.cycle
        return cycle[((cycle.firstIndex(of: kind) ?? 0) + step + cycle.count) % cycle.count]
    }

    /// Order in which Tab changes an empty line.
    private static let cycle: [ElementKind] = [.action, .character, .transition, .sceneHeading]
    /// After a speech the line starts out as a character, so action is one Tab away.
    private static let cycleAfterSpeech: [ElementKind] = [.character, .action, .transition, .sceneHeading]

    /// Whether the last thing on the page before this line is something a character says.
    private var followsSpeech: Bool {
        elements[..<min(currentElement, elements.count)].last { $0.kind.isPrinted && !$0.text.isEmpty }?.kind.continuesSpeech ?? false
    }

    override func insertNewline(_ sender: Any?) {
        if popup.isVisible, popup.selection >= 0 { pick(popup.selection, thenReturn: true); return }
        let selection = selectedRange()
        if selection.length > 0 { super.deleteBackward(nil) }
        let caret = selectedRange().location
        let range = content(at: caret)
        var kind = meta(at: caret).kind
        let text = string_.substring(with: range)
        if kind == .action, caret == NSMaxRange(range), detectCue(text, at: range.location) { kind = .character }
        if kind == .character, caret == NSMaxRange(range), followsSpeech, let typed = typedCue, typed.uppercased() == text, typed != text,
           let end = text.last, ".!?".contains(end), text.count > 4 {
            put([Element(.action, typed)], over: range) // "Silence."
            kind = .action
        }

        if text.isEmpty || (kind == .parenthetical && text == "()") {
            // Return on an empty line steps out to the next likely element instead of adding a gap.
            if text == "()" {
                replace(range, with: NSAttributedString())
                setKind(.dialogue, at: range.location)
            } else {
                askWhatNext(kind == .action ? .sceneHeading : .action)
            }
            return
        }
        if kind == .parenthetical, caret == NSMaxRange(range) - 1, text.hasSuffix(")") {
            setSelectedRange(NSRange(location: caret + 1, length: 0))
        }
        let at = selectedRange().location
        undoManager?.beginUndoGrouping()
        typeRaw("\n")
        if at == range.location {
            apply(ParagraphMeta(.action), at: at)
        } else if at == NSMaxRange(range) {
            apply(ParagraphMeta(Self.afterReturn(kind)), at: at + 1)
        } else {
            apply(ParagraphMeta(kind), at: at + 1)
        }
        undoManager?.endUndoGrouping()
        fixTypingAttributes()
        updatePopup(opening: true)
    }

    private var choosingKind: Bool {
        if case .kind? = choices.first { return true }
        return false
    }

    override func insertTab(_ sender: Any?) {
        // On an empty line Tab goes on to the next kind of line. The list there is only an offer, for Return or the arrow keys.
        let isOffer = content(at: selectedRange().location).length == 0 && !popup.isChosen
        if popup.isVisible, !choosingKind, !isOffer {
            if popup.selection >= 0 { pick(popup.selection, thenReturn: false); return }
            if currentKind == .parenthetical { pick(0, thenReturn: false); return }
        }
        hidePopup()
        tab(forward: true)
    }

    override func insertBacktab(_ sender: Any?) { tab(forward: false) }

    private func tab(forward: Bool) {
        let caret = selectedRange().location
        let range = content(at: caret)
        var kind = currentKind
        let text = string_.substring(with: range)
        if forward, kind == .action, caret == NSMaxRange(range), detectCue(text, at: range.location) { kind = .character }
        if forward, selectedRange().length == 0, range.length > 0, text != "()",
           caret == NSMaxRange(range) || range.length > 40 || (kind == .parenthetical && caret == NSMaxRange(range) - 1) {
            // At the end of a line, Tab starts the next element. So it does inside a full sentence, which can't have been
            // meant as a name; only a short line changes type.
            setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
            undoManager?.beginUndoGrouping()
            typeRaw("\n")
            let next = Self.afterTab(kind)
            apply(ParagraphMeta(next == .parenthetical ? .dialogue : next), at: NSMaxRange(range) + 1)
            if next == .parenthetical { setKind(.parenthetical, at: NSMaxRange(range) + 1) }
            undoManager?.endUndoGrouping()
            fixTypingAttributes()
            updatePopup(opening: true)
            return
        }
        if kind == .dialogue || kind == .parenthetical {
            setKind(kind == .dialogue ? .parenthetical : .dialogue, at: caret)
        } else {
            setKind(cycled(kind, by: forward ? 1 : -1), at: caret)
        }
        updatePopup(opening: true)
    }

    override func keyDown(with event: NSEvent) {
        // Shift-Return breaks the line without starting a new element.
        if event.keyCode == 36, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .shift, !hasMarkedText() {
            typeRaw("\u{2028}")
            hidePopup()
            return
        }
        super.keyDown(with: event)
    }

    override func deleteBackward(_ sender: Any?) {
        let r = selectedRange()
        if r.length == 0, currentKind == .parenthetical, r.location > 0, string_.substring(with: content(at: r.location)) == "()" {
            setKind(.dialogue, at: r.location)
            return
        }
        super.deleteBackward(sender)
        updatePopup()
    }

    // MARK: Bold, italic, underline

    @objc func toggleBold(_ sender: Any?) { toggle(.bold) }
    @objc func toggleItalic(_ sender: Any?) { toggle(.italic) }
    @objc func toggleUnderline(_ sender: Any?) { toggle(.underline) }

    private func toggle(_ style: TextStyle) {
        let range = selectedRange()
        guard range.length > 0 else {
            var s = Styling.style(of: typingAttributes)
            s.formSymmetricDifference(style)
            typingAttributes = Styling.attributes(meta(at: range.location), s)
            onSelectionChange?()
            return
        }
        var everywhere = true
        storage.enumerateAttributes(in: range) { a, _, _ in if !Styling.style(of: a).contains(style) { everywhere = false } }
        guard shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        storage.enumerateAttributes(in: range) { a, r, _ in
            var s = Styling.style(of: a)
            if everywhere { s.remove(style) } else { s.insert(style) }
            storage.addAttribute(.font, value: Styling.font(s), range: r)
            if s.contains(.underline) {
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            } else {
                storage.removeAttribute(.underlineStyle, range: r)
            }
        }
        storage.endEditing()
        didChangeText()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if let menu = item as? NSMenuItem {
            switch item.action {
            case #selector(setElement(_:)):
                menu.state = menu.representedObject as? String == currentKind.rawValue ? .on : .off
                return true
            case #selector(toggleBold(_:)), #selector(toggleItalic(_:)), #selector(toggleUnderline(_:)):
                let r = selectedRange()
                let a = r.length > 0 ? storage.attributes(at: r.location, effectiveRange: nil) : typingAttributes
                let style: TextStyle = item.action == #selector(toggleBold(_:)) ? .bold : item.action == #selector(toggleItalic(_:)) ? .italic : .underline
                menu.state = Styling.style(of: a).contains(style) ? .on : .off
                return true
            case #selector(undo(_:)):
                menu.title = session == nil ? undoManager?.undoMenuItemTitle ?? "Undo" : "Undo"
                return session?.canUndo ?? undoManager?.canUndo ?? false
            case #selector(redo(_:)):
                menu.title = session == nil ? undoManager?.redoMenuItemTitle ?? "Redo" : "Redo"
                return session?.canRedo ?? undoManager?.canRedo ?? false
            case #selector(removeSceneNumbers(_:)): return elements.contains { $0.sceneNumber != nil }
            case #selector(paste(_:)):
                return NSPasteboard.general.availableType(from: [Self.elementsType, .string]) != nil
            default: break
            }
        }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: Copy and paste

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string, .fileURL] }

    // A script dropped on the page opens beside this one; it isn't inserted.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard ScriptImport.hasFiles(sender) else { return super.draggingEntered(sender) }
        return ScriptImport.files(sender).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard ScriptImport.hasFiles(sender) else { return super.draggingUpdated(sender) }
        return ScriptImport.files(sender).isEmpty ? [] : .copy
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        ScriptImport.hasFiles(sender) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        ScriptImport.hasFiles(sender) ? ScriptImport.drop(sender) : super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let sender, ScriptImport.hasFiles(sender) { return }
        super.concludeDragOperation(sender)
    }

    private struct Clipping: Codable {
        var elements: [Element]
        var wholeParagraphs: Bool
    }

    override func copy(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0 else { NSSound.beep(); return }
        let text = string_.substring(with: range)
        let clip = Clipping(elements: Styling.elements(storage, in: range).elements, wholeParagraphs: text.contains("\n"))
        let board = NSPasteboard.general
        board.clearContents()
        if let data = try? JSONEncoder().encode(clip) { board.setData(data, forType: Self.elementsType) }
        board.setString(clip.wholeParagraphs ? Fountain.write(elements: clip.elements)
            : text.replacingOccurrences(of: "\u{2028}", with: "\n"), forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { NSSound.beep(); return }
        copy(sender)
        delete(sender)
    }

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if let data = board.data(forType: Self.elementsType), let clip = try? JSONDecoder().decode(Clipping.self, from: data) {
            insert(clip.elements, inline: !clip.wholeParagraphs)
        } else if let text = board.string(forType: .string) {
            insertPlain(text)
        }
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string) { insertPlain(text) }
    }

    func insertPlain(_ text: String) {
        let body = text.trimmingCharacters(in: .newlines)
        if body.contains(where: \.isNewline) {
            let known = Set(elements.lazy.filter { $0.kind == .character }.map { SmartType.name($0.text) })
            insert(Loose.tidy(Fountain.parseElements(body), known: known), inline: false)
        } else {
            insert([Element(.action, body)], inline: true)
        }
    }

    private func insert(_ new: [Element], inline: Bool) {
        guard !new.isEmpty else { return }
        let range = selectedRange()
        let here = meta(at: range.location)
        let text: NSMutableAttributedString
        if inline {
            text = Styling.attributed(new[0].runs.map { Run(here.kind.isUppercase ? $0.text.uppercased() : $0.text, $0.style) }, here)
        } else {
            text = Styling.attributed(new)
            // Keep pasted paragraphs separate from the text on either side.
            if range.location > paragraph(at: range.location).location {
                text.insert(NSAttributedString(string: "\n", attributes: Styling.attributes(here)), at: 0)
            }
            if string_.character(at: NSMaxRange(range)) != 10 {
                text.append(NSAttributedString(string: "\n", attributes: Styling.attributes(ParagraphMeta(new.last!))))
            }
        }
        breakUndoCoalescing()
        if replace(range, with: text) {
            // When the paste filled an empty paragraph, its old line ending still carries the old type.
            setSelectedRange(NSRange(location: range.location + text.length, length: 0))
            scrollRangeToVisible(selectedRange())
            undoManager?.setActionName("Paste")
        }
        hidePopup()
    }

    // MARK: Outline edits

    /// Reorders scenes. `order` lists indexes into `items`.
    func reorder(_ items: [OutlineItem], order: [Int]) {
        guard let first = items.first, order.count == items.count, order != Array(items.indices) else { return }
        func range(_ e: Range<Int>) -> NSRange {
            let from = starts[e.lowerBound]
            let to = e.upperBound < starts.count ? starts[e.upperBound] : storage.length
            return NSRange(location: from, length: to - from)
        }
        let text = NSMutableAttributedString()
        for i in order { text.append(storage.attributedSubstring(from: range(items[i].elements))) }
        text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) // the last "\n" is already there
        let from = starts[first.elements.lowerBound]
        breakUndoCoalescing()
        setSelectedRange(NSRange(location: from, length: 0))
        replace(NSRange(location: from, length: storage.length - 1 - from), with: text)
        undoManager?.setActionName("Move Scene")
        setSelectedRange(NSRange(location: from, length: 0))
    }

    func setSynopsis(_ text: String, of item: OutlineItem) {
        let text = text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard text != item.synopsis, item.elements.lowerBound < elements.count else { return }
        let head = item.elements.lowerBound
        let old = elements[(head + 1)..<item.elements.upperBound].prefix { $0.kind == .synopsis }
        let end = NSMaxRange(content(at: starts[head]))
        let last = old.isEmpty ? end : NSMaxRange(content(at: starts[head + old.count]))
        let new = NSMutableAttributedString()
        if !text.isEmpty {
            new.append(NSAttributedString(string: "\n", attributes: Styling.attributes(meta(at: end))))
            new.append(NSAttributedString(string: text, attributes: Styling.attributes(ParagraphMeta(.synopsis))))
        }
        breakUndoCoalescing()
        replace(NSRange(location: end, length: last - end), with: new)
        undoManager?.setActionName("Edit Synopsis")
    }

    // MARK: Suggestions

    private var popupCaret = -1

    private enum Choice {
        case text(SmartType.Suggestion)
        case kind(ElementKind)
    }
    private var choices: [Choice] = []

    /// `opening` is true when a line has just been started, which is when an empty line gets a prompt.
    private func updatePopup(opening: Bool = false) {
        let caret = selectedRange()
        let range = content(at: caret.location), kind = currentKind
        // Inside brackets the end of the line is just before the closing one.
        let end = NSMaxRange(range) - (kind == .parenthetical && string_.substring(with: range).hasSuffix(")") ? 1 : 0)
        guard UserDefaults.standard.object(forKey: "suggestions") as? Bool ?? true,
              [.sceneHeading, .character, .transition, .shot, .parenthetical].contains(kind), range.length > 0 || opening,
              window?.firstResponder === self, caret.length == 0, caret.location == end, !hasMarkedText() else {
            hidePopup()
            return
        }
        let index = currentElement
        let smart = SmartType(elements, skipping: index)
        var found = range.length == 0 ? smart.openers(for: kind) : smart.suggestions(for: kind, text: string_.substring(with: range))
        if kind == .parenthetical, !found.isEmpty { found[0].detail = "tab" }
        if kind == .character, range.length == 0, followsSpeech {
            // Someone else answers. Whoever just spoke is there to pick, but never taken by Return.
            let last = elements[..<index].last { $0.kind == .character }.map { SmartType.name($0.text) }
            let others = found.filter { $0.text != last }
            found = Array((others + found.filter { $0.text == last }).prefix(6))
            show(found.map { ($0.label, $0.detail) } + [(ElementKind.action.title, "tab")], found.map(Choice.text) + [.kind(.action)], choosing: !others.isEmpty)
            return
        }
        show(found.map { ($0.label, $0.detail) }, found.map(Choice.text), choosing: !(found.first?.isHint ?? false))
    }

    private func show(_ rows: [(String, String)], _ new: [Choice], choosing: Bool = true) {
        guard !new.isEmpty, let window else { hidePopup(); return }
        choices = new
        popupCaret = selectedRange().location
        let anchor = firstRect(forCharacterRange: NSRange(location: popupCaret, length: 0), actualRange: nil)
        popup.show(rows, choosing: choosing, at: anchor, in: window)
    }

    /// Return on an empty line asks what comes next. The likeliest answer is first.
    private func askWhatNext(_ likely: ElementKind) {
        guard UserDefaults.standard.object(forKey: "suggestions") as? Bool ?? true, window?.firstResponder === self else {
            setKind(likely, at: selectedRange().location)
            return
        }
        // Mid-scene, with someone there to speak, a line of dialogue is far likelier than a new scene.
        var first = [likely]
        if likely == .sceneHeading, let last = elements[..<currentElement].last(where: { $0.kind.isPrinted && !$0.text.isEmpty })?.kind,
           last.continuesSpeech || (last == .action && someoneIsHere) { first.insert(.character, at: 0) }
        let kinds = first + MainMenu.writingKinds.filter { !first.contains($0) }
        show(kinds.map { ($0.title, "⌘\((MainMenu.writingKinds.firstIndex(of: $0) ?? 0) + 1)") }, kinds.map(Choice.kind))
    }

    /// Whether anyone has spoken in the scene being written.
    private var someoneIsHere: Bool {
        for e in elements[..<currentElement].reversed() {
            if e.kind == .character { return true }
            if e.kind == .sceneHeading { return false }
        }
        return false
    }

    private func pick(_ index: Int, thenReturn: Bool) {
        guard choices.indices.contains(index) else { return }
        switch choices[index] {
        case .text(let suggestion): accept(suggestion, thenReturn: thenReturn)
        case .kind(let kind):
            hidePopup()
            setKind(kind, at: selectedRange().location)
            updatePopup(opening: true)
        }
    }

    private func popupIfMoved() {
        if popup.isVisible, selectedRange().location != popupCaret { hidePopup() }
    }

    func hidePopup() { popup.hide() }

    private func accept(_ choice: SmartType.Suggestion, thenReturn: Bool) {
        hidePopup()
        let range = content(at: selectedRange().location)
        breakUndoCoalescing()
        replace(range, with: NSAttributedString(string: choice.text, attributes: Styling.attributes(meta(at: range.location))))
        setSelectedRange(NSRange(location: range.location + (choice.text as NSString).length, length: 0))
        if !choice.finishes { updatePopup() } else if thenReturn { insertNewline(nil) }
        needsDisplay = true
    }

    override func moveDown(_ sender: Any?) { if popup.isVisible { popup.move(1) } else { super.moveDown(sender) } }
    override func moveUp(_ sender: Any?) { if popup.isVisible, popup.selection >= 0 { popup.move(-1) } else { super.moveUp(sender) } }
    override func cancelOperation(_ sender: Any?) { hidePopup() }
    override func complete(_ sender: Any?) { hidePopup() }

    override func resignFirstResponder() -> Bool {
        hidePopup()
        return super.resignFirstResponder()
    }
}
