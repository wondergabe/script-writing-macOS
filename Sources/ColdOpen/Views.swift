import ScriptCore
import SwiftUI

struct SidebarView: View {
    @ObservedObject var model: ScriptModel

    var body: some View {
        List(selection: Binding(get: { model.currentItem }, set: { id in
            if let id, id != model.currentItem { model.editor?.text.show(element: id) }
        })) {
            Section("Scenes") {
                ForEach(model.items) { item in
                    row(item).tag(item.id)
                }
                .onMove { from, to in
                    if let first = from.first { model.editor?.moveItem(from: first, to: to) }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.items.allSatisfy({ $0.title.isEmpty }) {
                VStack(spacing: 14) {
                    Text("Scenes appear here as you write them. Start with INT. or EXT.").foregroundStyle(.secondary)
                    Text("Already have a script?").foregroundStyle(.secondary).padding(.top, 10)
                    Button("Import PDF or Final Draft…") { ScriptImport.chooseFiles() }
                }
                .font(.callout).multilineTextAlignment(.center).padding(16)
            }
        }
    }

    @ViewBuilder private func row(_ item: OutlineItem) -> some View {
        if item.isSection {
            Text(item.title).font(.headline).padding(.top, 4)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.sceneNumber ?? "\(item.number ?? 0)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 18, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title.isEmpty ? "New scene" : item.title).lineLimit(2)
                    if !item.synopsis.isEmpty {
                        Text(item.synopsis).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                Text("p. \(item.page)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }
}

struct StatusBar: View {
    @ObservedObject var model: ScriptModel

    private func key(_ name: String, _ result: ElementKind) -> some View {
        HStack(spacing: 5) {
            Text(name).font(.caption).padding(.horizontal, 5).padding(.vertical, 1)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            Text(result.title).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        HStack(spacing: 16) {
            if !model.showingCards {
                key("return", PageTextView.afterReturn(model.kind))
                key("tab", PageTextView.afterTab(model.kind))
            }
            Spacer()
            Text("\(model.words.formatted()) words").foregroundStyle(.secondary)
            Text(model.showingCards ? "\(model.pageCount) pages" : "Page \(model.page) of \(model.pageCount)")
        }
        .font(.callout.monospacedDigit())
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct CardsView: View {
    @ObservedObject var model: ScriptModel
    var onOpen: (Int) -> Void
    @State private var target: Int?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 16)], spacing: 16) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    Card(item: item, onOpen: { onOpen(item.id) }, onSynopsis: { model.editor?.setSynopsis($0, itemID: item.id) })
                        .overlay(alignment: .leading) {
                            if target == index { Capsule().fill(Color.accentColor).frame(width: 3).offset(x: -10) }
                        }
                        .draggable("\(index)") { Text(item.title).padding(8) }
                        .dropDestination(for: String.self) { dropped, _ in
                            guard let from = dropped.first.flatMap(Int.init), from != index else { return false }
                            // Dropping on a later card places the scene after it, on an earlier one before it.
                            model.editor?.moveItem(from: from, to: from < index ? index + 1 : index)
                            return true
                        } isTargeted: { on in
                            if on { target = index } else if target == index { target = nil }
                        }
                }
            }
            .padding(24)
        }
        .background(Color(nsColor: Styling.desk))
        .overlay {
            if model.items.isEmpty { Text("Each scene becomes a card. Write a scene heading to add the first one.").foregroundStyle(.secondary) }
        }
    }
}

private struct Card: View {
    let item: OutlineItem
    var onOpen: () -> Void
    var onSynopsis: (String) -> Void
    @State private var draft: String
    @FocusState private var editing: Bool

    init(item: OutlineItem, onOpen: @escaping () -> Void, onSynopsis: @escaping (String) -> Void) {
        self.item = item
        self.onOpen = onOpen
        self.onSynopsis = onSynopsis
        _draft = State(initialValue: item.synopsis)
    }

    private func commit() { if draft != item.synopsis { onSynopsis(draft) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.title.isEmpty ? "New scene" : item.title)
                    .font(item.isSection ? .title3.bold() : .headline).lineLimit(2)
                Spacer(minLength: 6)
                if let number = item.number { Text(item.sceneNumber ?? "\(number)").foregroundStyle(.secondary).monospacedDigit() }
            }
            TextField("Add a synopsis", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(3...5).focused($editing)
                .onSubmit(commit)
            Spacer(minLength: 0)
            HStack {
                if !item.isSection {
                    Text("Page \(item.page), length \(Pagination.formatEighths(item.eighths))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open", action: onOpen).buttonStyle(.link).font(.caption)
            }
        }
        .padding(12)
        .frame(height: 158)
        .background(Color(nsColor: Styling.paper), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: Styling.paperEdge)))
        .onChange(of: item.synopsis) { _, new in if !editing { draft = new } }
        .onChange(of: editing) { _, now in if !now { commit() } }
        .onChange(of: draft) { commit() } // at once, so closing or quitting can't lose it
    }
}

struct TitlePageForm: View {
    @State var page: TitlePage
    var onSave: (TitlePage) -> Void
    var onCancel: () -> Void

    private func field(_ key: String) -> Binding<String> {
        Binding(get: { page[key] }, set: { page[key] = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Title", text: field("Title"))
                TextField("Credit", text: field("Credit"), prompt: Text("written by"))
                TextField("Author", text: Binding(get: { page.author }, set: { page.author = $0 }))
                TextField("Source", text: field("Source"), prompt: Text("based on the novel by…"), axis: .vertical).lineLimit(1...3)
                TextField("Draft date", text: field("Draft date"))
                TextField("Contact", text: field("Contact"), prompt: Text("Name, address, email"), axis: .vertical).lineLimit(3...6)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save Title Page") {
                    var done = page
                    if !done.isEmpty, done["Credit"].isEmpty, !done.author.isEmpty { done["Credit"] = "written by" }
                    onSave(done)
                }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 480, height: 390)
    }
}

struct ReportView: View {
    let stats: ScriptStatistics
    var onClose: () -> Void

    private func figure(_ label: String, _ value: Int) -> some View {
        LabeledContent(label) { Text(value.formatted()).monospacedDigit() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                figure("Pages", stats.pages)
                figure("Scenes", stats.scenes)
                figure("Interior scenes", stats.interior)
                figure("Exterior scenes", stats.exterior)
                figure("Words", stats.words)
                figure("Words of dialogue", stats.dialogueWords)
            }
            .formStyle(.grouped)
            .frame(height: 290)
            Table(stats.speakers) {
                TableColumn("Character", value: \.name)
                TableColumn("Speeches") { Text($0.speeches.formatted()).monospacedDigit() }.width(70)
                TableColumn("Words") { Text($0.words.formatted()).monospacedDigit() }.width(70)
                TableColumn("Scenes") { Text($0.scenes.formatted()).monospacedDigit() }.width(70)
            }
            HStack { Spacer(); Button("Done", action: onClose).keyboardShortcut(.defaultAction) }.padding(16)
        }
        .frame(width: 520, height: 600)
    }
}
