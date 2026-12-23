import ScriptCore
import SwiftUI

/// What a blank page offers besides writing. It goes away with the first letter.
struct StartView: View {
    @ObservedObject var model: ScriptModel
    @State private var recent: [URL] = []

    var body: some View {
        // Recent scripts are the first to go when the window is short.
        ViewThatFits(in: .vertical) {
            // A hidden view still answers VoiceOver, so there has to be nothing in it.
            if model.isBlank, !model.showingCards {
                choices(recent)
                choices([])
            }
        }
        .frame(width: 330)
        .onAppear(perform: refresh)
        .onChange(of: model.isBlank) { refresh() }
    }

    private func choices(_ recent: [URL]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Start typing, or").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 6)
            StartRow(symbol: "square.and.arrow.down", title: "Import a script", detail: "PDF, Final Draft, Fountain or text") { ScriptImport.chooseFiles() }
            StartRow(symbol: "person.2", title: "Join a co-writer", detail: "With the link or invite they sent you") {
                NSApp.sendAction(#selector(AppDelegate.joinScript(_:)), to: nil, from: nil)
            }
            StartRow(symbol: "text.book.closed", title: "Look at a sample", detail: "Two pages that show how it works") {
                NSApp.sendAction(#selector(AppDelegate.openSample(_:)), to: nil, from: nil)
            }
            if !recent.isEmpty {
                Text("Recent").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4)
                ForEach(recent, id: \.self) { url in
                    RecentRow(url: url)
                }
            }
        }
    }

    private func refresh() {
        recent = Array(NSDocumentController.shared.recentDocumentURLs.filter { FileManager.default.fileExists(atPath: $0.path) }.prefix(3))
    }
}

private struct RowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
            .padding(.vertical, 8)
        }
        .buttonStyle(RowStyle())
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
