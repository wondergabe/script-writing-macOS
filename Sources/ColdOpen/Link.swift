import CryptoKit
import Foundation
import Network

/// A two-way pipe to one other copy of the app.
protocol Link: AnyObject {
    var onReceive: ((Data) -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func send(_ data: Data)
    func close()
}

/// The secret in an invite. Whoever has it can join, and everything sent is encrypted with it.
struct Invite: Equatable {
    /// Twelve letters and digits, without ones that look alike.
    let code: String
    private static let alphabet = Array("ABCDEFGHJKMNPQRSTVWXYZ23456789")

    init() {
        var rng = SystemRandomNumberGenerator()
        code = String((0..<12).map { _ in Self.alphabet.randomElement(using: &rng)! })
    }

    /// Reads a code or a whole invite link, however it was typed or pasted.
    init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "coldopen://join/", options: .caseInsensitive) {
            s = String(s[r.upperBound...].prefix { !$0.isWhitespace })
        }
        let clean = s.uppercased().filter { $0 != "-" && $0 != " " && $0 != "/" }
        guard clean.count == 12, clean.allSatisfy(Self.alphabet.contains) else { return nil }
        code = clean
    }

    var display: String {
        stride(from: 0, to: 12, by: 4).map { String(Array(code)[$0..<($0 + 4)]) }.joined(separator: "-")
    }
    var link: String { "coldopen://join/\(display)" }

    private func derive(_ purpose: String, rounds: Int) -> Data {
        var hash = Data(SHA256.hash(data: Data("coldopen \(purpose) \(code)".utf8)))
        for _ in 0..<rounds { hash = Data(SHA256.hash(data: hash)) } // makes guessing codes slow
        return hash
    }

    /// Name announced on the network. It can't be turned back into the code.
    var publicName: String { derive("name", rounds: 40_000).prefix(8).map { String(format: "%02x", $0) }.joined() }

    /// The meeting place at the relay. Not `publicName`, which anyone on the network can see.
    var room: String { derive("room", rounds: 40_000).prefix(16).map { String(format: "%02x", $0) }.joined() }
    var relayKey: SymmetricKey { SymmetricKey(data: derive("relay key", rounds: 40_000)) }

    var parameters: NWParameters {
        let tls = NWProtocolTLS.Options()
        let key = derive("key", rounds: 40_000)
        let identity = Data("coldopen".utf8)
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(options, key.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData,
                                                identity.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 3
        tcp.noDelay = true
        let p = NWParameters(tls: tls, tcp: tcp)
        p.includePeerToPeer = true
        return p
    }
}

final class NetworkLink: Link {
    static let service = "_coldopen._tcp"
    private static let largest = 64 << 20

    var onReceive: ((Data) -> Void)?
    var onClose: (() -> Void)?
    var onReady: (() -> Void)?
    private let connection: NWConnection
    private var closed = false

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.onReady?()
                self?.readNext()
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: .main)
    }

    func send(_ data: Data) {
        var length = UInt32(data.count).bigEndian
        connection.send(content: Data(bytes: &length, count: 4) + data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.finish() }
        })
    }

    private func readNext() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, _ in
            guard let self, let head, head.count == 4 else { self?.finish(); return }
            let length = head.reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length <= Self.largest else { self.finish(); return }
            self.connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] body, _, _, _ in
                guard let self, let body, body.count == length else { self?.finish(); return }
                self.onReceive?(body)
                self.readNext()
            }
        }
    }

    func close() {
        // Lets anything already queued, such as a goodbye, go out first.
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in connection.cancel() })
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [connection] in connection.cancel() }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose?()
    }

    /// Looks for the host on the local network. Gives up after a while.
    static func join(_ invite: Invite, timeout: TimeInterval = 8, done: @escaping (Link?) -> Void) {
        connect(NWConnection(to: .service(name: invite.publicName, type: service, domain: "local.", interface: nil), using: invite.parameters),
                timeout: timeout, done: done)
    }

    static func connect(_ connection: NWConnection, timeout: TimeInterval, done: @escaping (Link?) -> Void) {
        let link = NetworkLink(connection)
        var waiting = true
        func answer(_ l: Link?) {
            guard waiting else { return }
            waiting = false
            done(l)
        }
        link.onReady = { answer(link) }
        link.onClose = { answer(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            if waiting { answer(nil); link.onClose = nil; connection.cancel() }
        }
        link.start()
    }
}

/// Waits for guests on the local network.
final class Listener {
    private var listener: NWListener?
    var onLink: ((Link) -> Void)?
    var onProblem: ((String) -> Void)?
    var onPort: ((NWEndpoint.Port) -> Void)?

    func start(_ invite: Invite, announce: Bool = true) {
        do {
            let l = try NWListener(using: invite.parameters)
            if announce { l.service = .init(name: invite.publicName, type: NetworkLink.service) }
            l.newConnectionHandler = { [weak self] connection in
                let link = NetworkLink(connection)
                // Only someone with the code gets as far as "ready".
                link.onReady = { [weak self, weak link] in if let link { self?.onLink?(link) } }
                self?.pending.append(link)
                link.onClose = { [weak self, weak link] in self?.pending.removeAll { $0 === link } }
                link.start()
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                switch state {
                case .ready: if let port = l?.port { self?.onPort?(port) }
                case .failed(let error), .waiting(let error):
                    self?.onProblem?("The network isn’t letting Cold Open share right now. (\(error.localizedDescription))")
                default: break
                }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            onProblem?(error.localizedDescription)
        }
    }

    private var pending: [NetworkLink] = []
    func stop() { listener?.cancel(); listener = nil }
}
