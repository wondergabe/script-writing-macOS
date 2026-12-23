import AppKit
import ScriptCore

struct Person: Codable, Equatable, Identifiable {
    var id: Int
    var name: String
    private static let colors: [NSColor] = [.systemOrange, .systemPurple, .systemGreen, .systemPink, .systemTeal, .systemIndigo]
    var color: NSColor { id == 0 ? .systemBlue : Self.colors[(id - 1) % Self.colors.count] }

    static var myName: String {
        get { UserDefaults.standard.string(forKey: "name") ?? NSFullUserName().components(separatedBy: " ").first ?? "Writer" }
        set { UserDefaults.standard.set(newValue, forKey: "name") }
    }
}

private enum Message: Codable {
    static let version = 1
    /// `resume` is the last revision a returning guest has seen.
    case hello(version: Int, name: String, id: Int?, resume: Int?, key: String?)
    case welcome(id: Int, title: String, page: TitlePage, doc: LinearDoc, revision: Int, owner: Bool?, name: String?)
    case caughtUp(edits: [SharedEdit], page: TitlePage, title: String?)
    case submit(revision: Int, id: UUID, delta: Delta)
    case edit(SharedEdit)
    case page(TitlePage)
    case caret(person: Int, at: Int)
    case people([Person])
    case refused(String)
    case goodbye
    // Only from the website's server
    case title(String)
    /// The link was turned off, or the project isn't shared any more.
    case gone(String)
    /// This copy doesn't fit any more and has to start again from the server's.
    case again
}

/// One shared script. The person who shares it is the host, and their copy sets the order of edits.
/// Everyone else holds a full copy of their own and can keep writing through a dropped connection.
final class CoWritingSession: ObservableObject {
    enum Status: Equatable { case ready, reconnecting, problem(String), ended(String) }

    /// nil for a project kept online.
    let invite: Invite!
    let isHost: Bool
    @Published private(set) var status: Status = .ready
    /// Why an online project can't be reached for now, when it's more than the connection.
    @Published private(set) var problem: String?
    @Published private(set) var people: [Person] = []
    private(set) var me: Int
    var others: [Person] { people.filter { $0.id != me } }

    /// Set by the document.
    var onEdited: (() -> Void)?
    var onTitlePage: ((TitlePage) -> Void)?
    var onEnd: (() -> Void)?
    var onTitle: ((String) -> Void)?
    /// The online project can't be opened from here any more. `onEnd` follows.
    var onGone: (() -> Void)?
    /// The online copy moved on too far to add to. This gets the script as it was here before that one is taken instead.
    var onReplaced: ((Script) -> Void)?

    private weak var text: PageTextView?
    private(set) var doc: LinearDoc
    private var page: TitlePage
    private var title: String
    private var undoStack = SharedUndo()
    private var carets: [Int: Int] = [:]
    private var flushQueued = false
    private var held: [() -> Void] = []

    // Host
    private var history = EditHistory()
    private var guests: [Int: Link] = [:]
    private var strangers: [ObjectIdentifier: Link] = [:]
    private var nextID = 1
    private var listener: Listener?
    private var relay: RelayHost?
    /// Whether people elsewhere can join. nil when there is no relay to use.
    @Published private(set) var isOnline: Bool?
    /// Keeps edits flowing while the other person writes and this app is in the background.
    private var activity: NSObjectProtocol?

    // Guest
    private var queue = GuestQueue(revision: 0)
    private var host: Link?
    private var reconnect: ((@escaping (Link?) -> Void) -> Void)?
    /// The key of an online project.
    private var key: String?
    private var pageUnsent = false
    private var tries = 0
    var isOnlineProject: Bool { key != nil }

    var isOver: Bool { if case .ended = status { return true } else { return false } }

    // MARK: Starting

    /// Shares a script.
    init(hosting text: PageTextView, page: TitlePage, title: String, invite: Invite = Invite()) {
        self.invite = invite
        self.page = page
        self.title = title
        isHost = true
        me = 0
        doc = LinearDoc(text.currentElements())
        people = [Person(id: 0, name: Person.myName)]
        attach(text)
    }

    func listen() {
        guard let invite else { return }
        let l = Listener()
        l.onLink = { [weak self] in self?.accept($0) }
        l.onProblem = { [weak self] in self?.status = .problem($0) }
        l.onPort = { [weak self] _ in if case .problem = self?.status { self?.status = .ready } }
        l.start(invite)
        listener = l
        guard let url = Relay.url else { return }
        let r = RelayHost(invite, at: url)
        isOnline = false
        r.onLink = { [weak self] in self?.accept($0) }
        r.onOnline = { [weak self] in self?.isOnline = $0 }
        r.start()
        relay = r
    }

    /// What a guest gets on arrival, before there is a window to show it in.
    struct Arrival {
        fileprivate var link: Link, id: Int, revision: Int
        var title: String, page: TitlePage, doc: LinearDoc, owner: Bool, name: String
        /// What came before the script was open.
        fileprivate var early = Early()
        func project(_ link: PrivateLink) -> SharedProject {
            SharedProject(id: link.id, key: link.key, owner: owner, name: name, title: title, page: page, doc: doc, person: id, revision: revision)
        }
    }

    fileprivate final class Early { var messages: [Data] = [] }

    /// Introduces this copy to the host and waits for the script.
    static func arrive(on link: Link, key: String? = nil, done: @escaping (Result<Arrival, JoinError>) -> Void) {
        var waiting = true
        func answer(_ r: Result<Arrival, JoinError>) { if waiting { waiting = false; done(r) } }
        link.onClose = { answer(.failure(.notFound)) }
        link.onReceive = { [weak link] data in
            guard let link, let message = try? JSONDecoder().decode(Message.self, from: data) else { return }
            switch message {
            case .welcome(let id, let title, let page, let doc, let revision, let owner, let name):
                guard doc.isSound else { answer(.failure(.notFound)); return }
                let arrival = Arrival(link: link, id: id, revision: revision, title: title, page: page, doc: doc, owner: owner ?? false, name: name ?? Person.myName)
                link.onReceive = { [early = arrival.early] in early.messages.append($0) }
                answer(.success(arrival))
            case .refused(let why), .gone(let why): answer(.failure(.refused(why)))
            default: break
            }
        }
        send(.hello(version: Message.version, name: Person.myName, id: nil, resume: nil, key: key), on: link)
    }

    enum JoinError: LocalizedError {
        case notFound, refused(String)
        var errorDescription: String? {
            switch self {
            case .notFound: return "Couldn’t find that script. Check the code, that your co-writer is still sharing, and that you’re both online."
            case .refused(let why): return why
            }
        }
    }

    init(joining arrival: Arrival, text: PageTextView, invite: Invite?, key: String? = nil, reconnect: @escaping (@escaping (Link?) -> Void) -> Void) {
        self.invite = invite
        self.reconnect = reconnect
        self.key = key
        isHost = false
        me = arrival.id
        doc = arrival.doc
        page = arrival.page
        title = arrival.title
        queue = GuestQueue(revision: arrival.revision)
        text.load(arrival.doc.elements)
        if key == nil { doc = LinearDoc(text.currentElements()) }
        attach(text)
        connect(arrival.link)
        let early = arrival.early.messages, link = arrival.link
        early.forEach { link.onReceive?($0) }
    }

    /// Carries on with an online project from what was kept of it. `text` already shows it.
    init(continuing project: SharedProject, text: PageTextView) {
        invite = nil
        key = project.key
        isHost = false
        me = project.person
        doc = project.doc
        page = project.page
        title = project.title
        queue = GuestQueue(revision: project.revision, sent: project.sent.map { ($0.id, $0.delta) }, waiting: project.waiting)
        pageUnsent = project.pageUnsent
        let link = project.link
        reconnect = { SharedServer.connect(link, done: $0) }
        people = [Person(id: me, name: project.name)]
        status = .reconnecting
        attach(text)
        tryAgain(0)
    }

    /// Puts what has to be kept into `project`. Only right just after `flush`.
    func fill(_ project: inout SharedProject) {
        project.person = me
        project.doc = doc
        project.page = page
        project.title = title
        project.revision = queue.revision
        project.sent = queue.sent.map { .init(id: $0.id, delta: $0.delta) }
        project.waiting = queue.waiting
        project.pageUnsent = pageUnsent
    }

    private func attach(_ text: PageTextView) {
        self.text = text
        text.session = self
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Writing together")
    }

    // MARK: Sending

    private static func send(_ message: Message, on link: Link) {
        if let data = try? JSONEncoder().encode(message) { link.send(data) }
    }

    private func broadcast(_ message: Message, except: Int? = nil) {
        for (id, link) in guests where id != except { Self.send(message, on: link) }
    }

    /// Called whenever the text may have changed. Several changes in one keystroke go out as one edit.
    func textChanged() {
        guard !flushQueued, !isOver else { return }
        flushQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.flushQueued = false
            self.flush()
            self.sendCaret()
        }
    }

    func flush() {
        guard !isOver, let text, !text.hasMarkedText() else { return }
        let new = LinearDoc(text.currentElements())
        let delta = Delta.between(doc, new)
        guard !delta.isNothing else { return releaseHeld() }
        let small = delta.steps.allSatisfy { step in
            switch step {
            case .keep(_, nil, nil): return true
            case .text, .drop: return step.length < 3
            default: return false
            }
        }
        undoStack.record(delta.inverted(doc), joins: small)
        doc = new
        commit(delta)
        releaseHeld()
    }

    private func commit(_ delta: Delta) {
        moveCarets(delta, author: me)
        if isHost {
            publish(SharedEdit(author: 0, id: UUID(), delta: delta))
        } else if queue.add(delta) {
            submit()
        }
        onEdited?()
    }

    private func publish(_ edit: SharedEdit) {
        history.append(edit)
        broadcast(.edit(edit))
    }

    private func submit() {
        guard let host, status == .ready, let sent = queue.sent else { return }
        Self.send(.submit(revision: queue.revision, id: sent.id, delta: sent.delta), on: host)
    }

    private var lastCaret = -1
    func sendCaret() {
        guard !isOver, let at = text?.selectedRange().location, at != lastCaret else { return }
        lastCaret = at
        let message = Message.caret(person: me, at: at)
        if isHost { broadcast(message) } else if let host { Self.send(message, on: host) }
    }

    func changeTitlePage(_ new: TitlePage) {
        guard new != page, !isOver else { return }
        page = new
        pageUnsent = isOnlineProject
        if isHost { broadcast(.page(new)) } else if let host { Self.send(.page(new), on: host) }
    }

    // MARK: Receiving

    /// Waits while an accent or other character is being composed, since the text can't change under it.
    private func whenSettled(_ work: @escaping () -> Void) {
        flush()
        if text?.hasMarkedText() == true || !held.isEmpty { held.append(work) } else { work() }
    }

    private func releaseHeld() {
        while !held.isEmpty { held.removeFirst()() }
    }

    private func applyOthers(_ delta: Delta, author: Int) {
        doc = delta.applied(to: doc)
        text?.apply(delta, result: doc)
        undoStack.others(delta)
        moveCarets(delta, author: author)
        onEdited?()
    }

    private func moveCarets(_ delta: Delta, author: Int) {
        for (id, at) in carets { carets[id] = delta.map(at) }
        if author != me, let end = delta.end { carets[author] = end }
        showCarets()
    }

    func showCarets() {
        text?.showCarets(others.compactMap { p in carets[p.id].map { (p, min($0, doc.count - 1)) } })
    }

    private func setCaret(_ person: Int, _ at: Int) {
        guard person != me, at >= 0 else { return }
        carets[person] = min(at, doc.count - 1)
        showCarets()
    }

    // MARK: Hosting

    func accept(_ link: Link) {
        let key = ObjectIdentifier(link)
        strangers[key] = link
        link.onClose = { [weak self] in self?.strangers[key] = nil }
        link.onReceive = { [weak self, weak link] data in
            guard let self, let link, self.strangers[key] != nil else { return }
            guard case .hello(let version, let name, let id, let resume, _)? = try? JSONDecoder().decode(Message.self, from: data) else {
                link.close()
                return
            }
            self.strangers[key] = nil
            guard version == Message.version else {
                Self.send(.refused("You and your co-writer have different versions of Storyline. Update both and try again."), on: link)
                link.close()
                return
            }
            self.whenSettled { self.admit(link, name: name, id: id, resume: resume) }
        }
    }

    private func admit(_ link: Link, name: String, id: Int?, resume: Int?) {
        let person: Int
        if let id, let resume, id > 0, id < nextID, (0...history.revision).contains(resume) {
            person = id
            guests[id]?.onClose = nil
            guests[id]?.close()
            Self.send(.caughtUp(edits: Array(history.edits[resume...]), page: page, title: nil), on: link)
        } else {
            person = nextID
            nextID += 1
            Self.send(.welcome(id: person, title: title, page: page, doc: doc, revision: history.revision, owner: nil, name: nil), on: link)
        }
        guests[person] = link
        people.removeAll { $0.id == person }
        people.append(Person(id: person, name: String(name.prefix(40))))
        link.onReceive = { [weak self] data in self?.hear(data, from: person) }
        link.onClose = { [weak self, weak link] in
            guard let self, self.guests[person] === link else { return }
            self.drop(person)
        }
        broadcast(.people(people))
        for (id, at) in carets { Self.send(.caret(person: id, at: at), on: link) }
        if let at = text?.selectedRange().location { Self.send(.caret(person: 0, at: at), on: link) }
    }

    private func drop(_ person: Int) {
        guests[person] = nil
        carets[person] = nil
        people.removeAll { $0.id == person }
        broadcast(.people(people))
        showCarets()
    }

    private func hear(_ data: Data, from person: Int) {
        guard let message = try? JSONDecoder().decode(Message.self, from: data) else { return }
        whenSettled { [weak self] in
            guard let self, !self.isOver else { return }
            switch message {
            case .submit(let revision, let id, let delta):
                if self.history.edits.contains(where: { $0.id == id }) { return } // already have it from before a dropout
                guard let fitted = self.history.rebase(delta, from: revision), fitted.fits(self.doc) else {
                    self.guests[person]?.close() // out of step; a fresh start is safer than a guess
                    self.drop(person)
                    return
                }
                self.applyOthers(fitted, author: person)
                self.publish(SharedEdit(author: person, id: id, delta: fitted))
            case .caret(_, let at):
                self.setCaret(person, at)
                self.broadcast(.caret(person: person, at: at), except: person)
            case .page(let new):
                self.page = new
                self.onTitlePage?(new)
                self.broadcast(.page(new), except: person)
            case .goodbye:
                self.guests[person]?.close()
                self.drop(person)
            default: break
            }
        }
    }

    // MARK: Being a guest

    private func connect(_ link: Link) {
        host = link
        link.onReceive = { [weak self] data in
            guard let message = try? JSONDecoder().decode(Message.self, from: data) else { return }
            self?.whenSettled { self?.hearHost(message) }
        }
        link.onClose = { [weak self, weak link] in
            guard let self, self.host === link, !self.isOver else { return }
            self.host = nil
            self.status = .reconnecting
            self.people.removeAll { $0.id != self.me }
            self.carets = [:]
            self.showCarets()
            self.lineLost()
        }
    }

    /// Tries for an online project never stop, but get further apart until one works.
    private func lineLost() {
        guard isOnlineProject else { return tryAgain(0) }
        tries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + min(0.6 * pow(1.6, Double(tries)), 30)) { [weak self] in self?.tryAgain(0) }
    }

    private func tryAgain(_ attempt: Int) {
        guard !isOver, host == nil else { return }
        guard attempt < 40 else { end("Lost touch with your co-writer. You have a full copy of the script, and it’s yours to keep writing."); return }
        reconnect? { [weak self] link in
            guard let self, !self.isOver, self.host == nil else { link?.close(); return }
            guard let link else {
                if self.isOnlineProject { return self.lineLost() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.tryAgain(attempt + 1) }
                return
            }
            self.connect(link)
            Self.send(.hello(version: Message.version, name: Person.myName, id: self.me, resume: self.queue.revision, key: self.key), on: link)
        }
    }

    private func hearHost(_ message: Message) {
        guard !isOver else { return }
        switch message {
        case .edit(let edit): take(edit)
        case .caughtUp(let edits, let page, let title):
            for edit in edits where host != nil { take(edit) }
            guard !isOver, host != nil else { return }
            hearPage(page)
            if let title { self.title = title; onTitle?(title) }
            ready()
        case .welcome(let id, let title, let page, let doc, let revision, _, _) where isOnlineProject:
            guard doc.isSound else { return }
            startOver(id, title, page, doc, revision)
        case .title(let new): title = new; onTitle?(new)
        case .gone(let why): onGone?(); end(why)
        case .again: startAgain()
        case .refused(let why) where isOnlineProject: problem = why
        case .welcome: end("Your co-writer started sharing again. Join with the new invite to carry on together.")
        case .page(let new): hearPage(new)
        case .caret(let person, let at): setCaret(person, at)
        case .people(let list):
            people = list
            carets = carets.filter { id, _ in list.contains { $0.id == id } }
            showCarets()
        case .refused(let why): end(why)
        case .goodbye: end("Your co-writer stopped sharing. You have a full copy of the script.")
        default: break
        }
    }

    private func hearPage(_ new: TitlePage) {
        // One changed here is on its way and comes after this one, so it stays. The server sends it back once it has it.
        if pageUnsent { if new == page { pageUnsent = false } } else if new != page { page = new; onTitlePage?(new) }
    }

    private func ready() {
        tries = 0
        problem = nil
        status = .ready
        if pageUnsent, let host { Self.send(.page(page), on: host) }
        submit()
        lastCaret = -1
        sendCaret()
    }

    /// Asks for the server's copy, since this one no longer fits.
    private func startAgain() {
        queue = GuestQueue(revision: -1, sent: queue.sent, waiting: queue.waiting)
        let old = host, lost = host?.onClose
        lost?()
        old?.close()
    }

    /// Takes the server's script in place of this one.
    private func startOver(_ id: Int, _ title: String, _ new: TitlePage, _ doc: LinearDoc, _ revision: Int) {
        if queue.sent != nil, let text { onReplaced?(Script(titlePage: page, elements: text.currentElements())) }
        me = id
        queue = GuestQueue(revision: revision)
        undoStack = SharedUndo()
        self.doc = doc
        if let text {
            let at = min(text.selectedRange().location, doc.count - 1)
            text.load(doc.elements)
            text.setSelectedRange(NSRange(location: at, length: 0))
        }
        hearPage(new)
        self.title = title
        onTitle?(title)
        ready()
        onEdited?()
    }

    private func take(_ edit: SharedEdit) {
        let mine = queue.sent?.id == edit.id
        if let delta = queue.receive(edit) {
            if isOnlineProject, !delta.fits(doc) { return startAgain() }
            guard delta.fits(doc) else { end("The two copies got out of step, so sharing stopped. Join again to carry on together."); return }
            applyOthers(delta, author: edit.author)
        } else if mine {
            submit()
        }
    }

    // MARK: Undo

    var canUndo: Bool { undoStack.canUndo }
    var canRedo: Bool { undoStack.canRedo }

    func undo() { flush(); perform(undoStack.undo(doc)) }
    func redo() { flush(); perform(undoStack.redo(doc)) }

    private func perform(_ delta: Delta?) {
        guard let delta, let text, !text.hasMarkedText() else { return }
        doc = delta.applied(to: doc)
        text.apply(delta, result: doc)
        if let end = delta.end { text.setSelectedRange(NSRange(location: end, length: 0)); text.scrollRangeToVisible(text.selectedRange()) }
        commit(delta)
    }

    // MARK: Ending

    func stop() {
        guard !isOver else { return }
        flush()
        broadcast(.goodbye)
        if let host { Self.send(.goodbye, on: host) }
        end("Sharing has stopped.")
    }

    private func end(_ why: String) {
        guard !isOver else { return }
        status = .ended(why)
        listener?.stop()
        listener = nil
        relay?.stop()
        relay = nil
        isOnline = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        guests.values.forEach { $0.onClose = nil; $0.close() }
        guests = [:]
        host?.onClose = nil
        host?.close()
        host = nil
        people = people.filter { $0.id == me }
        carets = [:]
        text?.showCarets([])
        text?.session = nil
        onEnd?()
    }
}
