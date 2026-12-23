import ScriptCore
import SwiftUI

/// Where to begin, shown when no script is open. It leaves once one is.
final class StartWindow {
    static let shared = StartWindow()
    private(set) var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Welcome to \(AppInfo.name)"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.isRestorable = false
            window = w
        }
        guard let window else { return }
        if !window.isVisible {
            let content = NSHostingController(rootView: StartView(recent: StartView.recentFiles()))
            window.contentViewController = content
            window.setContentSize(content.view.fittingSize) // or it would be centered before it has a size
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
}

struct StartView: View {
    let recent: [URL]

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            Text("Welcome to \(AppInfo.name)").font(.title.bold()).padding(.top, 10)
            Text("How would you like to start?").foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, 22)
            VStack(spacing: 8) {
                StartRow(symbol: "plus", title: "New Script", detail: "Start with a blank page") { NSDocumentController.shared.newDocument(nil) }
                    .keyboardShortcut(.defaultAction)
                StartRow(symbol: "square.and.arrow.down", title: "Import a Script", detail: "PDF, Final Draft, Fountain or text") { ScriptImport.chooseFiles() }
                StartRow(symbol: "person.2", title: "Join a Script", detail: "With the link or invite you were sent") {
                    NSApp.sendAction(#selector(AppDelegate.joinScript(_:)), to: nil, from: nil)
                }
                StartRow(symbol: "text.book.closed", title: "Look at a Sample", detail: "Two pages that show how it works") {
                    NSApp.sendAction(#selector(AppDelegate.openSample(_:)), to: nil, from: nil)
                }
            }
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recent").font(.callout).foregroundStyle(.secondary).padding(.leading, 14).padding(.bottom, 2)
                    ForEach(recent, id: \.self) { RecentRow(url: $0) }
                }
                .padding(.top, 20)
            }
        }
        .padding(.horizontal, 36).padding(.top, 40).padding(.bottom, 32)
        .frame(width: 440)
    }

    static func recentFiles() -> [URL] {
        Array(NSDocumentController.shared.recentDocumentURLs.filter { FileManager.default.fileExists(atPath: $0.path) }.prefix(3))
    }
}

private struct RowStyle: ButtonStyle {
    /// How strongly the row stands out while nothing points at it.
    var rest = 0.0
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.09 : rest), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

private struct StartRow: View {
    let symbol: String, title: String, detail: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.body.weight(.medium))
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 11)
        }
        .buttonStyle(RowStyle(rest: 0.045))
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

private struct RecentRow: View {
    let url: URL

    var body: some View {
        Button { ScriptImport.open([url]) } label: {
            HStack(spacing: 14) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20).frame(width: 30)
                Text(url.deletingPathExtension().lastPathComponent).lineLimit(1).truncationMode(.middle)
            }
            .padding(.vertical, 5)
        }
        .buttonStyle(RowStyle())
        .help(url.path)
    }
}
