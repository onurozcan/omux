import Foundation
import Network
import Observation
import OmuxRemote
import SwiftUI
import UIKit

/// The Mac this phone belongs to, and how to find it.
struct Pairing: Codable, Equatable {
    /// This phone's own key. It never leaves the phone.
    var own: Data
    /// The Mac's, from its code.
    var mac: Data
    var name: String
    var ways: RemoteWays

    /// Kept in the Keychain of this phone alone: not in a backup, and not readable while it is locked.
    private static let place: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "net.pf1.omux.ios", kSecAttrAccount as String: "pairing"]

    static func saved() -> Pairing? {
        var found: CFTypeRef?
        let ask = place.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: data)
    }

    @discardableResult func save() -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        let values: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let changed = SecItemUpdate(Self.place as CFDictionary, values as CFDictionary)
        return changed == errSecSuccess || changed == errSecItemNotFound && SecItemAdd(Self.place.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    static func forget() { SecItemDelete(place as CFDictionary) }

    /// Whether this phone can keep a key at all. Found out before a code is used up.
    static var canBeKept: Bool {
        let trial = place.merging([kSecAttrAccount as String: "trial"]) { $1 }
        SecItemDelete(trial as CFDictionary)
        defer { SecItemDelete(trial as CFDictionary) }
        return SecItemAdd(trial.merging([kSecValueData as String: Data([1]), kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}

/// Words for an agent that weren't sent yet. They stay on this phone: not in a backup, and not
/// readable while it is locked.
enum Unsent {
    private static let file = URL.applicationSupportDirectory.appending(path: "starting.txt")

    static func read() -> String {
        // Where it was before.
        UserDefaults.standard.removeObject(forKey: "starting")
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    static func keep(_ text: String) {
        guard !text.isEmpty else { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        guard (try? Data(text.utf8).write(to: file, options: [.atomic, .completeFileProtection])) != nil else { return }
        var place = file, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
    }
}

/// Calls a Mac every way there is at once, and keeps the first that gets through.
@MainActor
final class Call {
    enum Word { case open(RemoteIntroduction), message(RemoteLink.Kind, Data), ended(RemoteLink.End) }

    private(set) var link: RemoteLink?
    private var tries: [ObjectIdentifier: RemoteLink] = [:]
    /// The one through a server, a moment later: at home the short way is better.
    private var later: (() -> Void)?
    private var why = RemoteLink.End.lost
    private var over = false
    private let say: (Word) -> Void

    init(_ pairing: Pairing, secret: Data? = nil, say: @escaping (Word) -> Void) {
        self.say = say
        guard let own = try? Noise.Key(rawRepresentation: pairing.own) else { end(.lost); return }
        let me = RemoteIntroduction(name: UIDevice.current.name, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
        func add(_ connection: NWConnection, _ framing: RemoteLink.Framing = .bytes) {
            guard let link = try? RemoteLink(phone: own, to: pairing.mac, secret: secret, as: me, over: connection, framing) else { return }
            tries[ObjectIdentifier(link)] = link
            link.start { [weak self, weak link] event in if let self, let link { self.heard(link, event) } }
        }
        if let port = NWEndpoint.Port(rawValue: pairing.ways.port), pairing.ways.port != 0 {
            pairing.ways.hosts.forEach { add(NWConnection(host: .init($0), port: port, using: RemoteNetwork.home())) }
        }
        // It may have another address by now. Its name stays.
        add(NWConnection(to: .service(name: PairingCode.home(of: pairing.mac), type: RemoteNetwork.service, domain: "local.", interface: nil), using: RemoteNetwork.home()))
        if let server = pairing.ways.server.flatMap(RemoteServer.init) {
            later = { add(RemoteNetwork.server(server.phone(PairingCode.room(of: pairing.mac))), .messages) }
            Task { [weak self] in try? await Task.sleep(for: .milliseconds(500)); self?.goFurther() }
        }
    }

    private func goFurther() {
        guard !over, link == nil, let later else { return }
        self.later = nil
        later()
    }

    private func heard(_ one: RemoteLink, _ event: RemoteLink.Event) {
        switch event {
        case .open(let who, _, _):
            guard link == nil, !over else { return one.close() }
            link = one
            later = nil
            tries.values.filter { $0 !== one }.forEach { $0.close() }
            tries = [:]
            say(.open(who))
        case .message(let kind, let data): if one === link { say(.message(kind, data)) }
        case .ended(let reason):
            if one === link { return end(reason) }
            tries[ObjectIdentifier(one)] = nil
            guard link == nil else { return }
            // That the Mac said no tells more than that another way led nowhere.
            if case .refused = reason { why = reason }
            if tries.isEmpty { later == nil ? end(why) : goFurther() }
        }
    }

    private func end(_ why: RemoteLink.End) {
        guard !over else { return }
        over = true
        Task { [say] in say(.ended(why)) }
    }

    /// Without another word.
    func hangUp() {
        over = true
        later = nil
        link?.close()
        tries.values.forEach { $0.close() }
        tries = [:]
    }
}

/// omux on the Mac as this phone has it: the line to it, what it last said, and what is asked of it.
@MainActor @Observable
final class Remote {
    enum Line: Equatable {
        /// Looked for, and not missed yet.
        case looking
        case here
        /// It can't be reached, and why.
        case away(String)
    }

    private(set) var pairing: Pairing?
    /// Why there is no Mac any more, when it wasn't parted with here.
    private(set) var removed: String?
    /// What the Mac last said there is. It stays while the Mac can't be reached.
    private(set) var home: RemoteHome?
    /// How often that changed since it was first there. What is on the screen moves by it.
    private(set) var news = 0
    private(set) var line = Line.looking
    /// The session whose chat is open.
    private(set) var looking: UUID?
    /// What was written and not sent, by session.
    var drafts: [UUID: String] = [:]
    /// What was begun for a new session, also when the app was closed since.
    var starting = Unsent.read() { didSet { if starting != oldValue { Unsent.keep(starting) } } }
    /// What was begun on a card and not sent, by card. It is there on Home and in the session, and
    /// after the line was gone for a while.
    var begun: [String: Begun] = [:]
    struct Begun: Equatable { var writing = false, words = "", replies: [String: RemoteReply] = [:], at = 0 }
    /// The session to open, after it was started.
    var path: [UUID] = []
    let page = ChatPage()
    /// For reading a plan, next to the chat.
    let reader = ChatPage()

    @ObservationIgnored private var call: Call?
    /// The Mac's, by which it goes when a request is too old to be done.
    @ObservationIgnored private var clock = MacClock(Date())
    @ObservationIgnored private var active = false
    @ObservationIgnored private var tries = 0
    @ObservationIgnored private var again: Task<Void, Never>?
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var number = 0
    @ObservationIgnored private var waiting: [Int: (RemoteAnswer) -> Void] = [:]
    @ObservationIgnored private let paths = NWPathMonitor()

    struct RemoteAnswer { var problem: String?; var session: UUID? }

    var isHere: Bool { line == .here }
    var mac: String { home?.mac ?? pairing?.name ?? "your Mac" }

    init() {
        pairing = Pairing.saved()
        var known: NWPath?
        paths.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated {
                defer { known = path }
                guard let self, let known, known != path, path.status == .satisfied, self.active, self.call?.link == nil else { return }
                self.dialAtOnce()
            }
        }
        paths.start(queue: .main)
        page.lost = { [weak self] in self?.lookAgain() }
    }

    func session(_ id: UUID) -> RemoteSession? { home?.sessions.first { $0.id == id } }
    func project(_ id: UUID) -> RemoteProject? { home?.projects.first { $0.id == id } }

    // MARK: The line

    func phase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            resting?.cancel()
            resting = nil
            active = true
            if call?.link == nil { dialAtOnce() }
            if pairing != nil { warm(after: 60) }
        case .background:
            active = false
            // Away for a moment only, the line is still there. The Mac is told when it isn't.
            let task = UIApplication.shared.beginBackgroundTask()
            resting = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                if let self, !Task.isCancelled, !self.active { self.hangUp(); self.line = .looking }
                try? await Task.sleep(for: .milliseconds(200))
                UIApplication.shared.endBackgroundTask(task)
            }
        default: break
        }
    }

    private func dialAtOnce() {
        tries = 0
        dial()
    }

    private func dial() {
        again?.cancel()
        call?.hangUp()
        call = nil
        guard active, let pairing else { return }
        if tries == 0 { line = .looking }
        call = Call(pairing) { [weak self] word in self?.heard(word) }
    }

    private func hangUp() {
        again?.cancel()
        call?.hangUp()
        call = nil
        giveUpWaiting()
    }

    private func heard(_ word: Call.Word) {
        switch word {
        case .open(let who): opened(who)
        case .message(.words, let data):
            guard let message = RemoteCoding.read(FromMac.self, data) else { return }
            switch message {
            case .home(let new): take(new)
            case let .done(number, problem, session): waiting.removeValue(forKey: number)?(.init(problem: problem, session: session))
            case .gone(let id): if looking == id { path.removeAll { $0 == id } }
            case .forgotten:
                let name = mac
                forget()
                removed = "This phone was removed on \(name)."
            }
        case .message(.chat, let data):
            guard let (session, payload) = RemoteCoding.chat(data), session == looking else { return }
            page.draw(session, payload)
        case .ended(let why):
            let had = call?.link != nil
            call = nil
            giveUpWaiting()
            // A line that was there and broke is looked for again before anyone is told.
            line = had ? .looking : .away(words(why))
            let wait = had ? 0.2 : min(12, pow(2, Double(tries)) * 0.8)
            tries += 1
            again = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                self?.dial()
            }
        }
    }

    private func opened(_ who: RemoteIntroduction) {
        clock = MacClock(who.at)
        tries = 0
        line = .here
        if !who.name.isEmpty, pairing?.name != who.name { pairing?.name = who.name; pairing?.save() }
        // What is on the screen stays there, and what is new comes to it.
        if let looking { page.has(looking) { [weak self] in self?.ask(looking, has: $0) } }
    }

    private func take(_ new: RemoteHome) {
        if let ways = new.ways, ways != pairing?.ways { pairing?.ways = ways; pairing?.save() }
        if home != nil { news += 1 } else { warm(after: 300) }
        // Never in `withAnimation`: SwiftUI then draws what the change before this one left to draw, in
        // the middle of this one and with the old value, and doesn't hear of the new one any more.
        home = new
        path.removeAll { id in !new.sessions.contains { $0.id == id } }
        if !begun.isEmpty {
            let asked = Set(new.sessions.compactMap(\.card?.id))
            for id in begun.keys where !asked.contains(id) { begun[id] = nil }
        }
    }

    /// The page that chats are drawn on takes a second or more to load. It does that while the Mac is
    /// looked for, once the app is on the screen, and is there before a chat is opened.
    private func warm(after wait: Int) { Task { try? await Task.sleep(for: .milliseconds(wait)); page.warm() } }

    private func words(_ why: RemoteLink.End) -> String {
        switch why {
        case .refused(.stranger), .refused(.code): "\(mac) doesn’t know this phone any more. Connect it again in Settings."
        case .refused(.version): "omux on \(mac) is of another version. Update omux there and here."
        case .lost, .closed: pairing?.ways.server == nil
            ? "\(mac) can’t be reached. omux has to be open on it, and this iPhone in the same network."
            : "\(mac) can’t be reached. omux has to be open on it, and the Mac awake."
        }
    }

    // MARK: Asking

    /// Has the Mac do something, and waits for what came of it.
    @discardableResult func ask(_ request: RemoteRequest) async -> RemoteAnswer {
        guard isHere, let link = call?.link else { return .init(problem: "There is no connection to \(mac).") }
        number += 1
        let mine = number
        return await withCheckedContinuation { done in
            waiting[mine] = { done.resume(returning: $0) }
            link.send(.ask(mine, request, at: clock.now()))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(request.patience))
                guard let self, let late = self.waiting.removeValue(forKey: mine) else { return }
                late(.init(problem: "\(self.mac) didn’t answer in time."))
                // Nobody is at the other end of this line any more.
                if self.call?.link === link { link.close() }
            }
        }
    }

    private func giveUpWaiting() {
        let left = waiting.values
        waiting = [:]
        left.forEach { $0(.init(problem: "The connection was lost before \(mac) answered.")) }
    }

    /// The chat of this session from now on, or of none.
    func look(_ id: UUID?) {
        guard id != looking else { return }
        looking = id
        page.forget()
        guard let id else { if isHere { call?.link?.send(.look(nil)) }; return }
        page.reopen(id) { [weak self] in self?.ask(id, has: $0) }
    }

    private func ask(_ id: UUID, has: RemoteStamp?) {
        if looking == id, isHere { call?.link?.send(.look(id, has: has)) }
    }

    /// The page lost what it showed: everything once more.
    private func lookAgain() {
        guard let looking, isHere else { return }
        call?.link?.send(.look(nil))
        call?.link?.send(.look(looking))
    }

    // MARK: Pairing

    /// Lets this phone in with a Mac's code. Gives what went wrong.
    func pair(_ code: PairingCode) async -> String? {
        guard code.key != pairing?.mac || !isHere else { return nil }
        guard Pairing.canBeKept else { return "This phone can’t keep the key it needs for that." }
        let new = Pairing(own: Noise.Key().rawRepresentation, mac: code.key, name: code.name, ways: .init(hosts: code.hosts, port: code.port, server: code.server))
        let end = Date().addingTimeInterval(40)
        var why = RemoteLink.End.lost
        // The first tries fail while iOS asks whether omux may use the network.
        while Date() < end, !Task.isCancelled {
            var call: Call?
            let word: Call.Word = await withCheckedContinuation { done in
                var answered = false
                call = Call(new, secret: code.secret) { [weak self] word in
                    if answered { self?.heard(word) } else { answered = true; done.resume(returning: word) }
                }
            }
            switch word {
            case .open(let who):
                hangUp()
                self.call = call
                home = nil
                path = []
                looking = nil
                pairing = new
                removed = nil
                guard new.save() else { forget(); return "This phone can’t keep the key it needs for that." }
                active = true
                opened(who)
                return nil
            case .ended(let reason): why = reason
            case .message: break
            }
            if case .refused = why { break }
            try? await Task.sleep(for: .seconds(1))
        }
        return switch why {
        case .refused(.version): "omux on \(code.name) is of another version. Update omux there and here."
        case .refused: "This code was used already, or has run out. Show a new one on your Mac."
        default: "\(code.name) can’t be reached. Is this iPhone in the same network, and may omux use it? iOS keeps that in Settings, Apps, omux, Local Network."
        }
    }

    /// This phone no longer belongs to the Mac, and the Mac is told.
    func leave() async {
        if isHere { await ask(.leave) }
        forget()
    }

    private func forget() {
        hangUp()
        Pairing.forget()
        pairing = nil
        home = nil
        path = []
        drafts = [:]
        begun = [:]
        starting = ""
        looking = nil
        page.forget()
        line = .looking
    }
}

private extension RemoteRequest {
    /// Making a branch takes a while.
    var patience: Double { if case .start = self { 60 } else { 15 } }
}
