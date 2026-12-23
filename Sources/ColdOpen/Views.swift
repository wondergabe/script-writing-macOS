import PDFKit
import ScriptCore
import SwiftUI

/// "INT. KITCHEN - NIGHT" taken apart, so that the place can stand out and the rest sit under it.
struct SceneParts {
    var place: String
    var detail: String
    var symbol: String?

    init(_ title: String) {
        if let parts = SmartType.split(title), !parts.place.isEmpty {
            place = parts.place
            let time = parts.time ?? ""
            let setting = parts.intro.replacingOccurrences(of: ".", with: "").trimmingCharacters(in: .whitespaces)
            detail = [setting, time].filter { !$0.isEmpty }.joined(separator: " · ")
            symbol = Self.symbol(time)
        } else if let dash = title.range(of: " - ", options: .backwards), let found = Self.symbol(String(title[dash.upperBound...])) {
            // "THE WOODS - NIGHT", without INT. or EXT.
            place = String(title[..<dash.lowerBound])
            detail = String(title[dash.upperBound...])
            symbol = found
        } else {
            place = title.isEmpty ? "New scene" : title
            detail = ""
        }
    }

    private static func symbol(_ time: String) -> String? {
        let words = Set(time.uppercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["NIGHT", "EVENING", "MIDNIGHT"]) { return "moon.fill" }
        if !words.isDisjoint(with: ["DAWN", "DUSK", "SUNRISE", "SUNSET"]) { return "sun.horizon.fill" }
        if !words.isDisjoint(with: ["DAY", "MORNING", "AFTERNOON", "NOON"]) { return "sun.max.fill" }
        return nil
    }
}

private struct SceneDetail: View {
    let parts: SceneParts

    var body: some View {
        HStack(spacing: 4) {
            if let symbol = parts.symbol { Image(systemName: symbol).imageScale(.small).accessibilityHidden(true) }
            Text(parts.detail)
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
}

struct SidebarView: View {
    @ObservedObject var model: ScriptModel

    private var isEmpty: Bool { model.items.allSatisfy { $0.title.isEmpty } }

    var body: some View {
        List(selection: Binding(get: { model.currentItem }, set: { id in
            if let id, id != model.currentItem { model.editor?.text.show(element: id) }
        })) {
            if !isEmpty {
                Section("Scenes") {
                    ForEach(model.items) { item in
                        row(item).tag(item.id)
                    }
                    .onMove { from, to in
                        if let first = from.first { model.editor?.moveItem(from: first, to: to) }
                    }
                }
            }
            if !model.notes.isEmpty {
                Section("Notes") {
                    ForEach(model.notes) { note in
                        Label { Text(note.text).font(.callout).lineLimit(3) } icon: { Image(systemName: "lightbulb") }
                            .padding(.vertical, 2).tag(note.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if isEmpty, model.notes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "list.bullet.rectangle").font(.title).foregroundStyle(.tertiary)
                    Text("Your scenes will be listed here").foregroundStyle(.secondary)
                }
                .font(.callout).multilineTextAlignment(.center).padding(20)
            }
        }
    }

    @ViewBuilder private func row(_ item: OutlineItem) -> some View {
        if item.isSection {
            Text(item.title).font(.headline).padding(.top, 6)
        } else {
            let parts = SceneParts(item.title)
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(item.sceneNumber ?? "\(item.number ?? 0)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 18, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(parts.place).font(.callout.weight(.medium)).lineLimit(2)
                    HStack(spacing: 6) {
                        SceneDetail(parts: parts)
                        Spacer(minLength: 0)
                        Text("p. \(item.page)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if !item.synopsis.isEmpty {
                        Text(item.synopsis).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
    }
}

/// A place to put a thought without leaving the line being written.
struct JotView: View {
    var onDone: (String) -> Void
    @State private var thought = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lightbulb").foregroundStyle(.tint)
            TextField("Jot it down, then press Return", text: $thought)
                .textFieldStyle(.plain).focused($focused).onSubmit { onDone(thought) }
        }
        .font(.body)
        .padding(14)
        .frame(width: 340)
        .onAppear { focused = true }
    }
}

struct StatusBar: View {
    @ObservedObject var model: ScriptModel

    @ViewBuilder private var formatLabel: some View {
        let mistakes = model.issues.filter { !$0.isSuggestion }.count, ideas = model.issues.count - mistakes
        if mistakes > 0 { Label("\(mistakes) to fix", systemImage: "exclamationmark.circle") }
        else if ideas > 0 { Label("\(ideas) \(ideas == 1 ? "suggestion" : "suggestions")", systemImage: "text.badge.checkmark") }
        else { Label("Format", systemImage: "checkmark.circle") }
    }

    private func key(_ name: String, _ result: ElementKind) -> some View {
        HStack(spacing: 6) {
            Text(name).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 1)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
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
            Button { model.checking.toggle() } label: { formatLabel }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Check for lines that aren’t in standard script format")
                .popover(isPresented: $model.checking, arrowEdge: .top) { FormatPanel(model: model) }
                .onChange(of: model.checking) { model.editor?.updateSummary() }
            Text("\(model.words.formatted()) \(model.words == 1 ? "word" : "words")").foregroundStyle(.secondary)
            Text(model.showingCards ? "\(model.pageCount) \(model.pageCount == 1 ? "page" : "pages")" : "Page \(model.page) of \(model.pageCount)")
                .foregroundStyle(.secondary)
            if !model.showingCards {
                Menu("\(Int((model.zoom * 100).rounded()))%") {
                    Button("Fit Width") { model.editor?.zoomToWidth() }
                    Divider()
                    ForEach([75, 100, 125, 150, 200], id: \.self) { n in
                        Button("\(n)%") { model.editor?.zoom = CGFloat(n) / 100 }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Zoom")
            }
        }
        .font(.callout.monospacedDigit())
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Styling.desk))
        .overlay(alignment: .top) { Divider().opacity(0.6) }
    }
}

struct CardsView: View {
    @ObservedObject var model: ScriptModel
    var onOpen: (Int) -> Void
    @State private var target: Int?

    private var isEmpty: Bool { model.items.allSatisfy { $0.title.isEmpty && $0.synopsis.isEmpty } }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 20)], spacing: 20) {
                ForEach(isEmpty ? [] : Array(model.items.enumerated()), id: \.element.id) { index, item in
                    Card(item: item, onOpen: { onOpen(item.id) }, onSynopsis: { model.editor?.setSynopsis($0, itemID: item.id) })
                        .overlay(alignment: .leading) {
                            if target == index { Capsule().fill(Color.accentColor).frame(width: 3).offset(x: -12) }
                        }
                        .draggable("\(index)") {
                            Text(SceneParts(item.title).place).font(.callout.weight(.medium)).padding(12)
                                .background(Color(nsColor: Styling.paper), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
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
            .padding(28)
        }
        .background(Color(nsColor: Styling.desk))
        .overlay {
            if isEmpty {
                ContentUnavailableView("No Scenes Yet", systemImage: "rectangle.grid.2x2",
                                       description: Text("Each scene you write becomes a card you can summarize and drag into a new order."))
            }
        }
    }
}

private struct Card: View {
    let item: OutlineItem
    var onOpen: () -> Void
    var onSynopsis: (String) -> Void
    @State private var draft: String
    @State private var hovering = false
    @FocusState private var editing: Bool

    init(item: OutlineItem, onOpen: @escaping () -> Void, onSynopsis: @escaping (String) -> Void) {
        self.item = item
        self.onOpen = onOpen
        self.onSynopsis = onSynopsis
        _draft = State(initialValue: item.synopsis)
    }

    private func commit() { if draft != item.synopsis { onSynopsis(draft) } }

    private var length: String {
        guard item.eighths > 0 else { return "p. \(item.page)" }
        return "p. \(item.page) · \(Pagination.formatEighths(item.eighths)) \(item.eighths > 8 ? "pages" : "page")"
    }

    var body: some View {
        let parts = SceneParts(item.title), shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.isSection ? item.title : parts.place).font(item.isSection ? .title3.bold() : .headline).lineLimit(2)
                    if !item.isSection, !parts.detail.isEmpty { SceneDetail(parts: parts) }
                }
                Spacer(minLength: 4)
                if let number = item.number {
                    Text(item.sceneNumber ?? "\(number)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onOpen)
            TextField("Add a synopsis", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(3...4).focused($editing).font(.callout)
                .onSubmit(commit)
                .padding(.top, 10)
            Spacer(minLength: 6)
            HStack {
                if !item.isSection { Text(length).foregroundStyle(.secondary).monospacedDigit() }
                Spacer()
                Button("Open", action: onOpen).buttonStyle(.plain).foregroundStyle(.tint).opacity(hovering ? 1 : 0)
                    .help("Go to this scene in the script")
            }
            .font(.caption)
        }
        .padding(16)
        .frame(height: 176)
        .background(Color(nsColor: Styling.paper), in: shape)
        .overlay(shape.strokeBorder(editing ? Color.accentColor : Color(nsColor: Styling.paperEdge), lineWidth: editing ? 2 : 1))
        .shadow(color: .black.opacity(hovering ? 0.16 : 0.07), radius: hovering ? 8 : 3, y: hovering ? 3 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
        .contextMenu { Button("Open in Script", action: onOpen) }
        .accessibilityAction(named: "Open in Script", onOpen)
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

    /// With the usual credit filled in when there is an author but no credit.
    private var finished: TitlePage {
        var done = page
        if !done.isEmpty, done["Credit"].isEmpty, !done.author.isEmpty { done["Credit"] = "written by" }
        return done
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Form {
                    Section {
                        TextField("Title", text: field("Title"))
                        TextField("Credit", text: field("Credit"), prompt: Text("written by"))
                        TextField("Author", text: Binding(get: { page.author }, set: { page.author = $0 }))
                        TextField("Source", text: field("Source"), prompt: Text("based on the novel by…"), axis: .vertical).lineLimit(1...3)
                    } header: { Text("Title Page").font(.title2.bold()).padding(.bottom, 4) }
                    Section {
                        TextField("Draft date", text: field("Draft date"))
                        TextField("Contact", text: field("Contact"), prompt: Text("Name, address, email"), axis: .vertical).lineLimit(3...6)
                    }
                }
                .formStyle(.grouped)
                .frame(width: 400)
                TitlePagePreview(page: finished).padding(.trailing, 28).padding(.vertical, 28)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") { onSave(finished) }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 720, height: 480)
    }
}

/// The page exactly as it will print, because it is drawn by the same code.
private struct TitlePagePreview: View {
    let page: TitlePage

    var body: some View {
        let paper = Paper.preferred, width = 288.0
        let sheet = page.isEmpty ? nil : PDFDocument(data: PDFExport.render(Script(titlePage: page, elements: []), paper: paper))
        ZStack {
            Color.white
            if let image = sheet?.page(at: 0)?.thumbnail(of: NSSize(width: paper.width * 2, height: paper.height * 2), for: .mediaBox) {
                Image(nsImage: image).resizable()
            } else {
                Text("Your title page will appear here").font(.callout).foregroundStyle(.gray).padding()
            }
        }
        .frame(width: width, height: width * paper.height / paper.width)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
        .accessibilityLabel("Preview of the title page")
    }
}

struct ReportView: View {
    let stats: ScriptStatistics
    var onClose: () -> Void

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(label).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func speaker(_ s: ScriptStatistics.Speaker) -> some View {
        let share = Double(s.words) / Double(max(stats.dialogueWords, 1))
        let most = Double(stats.speakers.first?.words ?? 1)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(s.name).fontWeight(.medium).lineLimit(1)
                Spacer()
                Text("\(s.speeches) \(s.speeches == 1 ? "speech" : "speeches"), \(s.scenes) \(s.scenes == 1 ? "scene" : "scenes")")
                    .font(.callout).foregroundStyle(.secondary)
                Text(share.formatted(.percent.precision(.fractionLength(0)))).frame(width: 44, alignment: .trailing)
            }
            .monospacedDigit()
            GeometryReader { g in
                Capsule().fill(.quaternary)
                Capsule().fill(.tint).frame(width: max(4, g.size.width * Double(s.words) / max(most, 1)))
            }
            .frame(height: 5).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Script Report").font(.title2.bold()).padding([.horizontal, .top], 24)
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    tile(stats.pages.formatted(), stats.pages == 1 ? "page" : "pages")
                    tile(stats.scenes.formatted(), stats.scenes == 1 ? "scene" : "scenes")
                    tile(stats.words.formatted(), stats.words == 1 ? "word" : "words")
                }
                GridRow {
                    tile(stats.interior.formatted(), "interior")
                    tile(stats.exterior.formatted(), "exterior")
                    tile((Double(stats.dialogueWords) / Double(max(stats.words, 1))).formatted(.percent.precision(.fractionLength(0))), "dialogue")
                }
            }
            .padding(24)
            Text("Who Talks Most").font(.headline).padding(.horizontal, 24)
            ScrollView {
                VStack(spacing: 16) { ForEach(stats.speakers) { speaker($0) } }
                    .padding(.horizontal, 24).padding(.vertical, 14)
            }
            .overlay {
                if stats.speakers.isEmpty { Text("Characters appear here once they speak.").foregroundStyle(.secondary) }
            }
            HStack { Spacer(); Button("Done", action: onClose).keyboardShortcut(.defaultAction) }.padding(20)
        }
        .frame(width: 520, height: 620)
    }
}
