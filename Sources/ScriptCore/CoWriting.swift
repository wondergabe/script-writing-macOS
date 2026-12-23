import Foundation

public struct SharedEdit: Codable, Sendable {
    public var author: Int
    public var id: UUID
    public var delta: Delta
    public init(author: Int, id: UUID, delta: Delta) {
        self.author = author
        self.id = id
        self.delta = delta
    }
}

/// The host's side of a shared script: puts everyone's edits in one order.
public struct EditHistory: Sendable {
    public private(set) var edits: [SharedEdit] = []
    public init() {}
    public var revision: Int { edits.count }

    public mutating func append(_ edit: SharedEdit) { edits.append(edit) }

    /// Rewrites an edit made at an older revision so that it fits the script as it is now.
    /// nil means the sender's numbers make no sense.
    public func rebase(_ delta: Delta, from revision: Int) -> Delta? {
        guard (0...edits.count).contains(revision) else { return nil }
        return edits[revision...].reduce(delta) { $0.transformed(over: $1.delta, wins: false) }
    }
}

/// A guest's side: keeps local edits flowing while earlier ones are still on their way to the host.
public struct GuestQueue: Sendable {
    public private(set) var revision: Int
    public private(set) var sent: (id: UUID, delta: Delta)?
    public private(set) var waiting: Delta?

    public init(revision: Int, sent: (id: UUID, delta: Delta)? = nil, waiting: Delta? = nil) { self.revision = revision; self.sent = sent; self.waiting = waiting }

    /// Records a local edit. Returns true when there is something new to send.
    public mutating func add(_ delta: Delta) -> Bool {
        if sent != nil {
            waiting = waiting.map { $0.followed(by: delta) } ?? delta
            return false
        }
        sent = (UUID(), delta)
        return true
    }

    /// Takes the next edit in the host's order. Returns what to do to the local script, if anything.
    public mutating func receive(_ edit: SharedEdit) -> Delta? {
        revision += 1
        if let mine = sent, mine.id == edit.id {
            sent = waiting.map { (UUID(), $0) }
            waiting = nil
            return nil
        }
        var incoming = edit.delta
        if let mine = sent {
            sent = (mine.id, mine.delta.transformed(over: incoming, wins: false))
            incoming = incoming.transformed(over: mine.delta, wins: true)
        }
        if let later = waiting {
            waiting = later.transformed(over: incoming, wins: false)
            incoming = incoming.transformed(over: later, wins: true)
        }
        return incoming
    }
}

/// Undo for a shared script: takes back your own edits and leaves everyone else's alone.
public struct SharedUndo: Sendable {
    private var undos: [Delta] = [], redos: [Delta] = []
    private var last = Date.distantPast
    public init() {}

    public var canUndo: Bool { !undos.isEmpty }
    public var canRedo: Bool { !redos.isEmpty }

    /// `inverse` takes the script back to before a local edit.
    public mutating func record(_ inverse: Delta, joins: Bool, at now: Date = Date()) {
        if joins, now.timeIntervalSince(last) < 1, let previous = undos.last {
            undos[undos.count - 1] = inverse.followed(by: previous)
        } else {
            undos.append(inverse)
            if undos.count > 500 { undos.removeFirst() }
        }
        last = joins ? now : .distantPast
        redos = []
    }

    public mutating func others(_ delta: Delta) {
        func rebase(_ stack: [Delta]) -> [Delta] {
            var over = delta
            var out: [Delta] = []
            for d in stack.reversed() {
                out.append(d.transformed(over: over, wins: false))
                over = over.transformed(over: d, wins: true)
            }
            return out.reversed().filter { !$0.isNothing }
        }
        undos = rebase(undos)
        redos = rebase(redos)
    }

    public mutating func undo(_ doc: LinearDoc) -> Delta? {
        guard let d = undos.popLast() else { return nil }
        redos.append(d.inverted(doc))
        last = .distantPast
        return d
    }

    public mutating func redo(_ doc: LinearDoc) -> Delta? {
        guard let d = redos.popLast() else { return nil }
        undos.append(d.inverted(doc))
        last = .distantPast
        return d
    }
}
