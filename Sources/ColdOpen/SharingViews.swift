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
                Label("Write Together", systemImage: "person.2").labelStyle(.titleAndIcon)
            }
        }
        .fixedSize()
        .padding(.horizontal, 4)
    }

    private struct Live: View {
        @ObservedObject var session: CoWritingSession
        var body: some View {
            HStack(spacing: 5) {
                if session.status == .reconnecting {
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

    var body: some View {
        Group {
            if let session = model.session { Active(session: session) } else {
                Text(model.notice ?? "Sharing has stopped.").foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(width: 320)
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
                if session.isHost {
                    Text("Send them this invite. They open it on their Mac and you both write in the same script.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("Write with me in Cold Open: \(session.invite.link)\nOr choose File > Join a Script and type \(session.invite.display)", forType: .string)
                        copied = true
                    } label: {
                        Label(copied ? "Invite Copied" : "Copy Invite", systemImage: copied ? "checkmark" : "doc.on.doc").frame(maxWidth: .infinity)
                    }
                    .controlSize(.large).buttonStyle(.borderedProminent)
                    HStack {
                        Text("Code").foregroundStyle(.secondary)
                        Spacer()
                        Text(session.invite.display).font(.body.monospaced()).textSelection(.enabled)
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

/// The small window for joining someone else's script.
final class JoinWindow {
    private var window: NSWindow?

    func show(filled: String) {
        window?.close()
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Join a Script"
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.contentViewController = NSHostingController(rootView: JoinForm(text: Invite(filled)?.display ?? "") { [weak w] in w?.close() })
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
        guard let invite = Invite(text), !busy else { return }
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
                    Text("Paste the invite you were sent, or type its code.").foregroundStyle(.secondary)
                }
            }
            TextField("Invite", text: $text, prompt: Text("ABCD-EFGH-JKMN")).font(.title3.monospaced()).onSubmit(join)
            LabeledContent("Your name") { TextField("Your name", text: $name).labelsHidden().onSubmit(join) }
            if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Looking for the script…").foregroundStyle(.secondary) }
                Spacer()
                Button("Join", action: join).keyboardShortcut(.defaultAction).disabled(Invite(text) == nil || busy)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 380)
    }
}
