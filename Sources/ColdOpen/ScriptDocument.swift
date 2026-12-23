import AppKit
import PDFKit
import ScriptCore
import UniformTypeIdentifiers

enum FileKind {
    static let fountain = "com.quote-unquote.fountain"
    static let fdx = "com.finaldraft.fdx"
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
        let ext = url.pathExtension.lowercased()
        if ext == "fountain" || ext == "spmd" { return try super.makeDocument(withContentsOf: url, ofType: FileKind.fountain) }

        let document = ScriptDocument()
        let name = url.deletingPathExtension().lastPathComponent
        let data = try Data(contentsOf: url)
        if ext == "fdx" {
            let result = try FinalDraft.read(data)
            document.adopt(result.script, named: name)
            document.importNotice = result.notImported
        } else {
            document.adopt(Fountain.parse(try ScriptDocument.decode(data)), named: name)
        }
        return document
    }
}

@objc(ScriptDocument)
final class ScriptDocument: NSDocument {
    private(set) var titlePage = TitlePage()
    private var loaded: [Element] = []
    private var importedName: String?
    var importNotice: [String] = []
    private weak var windowController: ScriptWindowController?

    var elements: [Element] { windowController?.editor.text.currentElements() ?? loaded }
    var script: Script { Script(titlePage: titlePage, elements: elements) }

    override class var autosavesInPlace: Bool { true }
    override class var readableTypes: [String] { [FileKind.fountain, FileKind.fdx, UTType.plainText.identifier] }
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

    override func makeWindowControllers() {
        let controller = ScriptWindowController(document: self, elements: loaded)
        addWindowController(controller)
        windowController = controller
        loaded = []
        if !importNotice.isEmpty {
            let notice = importNotice
            importNotice = []
            DispatchQueue.main.async { [weak controller] in
                guard let window = controller?.window else { return }
                let alert = NSAlert()
                alert.messageText = "Opened as a new script"
                alert.informativeText = "Your Final Draft file has not been changed. \(AppInfo.name) can’t show everything in it, so these were left out: \(notice.formatted(.list(type: .and)))."
                alert.beginSheetModal(for: window)
            }
        }
    }

    // MARK: Writing together

    let sharing = SharingModel()

    func share() {
        guard sharing.session == nil, let text = windowController?.editor.text else { return }
        begin(CoWritingSession(hosting: text, page: titlePage, title: displayName ?? "Script"))
        sharing.session?.listen()
    }

    func begin(_ session: CoWritingSession) {
        sharing.notice = nil
        sharing.session = session
        session.onEdited = { [weak self] in self?.updateChangeCount(.changeDone) }
        session.onTitlePage = { [weak self] in
            self?.titlePage = $0
            self?.updateChangeCount(.changeDone)
        }
        session.onEnd = { [weak self, weak session] in
            if case .ended(let why)? = session?.status { self?.sharing.notice = why }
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

    override func read(from data: Data, ofType typeName: String) throws {
        let script = Fountain.parse(try Self.decode(data))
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
