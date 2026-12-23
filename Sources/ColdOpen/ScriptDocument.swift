import AppKit
import PDFKit
import ScriptCore
import UniformTypeIdentifiers

enum FileKind {
    static let fountain = "com.quote-unquote.fountain"
    static let fdx = "com.finaldraft.fdx"
    static let fdxt = "com.finaldraft.fdxt"
    static let pdf = "com.adobe.pdf"
}

/// Opens other formats as new, untitled scripts, so saving never overwrites the original with less.
final class ScriptDocumentController: NSDocumentController {
    override init() {
        super.init()
        autosavingDelay = 5
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    /// Opening a script replaces a blank one that was never touched.
    override func addDocument(_ document: NSDocument) {
        let blank = documents.compactMap { $0 as? ScriptDocument }.filter(\.isUntouched)
        super.addDocument(document)
        guard let new = document as? ScriptDocument, !new.isBlank else { return }
        DispatchQueue.main.async { blank.forEach { if $0.isUntouched { $0.close() } } }
    }

    override func makeDocument(withContentsOf url: URL, ofType typeName: String) throws -> NSDocument {
        if ScriptImport.isNative(url) { return try super.makeDocument(withContentsOf: url, ofType: FileKind.fountain) }
        return document(try ScriptImport.read(url), from: url)
    }

    private func document(_ imported: ScriptImport.Imported, from url: URL) -> ScriptDocument {
        let document = ScriptDocument()
        document.adopt(imported.script, named: url.deletingPathExtension().lastPathComponent)
        document.importNotice = imported.notice
        return document
    }

    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        guard !ScriptImport.isNative(url) else {
            super.openDocument(withContentsOf: url, display: display, completionHandler: completionHandler)
            return
        }
        ScriptImport.run(url) { [self] result in
            switch result {
            case .failure(let error): completionHandler(nil, false, error)
            case .success(let imported):
                let new = document(imported, from: url)
                addDocument(new)
                if display {
                    new.makeWindowControllers()
                    new.showWindows()
                }
                noteNewRecentDocumentURL(url)
                completionHandler(new, false, nil)
            }
        }
    }
}

@objc(ScriptDocument)
final class ScriptDocument: NSDocument {
    private(set) var titlePage = TitlePage()
    private var loaded: [Element] = []
    private var importedName: String?
    var importNotice: ScriptImport.Notice?
    private weak var windowController: ScriptWindowController?

    var elements: [Element] { windowController?.editor.text.currentElements() ?? loaded }
    var script: Script { Script(titlePage: titlePage, elements: elements) }

    override class var autosavesInPlace: Bool { true }
    override class var readableTypes: [String] { [FileKind.fountain, FileKind.fdx, FileKind.fdxt, FileKind.pdf, UTType.plainText.identifier] }
    override class var writableTypes: [String] { [FileKind.fountain] }
    override class func isNativeType(_ type: String) -> Bool { type == FileKind.fountain }
    override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? { "fountain" }

    override init() {
        super.init()
        fileType = FileKind.fountain
    }

    var isBlank: Bool { titlePage.isEmpty && elements.allSatisfy { $0.text.isEmpty } }
    var isUntouched: Bool { fileURL == nil && !isDocumentEdited && isBlank }

    /// `keep` marks the script as unsaved work, so that it is autosaved from the start.
    func adopt(_ script: Script, named name: String, keep: Bool = true) {
        titlePage = script.titlePage
        loaded = script.elements
        importedName = name
        updateChangeCount(keep ? .changeDone : .changeReadOtherContents)
    }

    override func defaultDraftName() -> String { importedName ?? "Untitled Script" }

    override func showWindows() {
        super.showWindows()
        StartWindow.shared.close()
    }

    override func makeWindowControllers() {
        let controller = ScriptWindowController(document: self, elements: loaded)
        addWindowController(controller)
        windowController = controller
        loaded = []
        if let project { begin(CoWritingSession(continuing: project, text: controller.editor.text)) }
        if let setAside {
            // Something else changed the file. The shared script stays as it is, and what the file held opens beside it.
            self.setAside = nil
            updateChangeCount(.changeDone)
            let name = displayName ?? "Script"
            DispatchQueue.main.async {
                Self.open(setAside, named: "\(name) (from the file)", notice: .init(title: "The file was changed outside Storyline", text: "“\(name)” is shared, so it opened as everyone has it. What was in the file is here, as a separate script."))
            }
        }
        if let notice = importNotice {
            importNotice = nil
            DispatchQueue.main.async { [weak controller] in
                guard let window = controller?.window else { return }
                let alert = NSAlert()
                alert.messageText = notice.title
                alert.informativeText = notice.text
                alert.beginSheetModal(for: window)
            }
        }
    }

    // MARK: Writing together

    let sharing = SharingModel()

    /// Shares live, with an invite, for as long as the script is open here.
    func shareLive() {
        guard sharing.session == nil, let text = windowController?.editor.text else { return }
        begin(CoWritingSession(hosting: text, page: titlePage, title: displayName ?? "Script"))
        sharing.session?.listen()
    }

    /// Set while this script is a project kept online.
    private(set) var project: SharedProject?
    private var setAside: Script?
    private var isKeeping = false
    private var isStopping = false
    private var plainName: String { ((displayName ?? "Untitled") as NSString).deletingPathExtension }

    /// Puts the script online, where people with a private link can open it.
    func shareOnline(as name: String) async throws {
        guard sharing.session == nil, let text = windowController?.editor.text else { return }
        let new = try await SharedServer.share(name: name, title: plainName, page: titlePage, doc: LinearDoc(text.currentElements()))
        // It may have been closed, or shared another way, while that was on its way.
        guard sharing.session == nil, NSDocumentController.shared.documents.contains(self) else { try? await SharedServer.unshare(new.link); return }
        project = new
        begin(CoWritingSession(continuing: new, text: text))
        sharing.session?.textChanged()
        keepProject(now: true)
        updateChangeCount(.changeDone)
    }

    /// Takes the project off the server. The script stays here.
    func stopSharingOnline() async throws {
        guard let project else { return }
        isStopping = true // the server also tells this window that the project is gone
        defer { isStopping = false }
        try await SharedServer.unshare(project.link)
        forgetProject()
    }

    /// Makes this an ordinary script again.
    func forgetProject(quietly: Bool = false) {
        guard let id = project?.id else { return }
        project = nil
        if !quietly { sharing.session?.stop() }
        SharedStore.remove(id)
        if let fileURL { SharedStore.tag(fileURL, nil) }
        updateChangeCount(.changeDone)
    }

    func keepProject(now: Bool = false) {
        guard var p = project else { return }
        if let session = sharing.session, session.isOnlineProject {
            session.flush()
            session.fill(&p)
            project = p
        }
        SharedStore.put(p, now: now)
    }
    private func keepProjectSoon() {
        guard project != nil, !isKeeping else { return }
        isKeeping = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.isKeeping = false
            self?.keepProject()
        }
    }

    /// Opens a new, unsaved script in a window.
    @discardableResult
    static func open(_ script: Script, named name: String, notice: ScriptImport.Notice? = nil, prepare: (ScriptDocument) -> Void = { _ in }) -> ScriptDocument {
        let document = ScriptDocument()
        document.adopt(script, named: name)
        document.importNotice = notice
        prepare(document)
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        return document
    }

    private static func openCopy(of id: String) -> ScriptDocument? {
        NSDocumentController.shared.documents.compactMap { $0 as? ScriptDocument }.first { $0.project?.id == id }
    }

    /// Opens a project this Mac already knows: its window, its file, or the copy kept here.
    static func open(_ project: SharedProject) {
        if let open = openCopy(of: project.id) { open.showWindows(); return }
        let fresh = { _ = open(project.script, named: project.title) { $0.project = project } }
        var stale = false
        guard let mark = project.bookmark,
              let url = (try? URL(resolvingBookmarkData: mark, options: .withSecurityScope, bookmarkDataIsStale: &stale)) ?? (try? URL(resolvingBookmarkData: mark, bookmarkDataIsStale: &stale)),
              !url.pathComponents.contains(".Trash") else { return fresh() }
        _ = url.startAccessingSecurityScopedResource()
        guard SharedStore.tagged(url) == project.id else { return fresh() }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in if document == nil { fresh() } }
    }

    /// Opens what a private link leads to.
    static func open(_ link: PrivateLink, done: @escaping (Error?) -> Void) {
        if let known = openCopy(of: link.id)?.project ?? SharedStore.get(link.id) { open(known); done(nil); return }
        let connect: (@escaping (Link?) -> Void) -> Void = { SharedServer.connect(link, done: $0) }
        connect { line in
            guard let line else { done(SharedServer.Problem(errorDescription: "Couldn’t reach this project. Check your connection, then try again.")); return }
            CoWritingSession.arrive(on: line, key: link.key) { result in
                switch result {
                case .failure(let error): done(error)
                case .success(let arrival):
                    let document = open(Script(titlePage: arrival.page, elements: arrival.doc.elements), named: arrival.title)
                    guard let text = document.windowController?.editor.text else { return }
                    document.project = arrival.project(link)
                    document.begin(CoWritingSession(joining: arrival, text: text, invite: nil, key: link.key, reconnect: connect))
                    document.keepProject(now: true)
                    done(nil)
                }
            }
        }
    }

    func begin(_ session: CoWritingSession) {
        sharing.notice = nil
        sharing.session = session
        session.onEdited = { [weak self] in
            self?.updateChangeCount(.changeDone)
            self?.keepProjectSoon()
        }
        session.onTitle = { [weak self] in
            self?.project?.title = $0
            self?.keepProjectSoon()
        }
        session.onReplaced = { [weak self] mine in
            let name = "\(self?.plainName ?? "Script") (my changes)"
            Self.open(mine, named: name, notice: .init(title: "Your changes were kept separately", text: "The shared project moved on too far while you were away to add your changes to it. They are here, as a script of their own."))
        }
        session.onGone = { [weak self] in self?.forgetProject(quietly: true) }
        session.onTitlePage = { [weak self] in
            self?.titlePage = $0
            self?.updateChangeCount(.changeDone)
            self?.keepProjectSoon()
        }
        session.onEnd = { [weak self, weak session] in
            if case .ended(let why)? = session?.status, self?.isStopping != true { self?.sharing.notice = why }
            self?.sharing.session = nil
        }
    }

    /// Opens a co-writer's script as a copy that stays in step with theirs.
    static func join(_ invite: Invite, done: @escaping (Error?) -> Void) {
        let connect: (@escaping (Link?) -> Void) -> Void = { Relay.joinAnywhere(invite, done: $0) }
        connect { link in
            guard let link else { done(CoWritingSession.JoinError.notFound); return }
            CoWritingSession.arrive(on: link) { result in
                switch result {
                case .failure(let error): done(error)
                case .success(let arrival):
                    let document = ScriptDocument()
                    document.adopt(Script(titlePage: arrival.page, elements: arrival.doc.elements), named: arrival.title)
                    NSDocumentController.shared.addDocument(document)
                    document.makeWindowControllers()
                    document.showWindows()
                    if let text = document.windowController?.editor.text {
                        document.begin(CoWritingSession(joining: arrival, text: text, invite: invite, reconnect: connect))
                    }
                    done(nil)
                }
            }
        }
    }

    override func close() {
        keepProject(now: true)
        sharing.session?.stop()
        super.close()
    }

    // MARK: Reading and writing

    static func decode(_ data: Data) throws -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return s }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }

    override func data(ofType typeName: String) throws -> Data { Data(Fountain.write(script).utf8) }

    /// A file that belongs to a shared project opens as the project, as it was last seen here.
    override func read(from url: URL, ofType typeName: String) throws {
        try super.read(from: url, ofType: typeName)
        guard windowController == nil, let id = SharedStore.tagged(url) else { return }
        guard Self.openCopy(of: id) == nil else { SharedStore.tag(url, nil); return } // a duplicate of one that is open
        guard let known = SharedStore.get(id) else { return }
        if !known.files.contains(SharedStore.fingerprint(try Data(contentsOf: url))) { setAside = Script(titlePage: titlePage, elements: loaded) }
        project = known
        titlePage = known.page
        loaded = known.doc.elements
        importedName = known.title
    }

    override func writeSafely(to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType) throws {
        guard operation != .saveToOperation else { return try super.writeSafely(to: url, ofType: typeName, for: operation) }
        if project != nil {
            // Noted before writing, along with the one before, so that a crash in between is not taken for someone else's change.
            sharing.session?.flush()
            let print = SharedStore.fingerprint(try data(ofType: typeName))
            if let old = project?.files, old.last != print { project?.files = old.suffix(1) + [print] }
            keepProject(now: true)
        }
        try super.writeSafely(to: url, ofType: typeName, for: operation)
        SharedStore.tag(url, project?.id)
        if project != nil, operation != .autosaveElsewhereOperation, project?.bookmark == nil || url != fileURL {
            project?.bookmark = (try? url.bookmarkData(options: .withSecurityScope)) ?? (try? url.bookmarkData())
            keepProject()
        }
    }

    override func read(from data: Data, ofType typeName: String) throws {
        let script = Fountain.parse(try Self.decode(data))
        if let windowController, let session = sharing.session, session.isOnlineProject {
            // Going back to an older version is an edit like any other, for everyone.
            titlePage = script.titlePage
            session.changeTitlePage(script.titlePage)
            windowController.editor.text.load(script.elements)
            session.textChanged()
            return
        }
        titlePage = script.titlePage
        if let windowController {
            sharing.session?.stop() // the text is about to be replaced by an older version
            undoManager?.removeAllActions()
            windowController.editor.text.load(script.elements)
        } else {
            loaded = script.elements
        }
    }

    func setTitlePage(_ new: TitlePage) {
        let old = titlePage
        guard old != new else { return }
        if let session = sharing.session {
            updateChangeCount(.changeDone)
            session.changeTitlePage(new)
        } else {
            undoManager?.registerUndo(withTarget: self) { $0.setTitlePage(old) }
            undoManager?.setActionName("Edit Title Page")
        }
        titlePage = new
    }

    // MARK: Export and print

    @objc func exportPDF(_ sender: Any?) {
        export(.pdf) { PDFExport.render($0, paper: .preferred) }
    }

    @objc func exportFDX(_ sender: Any?) {
        export(UTType(FileKind.fdx) ?? UTType(filenameExtension: "fdx")!) { FinalDraft.write($0) }
    }

    private func export(_ type: UTType, _ make: @escaping (Script) -> Data) {
        guard let window = windowForSheet else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = ((displayName ?? "Script") as NSString).deletingPathExtension
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do { try make(self.script).write(to: url, options: .atomic) } catch { self.presentError(error) }
        }
    }

    override func printOperation(withSettings settings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let paper = Paper.preferred
        let info = printInfo.copy() as! NSPrintInfo
        info.paperSize = NSSize(width: paper.width, height: paper.height)
        info.dictionary().addEntries(from: settings)
        guard let pdf = PDFDocument(data: PDFExport.render(script, paper: paper)),
              let operation = pdf.printOperation(for: info, scalingMode: .pageScaleNone, autoRotate: false) else {
            throw CocoaError(.featureUnsupported)
        }
        return operation
    }
}
