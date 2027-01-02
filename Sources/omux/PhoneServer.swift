import AppKit
import CryptoKit
import Network
import OmuxRemote

/// A phone that was let in with the code. Its key is the only thing it is known by.
struct PairedPhone: Codable, Equatable, Identifiable {
    var key: Data
    var name: String
    var added = Date()
    var seen = Date()
    var id: Data { key }
}

/// omux on the iPhone: who may come in, and the way in. Nothing listens until a code is on show or
/// a phone was let in, and then only to this Mac's own network.
@MainActor
final class PhoneServer: ObservableObject {
    static let shared = PhoneServer(file: .init(Persistence.directory.appendingPathComponent("Phone/Phones.json")), key: .keychain)

    private struct Saved: Codable {
        var phones: [PairedPhone] = []
        /// The same one every time: a phone remembers where it found this Mac.
        var port: UInt16?
        var way: Way?
    }

    /// How a phone reaches this Mac from elsewhere: through a server of one's own, when there is one.
    struct Way: Codable, Equatable {
        var own = false
        var address = ""
        var server: RemoteServer? { own ? RemoteServer(address) : nil }
    }

    /// The code on the screen, and until when it lets one phone in.
    struct Shown: Equatable { let code: PairingCode; let until: Date }

    static let codeLasts: TimeInterval = 600
    /// Who hasn't said who they are yet, at one time: from one address, and from all of them.
    private static let strangers = (each: 8, all: 48)

    @Published private(set) var phones: [PairedPhone] = []
    /// The keys of the phones that are here now.
    @Published private(set) var here: Set<Data> = []
    @Published private(set) var shown: Shown?
    /// What stands in the way, in words for the settings page.
    @Published private(set) var problem: String?
    @Published private(set) var way = Way()
    /// How the line to one's own server is; nil without one, or while there is no phone to call.
    @Published private(set) var line: PhoneRelay.State?
    /// Connects a phone that just came in to the sessions. Another one in tests.
    var welcome: (RemoteLink, PairedPhone) -> PhoneVisit? = { PhoneBridge($0, store: .shared, phone: $1, cards: .shared) }

    private let file: AuthenticatedSettingsFile
    private let key: SettingsSigningKey
    private let door = RemoteDoor()
    private var port: UInt16?
    private var listener: NWListener?
    /// Where it listens, once it does.
    private(set) var listening: UInt16?
    private struct Guest {
        let link: RemoteLink
        /// Its address in this network, or how the server names its call.
        var address: String?, call: String?
        var phone: Data?
        var visit: PhoneVisit?
        var since = Date()
    }
    private var links: [ObjectIdentifier: Guest] = [:]
    /// Who is here and hasn't said who they are.
    var waiting: Int { links.values.count { $0.phone == nil } }
    private var expiry: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private let awake = PhoneAwake()
    private var relay: PhoneRelay?
    /// False in tests: nothing outside this Mac sees them, or can call.
    var isOpen: Bool

    init(file: AuthenticatedSettingsFile, key: SettingsSigningKey, isOpen: Bool = true) {
        self.file = file
        self.key = key
        self.isOpen = isOpen
    }

    /// At launch. Without a phone that was let in, nothing happens.
    func start() {
        do {
            guard let data = try file.read() else { return }
            let saved = try JSONDecoder().decode(Saved.self, from: data)
            (phones, port, way) = (saved.phones, saved.port, saved.way ?? .init())
        } catch {
            // Changed by something else, or the key to check it with isn't there: nobody comes in.
            problem = (error as? SettingsFileError).map { if case .changed = $0 { "The list of phones was changed outside omux, so none of them can connect. Connect your phone again." } else { $0.description } }
                ?? "The list of phones can’t be read. Connect your phone again."
            return
        }
        guard !phones.isEmpty else { return }
        door.admit(Set(phones.map(\.key)))
        listen()
        followServer()
    }

    func stop() {
        hideCode()
        links.values.forEach { $0.visit?.leave(); $0.link.close() }
        links = [:]
        close()
        relay?.stop()
        relay = nil
        awake.stop()
    }

    // MARK: The code

    /// Shows a new code. The one before it stops working.
    func showCode() {
        do {
            problem = nil
            let own = try identity()
            dropStrangers()
            let secret = PairingCode.newSecret(), until = Date().addingTimeInterval(Self.codeLasts)
            door.show(secret, until: until)
            shown = .init(code: PairingCode(key: own.publicKey.rawRepresentation, secret: secret, name: Self.name, port: listening ?? port ?? 0, hosts: places, server: way.server?.address), until: until)
            listen()
            followServer()
            expiry?.cancel()
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(Self.codeLasts)) } catch { return }
                self?.hideCode()
            }
        } catch { problem = (error as? SettingsFileError)?.description ?? error.localizedDescription }
    }

    /// It is off the screen, or was used: it lets nobody in any more.
    func hideCode() {
        expiry?.cancel()
        expiry = nil
        door.hide()
        if shown != nil { shown = nil; dropStrangers() }
        if phones.isEmpty { close() }
        followServer()
    }

    /// Whoever called with the code and holds back would come in after it is gone, and a phone
    /// after it was removed. The others call again by themselves.
    private func dropStrangers() {
        for (id, guest) in links where guest.phone == nil { links[id] = nil; guest.link.close() }
        door.admit(Set(phones.map(\.key)))
    }

    func remove(_ phone: PairedPhone) {
        phones.removeAll { $0.key == phone.key }
        dropStrangers()
        for (id, entry) in links where entry.phone == phone.key {
            entry.visit?.leave()
            links[id] = nil
            // It is told, and nothing it says counts any more.
            entry.link.send(.forgotten)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [link = entry.link] in link.close() }
        }
        here.remove(phone.key)
        save()
        // It may have read the code that is on show.
        if shown != nil { showCode() }
        if phones.isEmpty, shown == nil { close() }
        followServer()
        awake.follow(!phones.isEmpty)
    }

    // MARK: From elsewhere

    /// Goes through this server from now on, or through none. The phones that are here are told.
    func go(_ way: Way) {
        self.way = way
        if !phones.isEmpty || way != .init() { save() }
        relay?.stop()
        relay = nil
        followServer()
        if shown != nil { showCode() }
    }

    /// The line to the server is only held while somebody could call. Each server gets a token of
    /// its own: with another one's it could take the calls there.
    private func followServer() {
        guard let server = way.server, !phones.isEmpty || shown != nil, let own = try? identity(), let token = try? key.derive("omux phone server 1 " + server.address) else {
            relay?.stop()
            relay = nil
            if line != nil { line = nil }
            return
        }
        guard relay == nil else { return }
        let relay = PhoneRelay(server, room: PairingCode.room(of: own.publicKey.rawRepresentation), token: token.map { String(format: "%02x", $0) }.joined())
        self.relay = relay
        relay.came = { [weak self] in self?.came($0, call: $1) }
        relay.changed = { [weak self, weak relay] in if let self, let relay, self.relay === relay { self.line = relay.state } }
        line = relay.state
        relay.start()
    }

    /// Where a phone finds this Mac, looked up once in a while.
    var ways: RemoteWays {
        if Date().timeIntervalSince(lookedUp.at) > 15 { lookedUp = (Date(), places) }
        return .init(hosts: lookedUp.hosts, port: listening ?? port ?? 0, server: way.server?.address)
    }
    private var lookedUp: (at: Date, hosts: [String]) = (.distantPast, [])
    private var places: [String] { isOpen ? Self.addresses() : ["127.0.0.1"] }

    /// This Mac's own key. It is made from the one in the Keychain, so no file holds it.
    private func identity() throws -> Noise.Key { try Noise.Key(rawRepresentation: key.derive("omux phone identity 1")) }

    private func save() {
        do { try file.write(JSONEncoder().encode(Saved(phones: phones, port: port, way: way))) } catch {
            problem = (error as? SettingsFileError)?.description ?? "The list of phones couldn’t be saved: \(error.localizedDescription)"
        }
    }

    // MARK: Listening

    /// By its name a phone finds this Mac under a new address too. macOS can forbid that one alone.
    private func listen(named: Bool = true) {
        guard listener == nil else { return }
        retry?.cancel()
        do {
            let parameters = RemoteNetwork.home()
            // Only from the network this Mac is in itself, whatever a router lets through.
            parameters.acceptLocalOnly = true
            if !isOpen { parameters.requiredInterfaceType = .loopback }
            let wanted = port.flatMap { NWEndpoint.Port(rawValue: $0) }
            let listener = try NWListener(using: parameters, on: wanted ?? .any)
            if named, isOpen, let own = try? identity() {
                listener.service = .init(name: PairingCode.home(of: own.publicKey.rawRepresentation), type: RemoteNetwork.service)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let self, let listener, self.listener === listener { self.heard(state) }
                    }
                }
            }
            let bell = PhoneBell()
            listener.newConnectionLimit = PhoneBell.flood
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                let now = ProcessInfo.processInfo.systemUptime
                let flooded = listener?.newConnectionLimit == 0
                if bell.isNew(now), !flooded { listener?.newConnectionLimit = PhoneBell.flood }
                let rings = bell.rings(for: PhoneBell.address(connection), now: now)
                if !rings { connection.cancel() }
                guard rings || flooded else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let listener, self.listener === listener else { return connection.cancel() }
                        if rings { self.came(connection) }
                        if flooded { self.pause() }
                    }
                }
            }
            self.listener = listener
            listener.start(queue: DispatchQueue(label: "omux.phone.door", qos: .userInitiated))
        } catch { failed() }
        awake.follow(!phones.isEmpty)
    }

    func heard(_ state: NWListener.State) {
        switch state {
        case .ready: listens(on: listener?.port?.rawValue)
        // It may not be found by its name. Calls come in all the same, and a phone has the address
        // from the code.
        case .waiting(.dns), .failed(.dns): close(); listen(named: false)
        case .failed: failed()
        default: break
        }
    }

    private func listens(on now: UInt16?) {
        listening = now
        problem = nil
        if let now, now != port {
            port = now
            if !phones.isEmpty { save() }
        }
        if let shown, let now, shown.code.port != now {
            var code = shown.code
            code.port = now
            self.shown = .init(code: code, until: shown.until)
        }
    }

    /// Something else has the port by now: another one, which a phone finds by itself.
    private func failed() {
        listener?.cancel()
        listener = nil
        listening = nil
        let had = port != nil
        port = nil
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(had ? 0.2 : 5))
            guard !Task.isCancelled, let self, self.shown != nil || !self.phones.isEmpty else { return }
            self.listen()
        }
    }

    /// So many called at once that the rest of them would wait for minutes, and a phone behind them.
    /// They go with the door, which opens again in a moment. Who is here already stays.
    private func pause() {
        close()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, self.shown != nil || !self.phones.isEmpty else { return }
            self.listen()
        }
    }

    private func close() {
        retry?.cancel()
        listener?.cancel()
        listener = nil
        listening = nil
    }

    private func came(_ connection: NWConnection, call: String? = nil) {
        guard let own = try? identity() else { return connection.cancel() }
        take(RemoteLink(mac: own, door: door, as: Self.introduction, over: connection, call == nil ? .bytes : .messages), address: call == nil ? PhoneBell.address(connection) : nil, call: call)
    }

    /// Someone called. Who it is turns out next.
    func take(_ link: RemoteLink, address: String? = nil, call: String? = nil) {
        // Silence keeps nobody out: who has waited longest makes room. One address takes it from
        // itself first, and nobody in this network from those who come through the server.
        let strangers = links.filter { $0.value.phone == nil && ($0.value.call == nil) == (call == nil) }.sorted { $0.value.since < $1.value.since }
        let same = strangers.filter { $0.value.address == address }
        if let first = same.count >= Self.strangers.each ? same.first : strangers.count >= Self.strangers.all ? strangers.first : nil {
            links[first.key] = nil
            first.value.link.close()
        }
        let id = ObjectIdentifier(link)
        links[id] = Guest(link: link, address: address, call: call)
        link.start { [weak self, weak link] event in
            guard let self, let link else { return }
            switch event {
            case .open(let who, let key, let new): self.opened(link, who, key, new: new)
            case .message(let kind, let data): self.links[id]?.visit?.heard(kind, data)
            case .ended: self.ended(id)
            }
        }
    }

    func opened(_ link: RemoteLink, _ who: RemoteIntroduction, _ key: Data, new withCode: Bool) {
        let id = ObjectIdentifier(link), name = Self.plain(who.name), known = phones.first { $0.key == key }
        // Dropped while it was calling, or removed: only the code makes a phone one of ours.
        guard links[id] != nil, known != nil || withCode else {
            links[id] = nil
            return link.close()
        }
        links[id]?.phone = key
        var phone = known ?? PairedPhone(key: key, name: name)
        let new = known == nil
        phone.seen = Date()
        if !name.isEmpty { phone.name = name }
        phones = new ? phones + [phone] : phones.map { $0.key == key ? phone : $0 }
        if new { save() }
        // It was used, if only by a phone that was here before.
        if withCode { hideCode() }
        if new {
            Notices.shared.post("\(phone.name) is connected", detail: "It can see and answer your sessions. Settings, Phone has the list.", isError: false)
        }
        // A phone tries every way at once and keeps the first, or is back before its last
        // connection was found to be gone. Those end by themselves: only the oldest of many goes.
        let others = links.filter { $0.value.phone == key && $0.key != id }.sorted { $0.value.since < $1.value.since }
        for (id, entry) in others.dropLast(2) { entry.visit?.leave(); entry.link.close(); links[id] = nil }
        links[id]?.since = Date()
        links[id]?.visit = welcome(link, phone)
        if let call = links[id]?.call { relay?.knows(call) }
        here.insert(key)
        awake.follow(true)
    }

    private func ended(_ id: ObjectIdentifier) {
        guard let entry = links.removeValue(forKey: id) else { return }
        entry.visit?.leave()
        guard let key = entry.phone, !links.values.contains(where: { $0.phone == key }) else { return }
        here.remove(key)
        if let at = phones.firstIndex(where: { $0.key == key }) { phones[at].seen = Date(); save() }
    }

    // MARK: This Mac

    static var name: String { Host.current().localizedName ?? "Mac" }
    static var introduction: RemoteIntroduction {
        .init(name: name, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
    }

    /// A name another device gave itself, on one line of ours.
    static func plain(_ name: String) -> String {
        let text = name.unicodeScalars.filter { ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
        return String(String(String.UnicodeScalarView(text)).trimmingCharacters(in: .whitespaces).prefix(40))
    }

    /// This Mac's addresses in the networks around it, Wi-Fi and cable first.
    static func addresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [(name: String, host: String)] = []
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING), entry.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(cString: text)
            if !host.hasPrefix("169.254.") { found.append((String(cString: entry.ifa_name), host)) }
        }
        // en0 is the Wi-Fi of a MacBook; bridges belong to virtual machines.
        return found.sorted { ($0.name.hasPrefix("en") ? 0 : 1, $0.name) < ($1.name.hasPrefix("en") ? 0 : 1, $1.name) }.map(\.host)
    }
}

/// Turns away who calls without end, before that costs anything: no phone calls this often. Used on
/// the queue of the door alone.
final class PhoneBell: @unchecked Sendable {
    private static let most = (each: 15, all: 60)
    /// Calls in a second that are too many even to be turned away one by one.
    static let flood = 400
    private var second = -Double.infinity, calls: [String: Int] = [:], all = 0

    func isNew(_ now: TimeInterval) -> Bool { now - second >= 1 }

    func rings(for address: String, now: TimeInterval) -> Bool {
        if isNew(now) { (second, calls, all) = (now, [:], 0) }
        guard all < Self.most.all, calls[address, default: 0] < Self.most.each else { return false }
        calls[address, default: 0] += 1
        all += 1
        return true
    }

    static func address(_ connection: NWConnection) -> String {
        if case .hostPort(let host, _) = connection.endpoint { "\(host)" } else { "" }
    }
}

/// What goes on with a phone while it is here.
@MainActor
protocol PhoneVisit: AnyObject {
    func heard(_ kind: RemoteLink.Kind, _ data: Data)
    func leave()
}

/// Keeps the Mac from falling asleep by itself while an agent works, or has just asked something:
/// asleep it can't be reached. Only for who has a phone connected, and only if they want it.
@MainActor
final class PhoneAwake {
    private var activity: NSObjectProtocol?
    private var timer: Timer?
    /// When the last agent was at work or began to wait.
    private var busy = Date.distantPast
    static let waits: TimeInterval = 3600

    func follow(_ on: Bool) {
        guard on else { return stop() }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        look()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        hold(false)
    }

    private func look() {
        let wanted = UserDefaults.standard.object(forKey: Prefs.phoneKeepsAwake) as? Bool ?? true
        hold(wanted && Self.needed(Store.shared.runtime.values, since: &busy))
    }

    /// At work it stays awake, and for an hour after an agent asked something or was done.
    static func needed(_ sessions: some Sequence<TabRuntime>, since busy: inout Date, now: Date = Date()) -> Bool {
        var waits = false
        for session in sessions where !session.exited {
            if session.shownState == .working { busy = now; return true }
            if session.shownState == .blocked { waits = true }
        }
        return waits && now.timeIntervalSince(busy) < Self.waits
    }

    private func hold(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "An agent works and a phone can ask for it")
        } else if !on, let held = activity {
            ProcessInfo.processInfo.endActivity(held)
            activity = nil
        }
    }
}
