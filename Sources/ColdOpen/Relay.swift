import CryptoKit
import Foundation

/// A link whose messages pass through somewhere that must not be able to read them.
///
/// Both ends make a key for this connection alone and mix in the invite, so the relay can't read, alter,
/// reorder or replay anything, and an invite that leaks later doesn't open old messages.
final class SealedLink: Link {
    private static let piece = 256 * 1024
    private static let largest = 64 << 20

    var onReceive: ((Data) -> Void)?
    var onClose: (() -> Void)?
    var onReady: (() -> Void)?

    private let secret: SymmetricKey
    private let isHost: Bool
    private let transmit: (Data) -> Void
    private let hangUp: () -> Void
    private let mine = Curve25519.KeyAgreement.PrivateKey()
    private var sealing: (key: SymmetricKey, count: UInt64)?
    private var opening: (key: SymmetricKey, count: UInt64)?
    private var partial = Data()
    private var closed = false

    init(_ invite: Invite, isHost: Bool, transmit: @escaping (Data) -> Void, hangUp: @escaping () -> Void) {
        secret = invite.relayKey
        self.isHost = isHost
        self.transmit = transmit
        self.hangUp = hangUp
    }

    func start() { transmit(mine.publicKey.rawRepresentation) }

    private static func nonce(_ n: UInt64) -> ChaChaPoly.Nonce {
        try! ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: n.bigEndian) { Data($0) })
    }

    func send(_ data: Data) {
        guard !closed, sealing != nil else { return }
        let packed = data.count > 2048 ? try? (data as NSData).compressed(using: .zlib) as Data : nil
        let body = packed ?? data
        var at = body.startIndex
        repeat {
            let end = min(at + Self.piece, body.endIndex)
            let flags: UInt8 = (end < body.endIndex ? 1 : 0) | (packed != nil ? 2 : 0)
            guard let box = try? ChaChaPoly.seal(Data([flags]) + body[at..<end], using: sealing!.key, nonce: Self.nonce(sealing!.count)) else { return }
            sealing!.count += 1
            transmit(box.ciphertext + box.tag)
            at = end
        } while at < body.endIndex
    }

    /// Takes what came through the relay.
    func take(_ raw: Data) {
        guard !closed else { return }
        guard let key = opening else { return greet(raw) }
        guard raw.count > 16,
              let box = try? ChaChaPoly.SealedBox(nonce: Self.nonce(key.count), ciphertext: raw.dropLast(16), tag: raw.suffix(16)),
              let plain = try? ChaChaPoly.open(box, using: key.key), let flags = plain.first,
              partial.count + plain.count <= Self.largest else { return drop() }
        opening!.count += 1
        partial += plain.dropFirst()
        guard flags & 1 == 0 else { return }
        let body = partial
        partial = Data()
        guard flags & 2 != 0 else { onReceive?(body); return }
        guard let whole = try? (body as NSData).decompressed(using: .zlib) as Data else { return drop() }
        onReceive?(whole)
    }

    private func greet(_ raw: Data) {
        guard let theirs = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw),
              let shared = try? mine.sharedSecretFromKeyAgreement(with: theirs) else { return drop() }
        let host = isHost ? mine.publicKey.rawRepresentation : raw, guest = isHost ? raw : mine.publicKey.rawRepresentation
        func key(_ way: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: secret.withUnsafeBytes { Data($0) },
                                           sharedInfo: Data(way.utf8) + host + guest, outputByteCount: 32)
        }
        let down = key("host to guest"), up = key("guest to host")
        sealing = (isHost ? down : up, 0)
        opening = (isHost ? up : down, 0)
        onReady?()
    }

    func close() {
        guard !closed else { return }
        closed = true
        hangUp()
    }

    private func drop() {
        hangUp()
        lost()
    }

    /// The connection underneath has gone.
    func lost() {
        guard !closed else { return }
        closed = true
        onClose?()
    }
}

/// A WebSocket that notices when the other end has silently gone.
final class RelaySocket: NSObject, URLSessionWebSocketDelegate {
    var onOpen: (() -> Void)?
    var onData: ((Data) -> Void)?
    var onClose: (() -> Void)?

    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private var timer: Timer?
    private var heard = Date()
    private var closed = false

    private let asText: Bool

    convenience init(_ url: URL) { self.init(URLRequest(url: url), asText: false) }

    /// `asText` sends and takes text messages, and larger ones, as the website's server does.
    init(_ request: URLRequest, asText: Bool) {
        self.asText = asText
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = asText ? 64 << 20 : 1 << 20
    }

    func start() { task.resume() }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard !closed else { return }
        heard = Date()
        let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in self?.check() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        listen()
        onOpen?()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { finish() }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) { finish() }

    private func check() {
        if Date().timeIntervalSince(heard) > 25 { return finish() }
        task.send(.string("ping")) { _ in }
    }

    private func listen() {
        task.receive { [weak self] result in
            guard let self, !self.closed else { return }
            guard case .success(let message) = result else { return self.finish() }
            self.heard = Date()
            switch message {
            case .data(let data): if !self.asText { self.onData?(data) }
            case .string(let s): if self.asText, s != "pong" { self.onData?(Data(s.utf8)) }
            @unknown default: break
            }
            self.listen()
        }
    }

    func send(_ data: Data) {
        task.send(asText ? .string(String(decoding: data, as: UTF8.self)) : .data(data)) { [weak self] error in
            if error != nil { DispatchQueue.main.async { self?.finish() } }
        }
    }

    /// Closes without telling `onClose`. Anything already sent, such as a goodbye, gets a moment to go out.
    func close() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        release()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [task, session] in
            task?.cancel(with: .normalClosure, reason: nil)
            session?.finishTasksAndInvalidate()
        }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        task.cancel()
        session.finishTasksAndInvalidate()
        let tell = onClose
        release()
        tell?()
    }

    private func release() { onOpen = nil; onData = nil; onClose = nil }
}

enum Relay {
    /// Where the relay is. Without one, only people on the same network can join.
    static var url: URL? {
        let set = ProcessInfo.processInfo.environment["COLDOPEN_RELAY"] ?? Bundle.main.object(forInfoDictionaryKey: "ColdOpenRelay") as? String
        guard let set, !set.isEmpty else { return nil }
        return URL(string: set)
    }

    fileprivate static func address(_ base: URL, _ invite: Invite, _ role: String) -> URL {
        base.appendingPathComponent("v1").appendingPathComponent(invite.room).appendingPathComponent(role)
    }

    static func join(_ invite: Invite, at base: URL, timeout: TimeInterval = 10, done: @escaping (Link?) -> Void) {
        let socket = RelaySocket(address(base, invite, "guest"))
        // The socket keeps the link alive until either is closed.
        let link = SealedLink(invite, isHost: false, transmit: { socket.send($0) }, hangUp: { socket.close() })
        var waiting = true
        func answer(_ l: Link?) {
            guard waiting else { return }
            waiting = false
            done(l)
        }
        socket.onOpen = { link.start() }
        socket.onData = { link.take($0) }
        socket.onClose = { answer(nil); link.lost() }
        link.onReady = { [weak link] in answer(link) }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            if waiting { answer(nil); socket.close() }
        }
        socket.start()
    }

    /// Tries this network first and the internet a moment later. Whichever answers first is used.
    static func joinAnywhere(_ invite: Invite, done: @escaping (Link?) -> Void) {
        var waiting = true, left = url == nil ? 1 : 2
        func answer(_ link: Link?) {
            left -= 1
            if waiting, link != nil || left == 0 { waiting = false; done(link) } else { link?.close() }
        }
        NetworkLink.join(invite, done: answer)
        guard let url else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if waiting { join(invite, at: url, done: answer) } else { left -= 1 }
        }
    }
}

/// Waits for guests at the relay, and comes back by itself after a dropout.
final class RelayHost {
    var onLink: ((Link) -> Void)?
    var onOnline: ((Bool) -> Void)?

    private let invite: Invite, base: URL
    private var socket: RelaySocket?
    private var links: [UInt32: SealedLink] = [:]
    private var failures = 0
    private var stopped = false

    init(_ invite: Invite, at base: URL) {
        self.invite = invite
        self.base = base
    }

    func start() {
        guard !stopped else { return }
        let s = RelaySocket(Relay.address(base, invite, "host"))
        s.onOpen = { [weak self] in
            self?.failures = 0
            self?.onOnline?(true)
        }
        s.onData = { [weak self, weak s] in if let s { self?.take($0, s) } }
        s.onClose = { [weak self] in self?.dropped() }
        socket = s
        s.start()
    }

    private func dropped() {
        socket = nil
        onOnline?(false)
        let gone = links.values
        links = [:]
        gone.forEach { $0.lost() }
        failures += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + min(pow(2, Double(failures - 1)), 20)) { [weak self] in self?.start() }
    }

    private func take(_ frame: Data, _ s: RelaySocket) {
        guard frame.count >= 5 else { return }
        let head = [UInt8](frame.prefix(5)), name = Data(head[0..<4])
        let id = head[0..<4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        switch head[4] {
        case 1:
            let link = SealedLink(invite, isHost: true, transmit: { [weak s] in s?.send(name + [0] + $0) },
                                  hangUp: { [weak self, weak s] in s?.send(name + [2]); self?.links[id] = nil })
            link.onReady = { [weak self, weak link] in if let link { self?.onLink?(link) } }
            links[id] = link
            link.start()
        case 0: links[id]?.take(Data(frame.dropFirst(5)))
        case 2: links.removeValue(forKey: id)?.lost()
        default: break
        }
    }

    func stop() {
        stopped = true
        socket?.close()
        socket = nil
    }

    /// Cuts the connection as a failing network would. For tests.
    func cut() { socket?.close(); dropped() }
}
