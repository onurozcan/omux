import Foundation
import Network

/// Whom a Mac lets in: the phones it knows and, once, whoever has the code on its screen.
public final class RemoteDoor: @unchecked Sendable {
    private let lock = NSLock()
    private var phones: Set<Data> = []
    /// The code on the screen, and the phone that came with it.
    private var secret: (value: Data, until: Date, phone: Data?)?

    public init() {}

    public func admit(_ phones: Set<Data>) { lock.withLock { self.phones = phones } }
    public func show(_ secret: Data, until: Date) { lock.withLock { self.secret = (secret, until, nil) } }
    public func hide() { lock.withLock { secret = nil } }

    func knows(_ phone: Data) -> Bool { lock.withLock { phones.contains(phone) } }
    func secret(now: Date = Date()) -> Data? { lock.withLock { secret.flatMap { $0.until > now ? $0.value : nil } } }

    /// The code counts for the first who comes with it, and for nobody after that. That one can
    /// come again: the answer may not have reached it.
    func take(_ value: Data, for phone: Data, now: Date = Date()) -> Bool {
        lock.withLock {
            guard let secret, secret.value == value, secret.until > now, secret.phone == nil || secret.phone == phone else { return false }
            self.secret?.phone = phone
            phones.insert(phone)
            return true
        }
    }
}

/// How a phone and a Mac reach each other.
public enum RemoteNetwork {
    public static let service = "_omux._tcp"

    /// In the same network, with nothing in between.
    public static func home() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 6
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        return NWParameters(tls: nil, tcp: tcp)
    }

    /// Through a server both of them call.
    public static func server(_ url: URL, token: String? = nil) -> NWConnection {
        let parameters = url.scheme == "ws" ? NWParameters.tcp : NWParameters.tls
        let socket = NWProtocolWebSocket.Options()
        socket.autoReplyPing = true
        socket.maximumMessageSize = Noise.most + 64
        if let token { socket.setAdditionalHeaders([("Authorization", "Bearer " + token)]) }
        parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
        return NWConnection(to: .url(url), using: parameters)
    }
}

/// A server that passes on what phones and Macs say to each other, by its address. It sees who
/// calls and how much is said, and can't read any of it.
public struct RemoteServer: Equatable, Sendable {
    /// Without a slash at its end.
    public let address: String

    /// Takes what people type: "relay.example.com", or the whole of it. Without encryption of its
    /// own only for one in the same network.
    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        for (from, to) in [("https://", "wss://"), ("http://", "ws://")] where text.lowercased().hasPrefix(from) { text = to + text.dropFirst(from.count) }
        if !text.contains("://") { text = "wss://" + text }
        guard text.utf8.count <= 200, let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, scheme == "wss" || scheme == "ws" && Self.isNear(host) else { return nil }
        address = text
    }

    private static func isNear(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4 else { return host == "localhost" || host.hasSuffix(".local") }
        return parts[0] == 127 || parts[0] == 10 || parts[0] == 192 && parts[1] == 168 || parts[0] == 172 && (16...31).contains(parts[1])
    }

    /// Its name, as it is shown.
    public var name: String { URLComponents(string: address)?.host ?? address }

    /// Where a Mac waits for calls, where a phone calls it, and where the Mac takes a call.
    public func mac(_ room: String) -> URL { place(room, "mac") }
    public func phone(_ room: String) -> URL { place(room, "phone") }
    public func take(_ call: String, _ room: String) -> URL { place(room, "take/" + call) }
    private func place(_ room: String, _ rest: String) -> URL { URL(string: "\(address)/v1/\(room)/\(rest)")! }
}

/// One connection between a phone and a Mac. It makes sure of who is there, then carries messages
/// that only the two can read, whatever is between them. Everything happens on a queue of its own;
/// `event` is called on the main one.
public final class RemoteLink: @unchecked Sendable {
    public enum Kind: UInt8, Sendable { case words = 1, chat = 2 }
    public enum Refusal: UInt8, Sendable { case stranger = 1, code = 2, version = 3 }
    public enum End: Equatable, Sendable { case lost, closed, refused(Refusal) }
    public enum Event: Sendable {
        /// The other is who it should be: how it introduced itself, its key, and whether it came with the code.
        case open(RemoteIntroduction, key: Data, new: Bool)
        case message(Kind, Data)
        case ended(End)
    }
    /// A network connection carries bytes, one to a server carries messages.
    public enum Framing: Sendable { case bytes, messages }

    private enum Side { case phone(Noise.Caller, new: Bool), mac(Noise.Key, RemoteDoor) }

    static let version: UInt8 = 1
    private static let known: UInt8 = 1, new: UInt8 = 2
    /// A phone sends words; what it gets can be a whole conversation.
    private static let mostFromPhone = 2 << 20, mostFromMac = 96 << 20
    private static let hello = 4096

    private let connection: NWConnection
    private let framing: Framing
    private let queue = DispatchQueue(label: "omux.remote", qos: .userInitiated)
    private let introduction: RemoteIntroduction
    private var side: Side
    private var event: (@MainActor (Event) -> Void)?
    private var channel: Noise.Channel?
    private var key = Data()
    /// On the Mac: who called, until the first message that only the real one can write. A call
    /// alone could be one that was recorded before.
    private var caller: (who: RemoteIntroduction, new: Bool)?
    private var heard = Date()
    private var timer: DispatchSourceTimer?
    private var ended = false
    /// The parts of a message that is still coming.
    private var coming = Data()

    private let lock = NSLock()
    private var unsent = 0
    /// Something is on its way out. What changes meanwhile can wait and go as one.
    public var isBusy: Bool { lock.withLock { unsent > 0 } }

    /// From the phone. With the code's secret it introduces itself for the first time.
    public init(phone own: Noise.Key, to mac: Data, secret: Data? = nil, as introduction: RemoteIntroduction, over connection: NWConnection, _ framing: Framing = .bytes) throws {
        let new = secret != nil
        side = .phone(try Noise.Caller(own, to: mac, secret: secret.map(PairingCode.shared), prologue: Self.prologue(new ? Self.new : Self.known)), new: new)
        key = mac
        self.introduction = introduction
        self.connection = connection
        self.framing = framing
    }

    /// On the Mac, for one that called.
    public init(mac own: Noise.Key, door: RemoteDoor, as introduction: RemoteIntroduction, over connection: NWConnection, _ framing: Framing = .bytes) {
        side = .mac(own, door)
        self.introduction = introduction
        self.connection = connection
        self.framing = framing
    }

    private static func prologue(_ kind: UInt8) -> Data { Data("omux phone".utf8) + Data([version, kind]) }

    private var isPhone: Bool { if case .phone = side { true } else { false } }

    // MARK: Coming and going

    public func start(_ event: @escaping @MainActor (Event) -> Void) {
        queue.async { [self] in
            self.event = event
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: self?.arrived()
                case .failed, .cancelled: self?.end(.lost)
                // No way there now. Another address or the next try can have one.
                case .waiting: self?.end(.lost)
                default: break
                }
            }
            connection.start(queue: queue)
            // Whoever is there says who it is at once.
            queue.asyncAfter(deadline: .now() + 12) { [weak self] in if self?.channel == nil || self?.caller != nil { self?.end(.lost) } }
        }
    }

    /// At once, also when it was told no and is only kept until that has arrived.
    public func close() { queue.async { self.end(.closed); self.connection.cancel() } }

    private func end(_ why: End) {
        guard !ended else { return }
        ended = true
        timer?.cancel()
        timer = nil
        coming = Data()
        // The other end is told first. Until then the connection is one that is still here.
        if case .refused = why, !isPhone { queue.asyncAfter(deadline: .now() + 1) { self.gone(why) } } else { gone(why) }
    }

    private func gone(_ why: End) {
        connection.cancel()
        tell(.ended(why))
        event = nil
    }

    private func tell(_ what: Event) {
        guard let event else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { event(what) } }
    }

    private func arrived() {
        guard !ended else { return }
        if case .phone(var caller, let new) = side {
            var introduction = introduction
            introduction.at = Date()
            guard let call = try? caller.call(RemoteCoding.data(introduction)) else { return end(.lost) }
            side = .phone(caller, new: new)
            write(Data([Self.version, new ? Self.new : Self.known]) + call)
        }
        read()
    }

    /// Both know each other from here on.
    private func opened(_ other: Data, _ channel: Noise.Channel, new: Bool) {
        self.channel = channel
        heard = Date()
        let introduction = RemoteCoding.read(RemoteIntroduction.self, other) ?? RemoteIntroduction(name: "", version: "")
        if isPhone {
            seal(Data())
            tell(.open(introduction, key: key, new: new))
        } else { caller = (introduction, new) }
        // Neither end notices by itself that the other has left the network.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.heard) > 40 { self.end(.lost) } else { self.seal(Data()) }
        }
        timer.resume()
        self.timer = timer
    }

    // MARK: Frames

    private func take(_ frame: Data) {
        guard !ended else { return }
        if channel != nil { return message(frame) }
        switch side {
        case .phone(var caller, let new):
            guard frame.count >= 2 else { return end(.lost) }
            guard frame[frame.startIndex] == 1 else {
                return end(.refused(Refusal(rawValue: frame[frame.startIndex + 1]) ?? .version))
            }
            guard let (text, channel) = try? caller.finish(Data(frame.dropFirst())) else { return end(.lost) }
            opened(text, channel, new: new)
        case .mac(let own, let door):
            guard frame.count >= 2 else { return end(.lost) }
            guard frame[frame.startIndex] == Self.version else { return refuse(.version) }
            let kind = frame[frame.startIndex + 1], new = kind == Self.new
            guard new || kind == Self.known else { return refuse(.version) }
            let secret = new ? door.secret() : nil
            guard !new || secret != nil else { return refuse(.code) }
            var host = Noise.Host(own, secret: secret.map(PairingCode.shared), prologue: Self.prologue(kind))
            guard let (text, caller) = try? host.hear(Data(frame.dropFirst(2))) else { return new ? refuse(.code) : end(.lost) }
            if let secret { guard door.take(secret, for: caller) else { return refuse(.code) } }
            else { guard door.knows(caller) else { return refuse(.stranger) } }
            var introduction = introduction
            introduction.at = Date()
            guard let (answer, channel) = try? host.answer(RemoteCoding.data(introduction)) else { return end(.lost) }
            key = caller
            write(Data([1]) + answer)
            opened(text, channel, new: new)
        }
    }

    private func refuse(_ why: Refusal) {
        write(Data([0, why.rawValue]))
        end(.refused(why))
    }

    // MARK: Messages

    public func send(_ message: FromPhone) { send(.words, RemoteCoding.data(message)) }
    public func send(_ message: FromMac) { send(.words, RemoteCoding.data(message)) }

    public func send(_ kind: Kind, _ body: Data) {
        lock.withLock { unsent += 1 }
        queue.async { [self] in
            guard channel != nil, !ended else { return sent() }
            var body = body, packed: UInt8 = 0
            // Only what the Mac sends is packed: it opens nothing that could turn out a thousand times as long.
            if !isPhone, body.count > 900, let less = try? (body as NSData).compressed(using: .zlib) as Data, less.count < body.count { (body, packed) = (less, 1) }
            seal(Data([kind.rawValue, packed]) + body) { [weak self] in self?.sent() }
        }
    }

    private func sent() { lock.withLock { unsent -= 1 } }

    private func seal(_ whole: Data, sent: (@Sendable () -> Void)? = nil) {
        let room = Noise.most - Noise.extra - 1
        var at = 0
        repeat {
            let end = min(at + room, whole.count), more = end < whole.count
            guard let sealed = try? channel?.send.seal(Data([more ? 1 : 0]) + whole.subdata(in: at..<end)) else { sent?(); return self.end(.lost) }
            write(sealed, sent: more ? nil : sent)
            at = end
        } while at < whole.count
    }

    private func message(_ frame: Data) {
        // Changed on its way, or not in its place: nothing that follows could be trusted.
        guard let text = try? channel?.receive.open(frame), let more = text.first else { return end(.lost) }
        heard = Date()
        if let (who, new) = caller {
            caller = nil
            tell(.open(who, key: key, new: new))
        }
        guard coming.count + text.count <= (isPhone ? Self.mostFromMac : Self.mostFromPhone) else { return end(.lost) }
        coming.append(text.dropFirst())
        guard more == 0 else { return }
        let whole = coming
        coming = Data()
        // Only to say that it is still there.
        guard whole.count >= 2 else { return }
        var body = whole.dropFirst(2)
        if whole[1] == 1 {
            guard isPhone, let full = try? (Data(body) as NSData).decompressed(using: .zlib) as Data else { return end(.lost) }
            body = full[...]
        }
        guard let kind = Kind(rawValue: whole[0]) else { return }
        tell(.message(kind, Data(body)))
    }

    // MARK: The network

    private func write(_ frame: Data, sent: (@Sendable () -> Void)? = nil) {
        let done = NWConnection.SendCompletion.contentProcessed { _ in sent?() }
        switch framing {
        case .bytes:
            connection.send(content: withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) } + frame, completion: done)
        case .messages:
            let context = NWConnection.ContentContext(identifier: "omux", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
            connection.send(content: frame, contentContext: context, isComplete: true, completion: done)
        }
    }

    private func read() {
        guard !ended else { return }
        switch framing {
        case .messages:
            connection.receiveMessage { [weak self] data, _, _, error in
                guard let self, !self.ended else { return }
                guard let data, !data.isEmpty, error == nil else { return self.end(.lost) }
                self.take(data)
                self.read()
            }
        case .bytes:
            connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, error in
                guard let self, !self.ended else { return }
                guard let head, head.count == 4, error == nil else { return self.end(.lost) }
                let length = head.reduce(0) { $0 << 8 | Int($1) }
                // Before it is known who is there, only as much is read as it takes to say so.
                guard length > 0, length <= (self.channel == nil ? Self.hello : Noise.most) else { return self.end(.lost) }
                self.connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] frame, _, _, error in
                    guard let self, !self.ended else { return }
                    guard let frame, frame.count == length, error == nil else { return self.end(.lost) }
                    self.take(frame)
                    self.read()
                }
            }
        }
    }
}
