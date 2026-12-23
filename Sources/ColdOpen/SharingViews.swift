import AppKit
import SwiftUI

final class SharingModel: ObservableObject {
    @Published var session: CoWritingSession?
    @Published var notice: String?
}

/// A co-writer's insertion point, with their name on it.
final class CaretFlag: NSView {
    private var name = ""
    private var color = NSColor.systemOrange
    private static let font = NSFont.systemFont(ofSize: 9, weight: .semibold)

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ person: Person, at point: NSPoint) {
        name = person.name
        color = person.color
        let width = (name as NSString).size(withAttributes: [.font: Self.font]).width + 8
        frame = NSRect(x: point.x - 1, y: point.y - 12, width: width, height: 25)
        setAccessibilityLabel("\(name) is writing here")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSRect(x: 0, y: 6, width: 2, height: 19).fill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width, height: 12), xRadius: 3, yRadius: 3).fill()
        (name as NSString).draw(at: NSPoint(x: 4, y: 0), withAttributes: [.font: Self.font, .foregroundColor: NSColor.white])
    }
}

private struct Badge: View {
    let person: Person
    var body: some View {
        Text(person.name.prefix(1).uppercased())
            .font(.caption.bold()).foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(Color(nsColor: person.color), in: Circle())
            .help(person.name)
    }
}

struct ShareButton: View {
    @ObservedObject var model: SharingModel
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            if let session = model.session { Live(session: session) } else {
                Label("Share", systemImage: "person.2").labelStyle(.titleAndIcon)
            }
        }
        .fixedSize()
        .padding(.horizontal, 4)
    }

    private struct Live: View {
        @ObservedObject var session: CoWritingSession
        var body: some View {
            HStack(spacing: 5) {
                if session.isOnlineProject {
                    if session.others.isEmpty { Image(systemName: "person.2.fill") } else { ForEach(session.others) { Badge(person: $0) } }
                    Text(session.status == .reconnecting ? "Shared, connecting…" : "Shared")
                } else if session.status == .reconnecting {
                    Text("Reconnecting…")
                } else if session.others.isEmpty {
                    Label("Waiting for Co-writer", systemImage: "person.2.wave.2").labelStyle(.titleAndIcon)
                } else {
                    ForEach(session.others) { Badge(person: $0) }
                    Text("Writing together")
                }
            }
        }
    }
}

struct SharePanel: View {
    @ObservedObject var model: SharingModel
    let script: ScriptDocument

    var body: some View {
        Group {
            if let session = model.session {
                if session.isOnlineProject { ProjectPanel(session: session, script: script) } else { Active(session: session) }
            } else { StartSharing(script: script) }
        }
        .padding(18)
        .frame(width: model.session?.isOnlineProject == true ? 400 : 320)
    }

    private struct Active: View {
        @ObservedObject var session: CoWritingSession
        @State private var copied = false

        private var reach: String {
            switch session.isOnline {
            case true?: return "They can join from anywhere while this script is open here."
            case false?: return "Not connected to the internet yet. For now, only people on your Wi-Fi network can join."
            case nil: return "You both need to be on the same Wi-Fi network."
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                Text(session.others.isEmpty ? "Invite someone to write with you" : "Writing together").font(.headline)
                if session.isHost, let invite = session.invite {
                    Text("Send them this invite. They open it on their Mac, or type the code at storyline-app.pages.dev, and you both write in the same script.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("Write with me in Storyline: \(invite.link)\nOr choose File > Join a Script and type \(invite.display)", forType: .string)
                        copied = true
                    } label: {
                        Label(copied ? "Invite Copied" : "Copy Invite", systemImage: copied ? "checkmark" : "doc.on.doc").frame(maxWidth: .infinity)
                    }
                    .controlSize(.large).buttonStyle(.borderedProminent)
                    HStack {
                        Text("Code").foregroundStyle(.secondary)
                        Spacer()
                        Text(invite.display).font(.body.monospaced()).textSelection(.enabled)
                    }
                    Text(reach + " Anyone with the invite can edit until you stop sharing.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if case .problem(let why) = session.status, session.isOnline != true { Text(why).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                if session.status == .reconnecting {
                    Text("Reconnecting. Keep writing; your changes will be sent when you’re back.").foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                ForEach(session.people) { person in
                    HStack {
                        Badge(person: person)
                        Text(person.id == session.me ? "\(person.name) (you)" : person.name)
                    }
                }
                Button(session.isHost ? "Stop Sharing" : "Leave") { session.stop() }
            }
        }
    }
}

private extension View {
    func explains() -> some View { foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

private struct Problem: View {
    let text: String?
    var body: some View { if let text { Text(text).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) } }
}

/// Before a script is shared.
private struct StartSharing: View {
    let script: ScriptDocument
    @State private var name = Person.myName
    @State private var busy = false
    @State private var problem: String?

    private func share() {
        guard !busy else { return }
        Person.myName = name.trimmingCharacters(in: .whitespaces).isEmpty ? "Writer" : name
        busy = true
        problem = nil
        Task { @MainActor in
            do { try await script.shareOnline(as: Person.myName) } catch { problem = error.localizedDescription }
            busy = false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Share this script").font(.headline)
            Text("You make a private link for each person. They can open the script whenever they like, on a Mac or in a browser, and you can turn off any link. No one needs an account.").explains()
            LabeledContent("Your name") { TextField("Your name", text: $name).labelsHidden().textFieldStyle(.roundedBorder).onSubmit(share) }
            Problem(text: problem)
            Button(action: share) { Text(busy ? "Sharing…" : "Share This Script").frame(maxWidth: .infinity) }
                .controlSize(.large).buttonStyle(.borderedProminent).disabled(busy)
            Text("A shared script is kept online so others can open it. Your other scripts stay on this Mac.").font(.caption).explains()
            Divider()
            Button("Write Live with an Invite Code Instead…") { script.shareLive() }.disabled(busy)
        }
    }
}

/// Who can open a script that is kept online.
private struct ProjectPanel: View {
    @ObservedObject var session: CoWritingSession
    let script: ScriptDocument
    @State private var links: [PersonLink] = []
    @State private var name = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var copied: String?
    @State private var turningOff: PersonLink?
    @State private var stopping = false

    private var project: SharedProject? { script.project }

    private func attempt(_ work: @escaping (PrivateLink) async throws -> Void) {
        guard let link = project?.link, !busy else { return }
        busy = true
        problem = nil
        Task { @MainActor in
            do { try await work(link) } catch { problem = error.localizedDescription }
            busy = false
        }
    }
    private func make() {
        let who = name.trimmingCharacters(in: .whitespaces)
        guard !who.isEmpty else { return }
        attempt { links.append(try await SharedServer.addLink($0, for: who)); name = "" }
    }
    private func copy(_ key: String) {
        guard let id = project?.id else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PrivateLink(id: id, key: key).text, forType: .string)
        copied = key
    }
    private func opened(_ link: PersonLink) -> String {
        guard let at = link.opened else { return "Not opened yet" }
        let date = Date(timeIntervalSince1970: at / 1000)
        return date.timeIntervalSinceNow > -60 ? "Last opened just now" : "Last opened \(date.formatted(.relative(presentation: .named)))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if project?.owner == true { owner } else {
                Text("Shared with you").font(.headline)
                Text("You can open this script whenever you like. Everyone’s changes show up here.").explains()
            }
            if session.status == .reconnecting {
                Text(session.problem ?? "Not connected right now. Keep writing; your changes are kept here and sent when you’re back online.").explains()
            }
            Divider()
            Text("Here now").font(.caption).foregroundStyle(.secondary)
            ForEach(session.people) { person in
                HStack {
                    Badge(person: person)
                    Text(person.id == session.me ? "\(person.name) (you)" : person.name)
                }
            }
            Divider()
            if project?.owner == true {
                HStack {
                    Button(copied == project?.key ? "Copied" : "Copy Link for My Other Computer") { if let key = project?.key { copy(key) } }
                    Spacer()
                    Button("Stop Sharing") { stopping = true }.disabled(busy)
                }
                Text("The link for your other computer gives full control, so keep it to yourself.").font(.caption).explains()
            } else {
                Button("Leave") { script.forgetProject() }
            }
        }
        .task { if project?.owner == true { attempt { links = try await SharedServer.links($0) } } }
        .alert("Turn off \(turningOff?.name ?? "")’s link?", isPresented: Binding(get: { turningOff != nil }, set: { if !$0 { turningOff = nil } }), presenting: turningOff) { link in
            Button("Turn Off", role: .destructive) { attempt { try await SharedServer.turnOff($0, link.n); links.removeAll { $0.n == link.n } } }
        } message: { Text("\($0.name) won’t be able to open this script or see new changes. A copy may stay on their computer from before.") }
        .alert("Stop sharing this script?", isPresented: $stopping) {
            Button("Stop Sharing", role: .destructive) { attempt { _ in try await script.stopSharingOnline() } }
        } message: { Text("Every link stops working, and the script is taken off the server. You keep it here.") }
    }

    @ViewBuilder private var owner: some View {
        Text("Private links").font(.headline)
        Text("Make one for each person. Whoever has a link can read and edit this script, so send it only to them.").explains()
        HStack {
            TextField("Who is it for?", text: $name).textFieldStyle(.roundedBorder).onSubmit(make)
            Button("Make Link", action: make).buttonStyle(.borderedProminent).disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        Problem(text: problem)
        let rows = VStack(spacing: 10) {
            ForEach(links) { link in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(link.name).fontWeight(.medium).lineLimit(1)
                        Text(opened(link)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(copied == link.key ? "Copied" : "Copy Link") { copy(link.key) }
                    Button("Turn Off") { turningOff = link }.accessibilityLabel("Turn off \(link.name)’s link")
                }
            }
        }
        if links.count > 5 { ScrollView { rows }.frame(height: 220) } else if !links.isEmpty { rows }
    }
}

/// The small window for joining someone else's script.
final class JoinWindow {
    private var window: NSWindow?

    func show(filled: String) {
        window?.close()
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Join a Script"
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.contentViewController = NSHostingController(rootView: JoinForm(text: PrivateLink(filled)?.text ?? Invite(filled)?.display ?? "") { [weak w] in w?.close() })
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
    }
}

struct JoinForm: View {
    @State var text: String
    var onDone: () -> Void
    @State private var name = Person.myName
    @State private var busy = false
    @State private var problem: String?

    private func join() {
        guard !busy else { return }
        if let link = PrivateLink(text) {
            busy = true
            problem = nil
            ScriptDocument.open(link) { error in
                busy = false
                if let error { problem = error.localizedDescription } else { onDone() }
            }
            return
        }
        guard let invite = Invite(text) else { return }
        Person.myName = name.trimmingCharacters(in: .whitespaces).isEmpty ? "Writer" : name
        busy = true
        problem = nil
        ScriptDocument.join(invite) { error in
            busy = false
            if let error { problem = error.localizedDescription } else { onDone() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "person.2.fill").font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Join a Script").font(.headline)
                    Text("Paste the link or invite you were sent, or type its code.").foregroundStyle(.secondary)
                }
            }
            TextField("Invite", text: $text, prompt: Text("ABCD-EFGH-JKMN")).font(.title3.monospaced()).onSubmit(join)
            // A private link already says who it is for.
            if PrivateLink(text) == nil { LabeledContent("Your name") { TextField("Your name", text: $name).labelsHidden().onSubmit(join) } }
            if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Looking for the script…").foregroundStyle(.secondary) }
                Spacer()
                Button("Join", action: join).keyboardShortcut(.defaultAction).disabled(Invite(text) == nil && PrivateLink(text) == nil || busy)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 380)
    }
}
