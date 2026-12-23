import AppKit
import ScriptCore
import SwiftUI
import UniformTypeIdentifiers

/// Turns PDFs, Final Draft files and plain text into new, editable scripts. The original file is never touched.
enum ScriptImport {
    struct Notice {
        var title: String
        var text: String
    }

    struct Imported {
        var script: Script
        var notice: Notice?
    }

    enum Problem: LocalizedError {
        case oldFinalDraft
        var errorDescription: String? { "This file is from Final Draft 7 or earlier, which used a private format." }
        var recoverySuggestion: String? { "Open it in a newer Final Draft, save it as .fdx or PDF, and import that." }
    }

    static let types = [FileKind.pdf, FileKind.fdx, FileKind.fdxt, FileKind.fountain, UTType.plainText.identifier].compactMap { UTType($0) }

    static func isNative(_ url: URL) -> Bool { ["fountain", "spmd"].contains(url.pathExtension.lowercased()) }

    /// Whether a dropped file is one this app can turn into a script.
    static func accepts(_ url: URL) -> Bool {
        ["pdf", "fdx", "fdxt", "fdr", "fountain", "spmd", "txt"].contains(url.pathExtension.lowercased())
    }

    /// Safe to call from any thread. `progress` returns false to stop.
    static func read(_ url: URL, progress: (Double) -> Bool = { _ in true }) throws -> Imported {
        let data = try Data(contentsOf: url)
        switch url.pathExtension.lowercased() {
        case "pdf":
            let result = try PDFImport.read(data, progress: progress)
            var notes: [String] = []
            if result.scannedPages > 0 {
                notes.append("\(count(result.scannedPages, "page was a picture", "pages were pictures")) of text, so the words were recognized from the image. Read through for mistakes.")
            }
            if result.isRoughScan { notes.append("macOS’s best text recognition wasn’t available, so a simpler one was used and there will be more mistakes than usual. Importing again later, or after restarting your Mac, may read it better.") }
            if result.emptyPages > 0 { notes.append("\(count(result.emptyPages, "page", "pages")) had no text that could be read.") }
            if !result.looksLikeScript { notes.append("No scenes or dialogue were found, so everything came in as action.") }
            return Imported(script: result.script, notice: notes.isEmpty ? nil : Notice(title: "Check this script", text: notes.joined(separator: "\n\n")))
        case "fdx", "fdxt":
            let result = try FinalDraft.read(data)
            let left = result.notImported
            return Imported(script: result.script, notice: left.isEmpty ? nil : Notice(
                title: "Opened as a new script",
                text: "Your Final Draft file has not been changed. \(AppInfo.name) can’t show everything in it, so these were left out: \(left.formatted(.list(type: .and)))."))
        case "fdr":
            throw Problem.oldFinalDraft
        case "txt":
            var script = Fountain.parse(try ScriptDocument.decode(data))
            script.elements = Loose.tidy(script.elements) // often rough notes
            return Imported(script: script)
        default:
            return Imported(script: Fountain.parse(try ScriptDocument.decode(data)))
        }
    }

    private static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

    /// Reads in the background, showing how far it is if that takes more than a moment.
    @discardableResult
    static func run(_ url: URL, reader: @escaping (URL, (Double) -> Bool) throws -> Imported = { try read($0, progress: $1) },
                    done: @escaping (Result<Imported, Error>) -> Void) -> ImportProgress {
        let state = ImportProgress(name: url.lastPathComponent)
        let panel = ProgressPanel(state)
        var isDone = false
        func finish(_ result: Result<Imported, Error>) {
            guard !isDone else { return }
            isDone = true
            panel.finish()
            done(result)
        }
        // Text recognition can't be interrupted, so cancelling doesn't wait for it to notice.
        state.onCancel = { finish(.failure(CocoaError(.userCancelled))) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { panel.show() }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try reader(url) { state.report($0) } }
            DispatchQueue.main.async { finish(result) }
        }
        return state
    }

    static func open(_ urls: [URL]) {
        for url in urls {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error { NSApp.presentError(error) }
            }
        }
    }

    static func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        panel.message = "Choose a PDF or Final Draft file. It opens as a new script you can edit, and the original stays as it is."
        panel.prompt = "Import"
        panel.begin { if $0 == .OK { open(panel.urls) } }
    }

    // MARK: Drag and drop

    static func files(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter(accepts)
    }

    static func hasFiles(_ info: NSDraggingInfo) -> Bool { info.draggingPasteboard.availableType(from: [.fileURL]) != nil }

    static func drop(_ info: NSDraggingInfo) -> Bool {
        let urls = files(info)
        // Let the drag finish first, so that its picture isn't stuck on screen.
        if !urls.isEmpty { DispatchQueue.main.async { open(urls) } }
        return !urls.isEmpty
    }
}

final class ImportProgress: ObservableObject {
    let name: String
    @Published private(set) var fraction = 0.0
    @Published private(set) var isSlow = false
    var onCancel: () -> Void = {}
    private let lock = NSLock()
    private var isCancelled = false
    private var slowTimer: Timer?

    init(name: String) {
        self.name = name
        watch()
    }

    deinit { slowTimer?.invalidate() }

    private func watch() {
        isSlow = false
        slowTimer?.invalidate()
        slowTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in self?.isSlow = true }
    }

    func cancel() {
        lock.withLock { isCancelled = true }
        onCancel()
        onCancel = {}
    }

    /// Called from the thread doing the work. False means stop.
    func report(_ value: Double) -> Bool {
        DispatchQueue.main.async {
            guard value != self.fraction else { return }
            self.fraction = value
            self.watch()
        }
        return lock.withLock { !isCancelled }
    }
}

private final class ProgressPanel {
    private let state: ImportProgress
    private var window: NSWindow?
    private var isDone = false

    init(_ state: ImportProgress) { self.state = state }

    func show() {
        guard !isDone else { return }
        let w = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "Importing"
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.contentViewController = NSHostingController(rootView: ProgressForm(state: state))
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    func finish() {
        isDone = true
        window?.close()
        window = nil
    }
}

private struct ProgressForm: View {
    @ObservedObject var state: ImportProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reading “\(state.name)”").lineLimit(1).truncationMode(.middle)
            ProgressView(value: state.fraction)
            if state.isSlow {
                Text("Scanned pages are read by macOS, which can take a moment to get ready.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { state.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}
