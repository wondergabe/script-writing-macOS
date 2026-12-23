import AppKit
import CryptoKit
import ScriptCore

/// Opens a project that is kept online. There are no accounts: the key in the link is what opens it.
struct PrivateLink: Equatable {
    var id: String
    var key: String

    init(id: String, key: String) { self.id = id; self.key = key }

    init?(_ text: String) {
        guard let m = text.firstMatch(of: #/#open\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.([A-Za-z0-9_\-]{43})(?![A-Za-z0-9_\-])/#) else { return nil }
        id = String(m.1)
        key = String(m.2)
    }

    var text: String { "\(SharedServer.site.absoluteString)/#open/\(id).\(key)" }
}

/// A shared project as this Mac last had it, with changes that haven't reached the server yet.
struct SharedProject: Codable, Sendable {
    struct Sent: Codable, Sendable { var id: UUID; var delta: Delta }
    var id: String
    var key: String
    var owner: Bool
    var name: String
    var title: String
    var page: TitlePage
    var doc: LinearDoc
    var person = 1
    var revision = 0
    var sent: Sent?
    var waiting: Delta?
    /// The title page was changed here and hasn't arrived there yet.
    var pageUnsent = false
    /// What the file held when it was last written here, to notice changes made to it by something else.
    var files: [String] = []
    var bookmark: Data?

    var link: PrivateLink { PrivateLink(id: id, key: key) }
    var script: Script { Script(titlePage: page, elements: doc.elements) }
}

/// Keeps shared projects on this Mac, apart from the script files. A file only carries the project's number,
/// so giving someone the file never gives them the project.
enum SharedStore {
    static var folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Storyline/Shared", isDirectory: true)
    }()
    private static let queue = DispatchQueue(label: "shared projects")
    private static let tagName = "com.wondergabe.storyline.shared"

    private static func file(_ id: String) -> URL { folder.appendingPathComponent(id + ".json") }

    static func put(_ project: SharedProject, now: Bool = false) {
        let work = {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard let data = try? JSONEncoder().encode(project) else { return }
            try? data.write(to: file(project.id), options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(project.id).path)
        }
        if now { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    static func get(_ id: String) -> SharedProject? {
        queue.sync { (try? Data(contentsOf: file(id))).flatMap { try? JSONDecoder().decode(SharedProject.self, from: $0) } }
    }

    static func remove(_ id: String) { queue.sync { try? FileManager.default.removeItem(at: file(id)) } }

    /// Latest first.
    static func all() -> [SharedProject] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let dated = files.filter { $0.pathExtension == "json" }.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        return dated.sorted { $0.1 > $1.1 }.compactMap { get($0.0.deletingPathExtension().lastPathComponent) }
    }

    static func fingerprint(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Marks a script file as belonging to a project, or to none.
    static func tag(_ url: URL, _ id: String?) {
        if let id { _ = Array(id.utf8).withUnsafeBytes { setxattr(url.path, tagName, $0.baseAddress, $0.count, 0, 0) } } else { removexattr(url.path, tagName, 0) }
    }

    static func tagged(_ url: URL) -> String? {
        var bytes = [UInt8](repeating: 0, count: 64)
        let n = getxattr(url.path, tagName, &bytes, bytes.count, 0, 0)
        return n > 0 ? String(bytes: bytes[0..<n], encoding: .utf8) : nil
    }
}

struct PersonLink: Codable, Identifiable, Equatable {
    var n: Int
    var name: String
    var key: String
    /// Milliseconds since 1970, or nil when it was never opened.
    var opened: Double?
    var id: Int { n }
}

/// The website's server, where shared projects are.
enum SharedServer {
    static let site: URL = {
        let set = ProcessInfo.processInfo.environment["STORYLINE_SITE"] ?? Bundle.main.object(forInfoDictionaryKey: "StorylineSite") as? String
        return set.flatMap(URL.init) ?? URL(string: "https://storyline-app.pages.dev")!
    }()

    struct Problem: LocalizedError { var errorDescription: String? }

    private static func address(_ link: PrivateLink, _ path: String) -> URL { URL(string: "\(site.absoluteString)/api/projects/\(link.id)\(path)")! }

    @discardableResult
    private static func ask(_ link: PrivateLink, _ path: String = "", _ method: String = "GET", _ body: Encodable? = nil) async throws -> Data {
        var r = URLRequest(url: address(link, path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        r.httpMethod = method
        r.setValue("Bearer \(link.key)", forHTTPHeaderField: "Authorization")
        r.setValue(site.absoluteString, forHTTPHeaderField: "Origin")
        if method != "GET" {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try body.map { try JSONEncoder().encode($0) } ?? Data("{}".utf8)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: r) } catch { throw Problem(errorDescription: "You need to be online for this. Try again when you have a connection.") }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Problem(errorDescription: (try? JSONDecoder().decode([String: String].self, from: data))?["why"] ?? "The server didn’t answer. Try again in a moment.")
        }
        return data
    }

    private struct New: Encodable { var name: String, title: String, page: [TitlePage.Field], doc: LinearDoc }

    /// Puts a script online. Whoever does is person 1, starting from the script as it was sent.
    static func share(name: String, title: String, page: TitlePage, doc: LinearDoc) async throws -> SharedProject {
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let p = SharedProject(id: UUID().uuidString.lowercased(), key: key, owner: true, name: name, title: title, page: page, doc: doc)
        do { try await ask(p.link, "", "PUT", New(name: name, title: title, page: page.fields, doc: doc)) } catch {
            // If only the answer got lost, what arrived is taken away again.
            Task { try? await unshare(p.link) }
            throw error
        }
        return p
    }
    static func unshare(_ link: PrivateLink) async throws { try await ask(link, "", "DELETE") }
    static func links(_ link: PrivateLink) async throws -> [PersonLink] { try JSONDecoder().decode([PersonLink].self, from: await ask(link, "/links")) }
    static func addLink(_ link: PrivateLink, for name: String) async throws -> PersonLink {
        try JSONDecoder().decode(PersonLink.self, from: await ask(link, "/links", "POST", ["name": name]))
    }
    static func turnOff(_ link: PrivateLink, _ n: Int) async throws { try await ask(link, "/links/\(n)", "DELETE") }

    /// A line to a project. nil when it can't be reached.
    static func connect(_ link: PrivateLink, done: @escaping (Link?) -> Void) {
        var parts = URLComponents(url: address(link, "/live"), resolvingAgainstBaseURL: false)!
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        var r = URLRequest(url: parts.url!)
        r.setValue(site.absoluteString, forHTTPHeaderField: "Origin")
        let line = ServerLink(r)
        line.start { done($0 ? line : nil) }
    }
}

/// A connection to the server, which speaks the same messages as another copy of the app does.
private final class ServerLink: Link {
    var onReceive: ((Data) -> Void)?
    var onClose: (() -> Void)?
    private let socket: RelaySocket

    init(_ request: URLRequest) { socket = RelaySocket(request, asText: true) }

    func start(_ done: @escaping (Bool) -> Void) {
        var waiting = true
        func answer(_ good: Bool) { if waiting { waiting = false; done(good) } }
        socket.onOpen = { answer(true) }
        socket.onData = { [weak self] in self?.onReceive?($0) }
        socket.onClose = { [weak self] in answer(false); self?.lost() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in if waiting { self?.socket.close(); answer(false) } }
        socket.start()
    }
    private func lost() {
        let tell = onClose
        onReceive = nil; onClose = nil
        tell?()
    }
    func send(_ data: Data) { socket.send(data) }
    func close() { onReceive = nil; onClose = nil; socket.close() }
}
