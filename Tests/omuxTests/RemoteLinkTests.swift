import CryptoKit
import Network
@testable import OmuxRemote
import XCTest

/// The encrypted way between a phone and a Mac.
final class RemoteLinkTests: XCTestCase {
    private func bytes(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(hex.dropFirst($0).prefix(2), radix: 16)! })
    }

    // MARK: Noise

    /// Values published with another implementation (github.com/haskell-cryptography/cacophony):
    /// the same keys have to give the same messages, byte for byte.
    func testTheProtocolGivesThePublishedMessages() throws {
        let plain: [(String, String)] = [
            ("4c756477696720766f6e204d69736573",
             "ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c7944718da798efbcd91528520204f904b9bd6c7413dccdc214d951e15253e39987f18146e8cd0873654207148333479d4d16c289f0294b29960a72f48e0b7bba2e89083169825e59642148d492020664ccf7"),
            ("4d757272617920526f746862617264",
             "95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f1448088435361e70b2ed446e6c9ec387d1d6b3b840f194e373979d241b203c4acafccf5"),
            ("462e20412e20486179656b",
             "050e9f3c8fac16b68dbce8f8c4bfbf6617c897f9ada4aa29aa19c8"),
            ("4361726c204d656e676572",
             "344233a6cabb7141d80f3da2fedc311d9646bbb0f505afe403a667"),
            ("4a65616e2d426170746973746520536179",
             "62cdeeb172ad7ade7aa7d9e069da5790f12331bfa00177787a1d0810c67dc3b2b4"),
            ("457567656e2042f6686d20766f6e2042617765726b",
             "029bead1b40992327044d409d9a1f3ad8f36c3c452775d557e18bbeb2e8dfcead32d514024")]
        let withSecret: [(String, String)] = [
            ("4c756477696720766f6e204d69736573",
             "ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c7944ac58a6c31948ce200911c5b27b67f1c4d1bed490532dd94ed17164fcc5784d3730fc302b70cc0f19beedaeb56bd974c0e57d747d11534c746eb2a32ac3fde3e4cdf6c3a4705762a6c6ca664b3bc89490"),
            ("4d757272617920526f746862617264",
             "95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f144808843846a944a0652fb390d213d0700d5ae8fef7aad0ecc79a9216d15de5d7f3ee4"),
            ("462e20412e20486179656b",
             "5d872673f64813a47a00369b15c8da92691605ad71ba019de8e718"),
            ("4361726c204d656e676572",
             "2045266a750b6af2547f7eb1391058196b742d0aac4b3a1bcc1913"),
            ("4a65616e2d426170746973746520536179",
             "9ec47ed0e7628c7d7a4eed631b963740ac2fd754eadaa9232e99054af4f7b29174"),
            ("457567656e2042f6686d20766f6e2042617765726b",
             "310e359407350594cfb96eb4596e35677d4a71ceb42aa8cbba097bb9e7150b0d1bd749c4aa")]
        try check(plain, hash: "0b0f68fb0c27e03ce9b97565995ed4838cc0581b762ef72b062f6a546419fad7", secret: nil)
        try check(withSecret, hash: "3ad252ed6f724c52da3450383b7d8b806c183e1ef157bbe0465ad24997ec4717", secret: bytes("54686973206973206d7920417573747269616e20706572737065637469766521"))
    }

    private func check(_ messages: [(String, String)], hash: String, secret: Data?) throws {
        let prologue = bytes("4a6f686e2047616c74")
        let phone = try Noise.Key(rawRepresentation: bytes("e61ef9919cde45dd5f82166404bd08e38bceb5dfdfded0a34c8df7ed542214d1")), phoneBrief = try Noise.Key(rawRepresentation: bytes("893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a"))
        let mac = try Noise.Key(rawRepresentation: bytes("4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893")), macBrief = try Noise.Key(rawRepresentation: bytes("bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b"))
        var caller = try Noise.Caller(phone, to: mac.publicKey.rawRepresentation, secret: secret, prologue: prologue, brief: phoneBrief)
        var host = Noise.Host(mac, secret: secret, prologue: prologue, brief: macBrief)

        let call = try caller.call(bytes(messages[0].0))
        XCTAssertEqual(call, bytes(messages[0].1))
        let heard = try host.hear(call)
        XCTAssertEqual(heard.text, bytes(messages[0].0))
        XCTAssertEqual(heard.caller, phone.publicKey.rawRepresentation)

        let answer = try host.answer(bytes(messages[1].0))
        XCTAssertEqual(answer.message, bytes(messages[1].1))
        let finished = try caller.finish(answer.message)
        XCTAssertEqual(finished.text, bytes(messages[1].0))
        XCTAssertEqual(finished.channel.hash, bytes(hash))
        XCTAssertEqual(answer.channel.hash, bytes(hash))

        var ours = finished.channel, theirs = answer.channel
        for (number, message) in messages.dropFirst(2).enumerated() {
            let text = bytes(message.0), sealed = bytes(message.1)
            if number % 2 == 0 {
                XCTAssertEqual(try ours.send.seal(text), sealed)
                XCTAssertEqual(try theirs.receive.open(sealed), text)
            } else {
                XCTAssertEqual(try theirs.send.seal(text), sealed)
                XCTAssertEqual(try ours.receive.open(sealed), text)
            }
        }
    }

    private func channels() throws -> (phone: Noise.Channel, mac: Noise.Channel) {
        let mac = Noise.Key()
        var caller = try Noise.Caller(Noise.Key(), to: mac.publicKey.rawRepresentation, prologue: Data()), host = Noise.Host(mac, prologue: Data())
        _ = try host.hear(caller.call(Data()))
        let answer = try host.answer(Data())
        return (try caller.finish(answer.message).channel, answer.channel)
    }

    func testAMessageThatWasChangedRepeatedOrMovedIsNotOpened() throws {
        var (phone, mac) = try channels()
        let first = try phone.send.seal(Data("one".utf8)), second = try phone.send.seal(Data("two".utf8))
        XCTAssertThrowsError(try mac.receive.open(second), "the one before it is missing")
        var changed = first
        changed[1] ^= 1
        XCTAssertThrowsError(try mac.receive.open(changed))
        XCTAssertEqual(try mac.receive.open(first), Data("one".utf8))
        XCTAssertThrowsError(try mac.receive.open(first), "it was read already")
        XCTAssertEqual(try mac.receive.open(second), Data("two".utf8))
        XCTAssertThrowsError(try phone.receive.open(first), "a message doesn't open at the end that sent it")
    }

    func testOnlyTheRightMacAndTheRightSecretGetThrough() throws {
        let mac = Noise.Key(), phone = Noise.Key(), secret = PairingCode.shared(PairingCode.newSecret())
        var caller = try Noise.Caller(phone, to: mac.publicKey.rawRepresentation, secret: secret, prologue: Data([1]))
        let call = try caller.call(Data("hello".utf8))
        var other = Noise.Host(Noise.Key(), secret: secret, prologue: Data([1]))
        XCTAssertThrowsError(try other.hear(call), "another Mac can't read it")
        var guessing = Noise.Host(mac, secret: PairingCode.shared(PairingCode.newSecret()), prologue: Data([1]))
        XCTAssertThrowsError(try guessing.hear(call), "another secret")
        var without = Noise.Host(mac, prologue: Data([1]))
        XCTAssertThrowsError(try without.hear(call), "no secret")
        var elsewhere = Noise.Host(mac, secret: secret, prologue: Data([2]))
        XCTAssertThrowsError(try elsewhere.hear(call), "another version")
        var right = Noise.Host(mac, secret: secret, prologue: Data([1]))
        XCTAssertEqual(try right.hear(call).caller, phone.publicKey.rawRepresentation)
        XCTAssertThrowsError(try right.hear(call), "one call for each")
        // A key that gives the same secret with every other.
        XCTAssertThrowsError(try Noise.Caller(phone, to: Data(count: 32), prologue: Data()).callForTest())
    }

    // MARK: The code

    func testTheCodeSaysWhatIsNeededAndNothingElseIsTakenForOne() throws {
        let key = Noise.Key().publicKey.rawRepresentation
        let code = PairingCode(key: key, name: "Jamie’s MacBook Air", port: 47_820, hosts: ["192.168.1.20", "10.0.0.5"], server: "wss://relay.example.com/omux")
        XCTAssertEqual(PairingCode(code.link), code)
        XCTAssertEqual(PairingCode("  \(code.link)\n"), code)
        let plain = PairingCode(key: key, name: "Mac", port: 1, hosts: [])
        XCTAssertEqual(PairingCode(plain.link), plain)
        XCTAssertLessThan(PairingCode(key: key, name: "MacBook Air", port: 47_820, hosts: ["192.168.1.20"]).link.count, 125, "it stays a picture a camera reads from a distance")
        XCTAssertNil(PairingCode("https://example.com"))
        XCTAssertNil(PairingCode("omux://pair#"))
        XCTAssertNil(PairingCode(String(code.link.prefix(60))))
        XCTAssertNil(PairingCode("omux://pair#Ag" + code.link.dropFirst(14)), "of a later version")
        // Something that isn't an address is left out, and a long name is cut between two letters.
        let odd = PairingCode(key: key, name: String(repeating: "ğ", count: 50), port: 2, hosts: ["fe80::1", "300.1.1.1", "1.2.3.4"])
        XCTAssertEqual(PairingCode(odd.link)?.hosts, ["1.2.3.4"])
        XCTAssertEqual(PairingCode(odd.link)?.name, String(repeating: "ğ", count: 20))
    }

    func testARoomIsNamedAfterTheKeyAndDoesntGiveItAway() {
        let key = Noise.Key().publicKey.rawRepresentation
        XCTAssertEqual(PairingCode.room(of: key), PairingCode.room(of: key))
        XCTAssertEqual(PairingCode.room(of: key).count, 20)
        XCTAssertNotEqual(PairingCode.room(of: key), PairingCode.room(of: Noise.Key().publicKey.rawRepresentation))
        XCTAssertNotEqual(PairingCode.room(of: key), PairingCode.home(of: key), "who sees the Mac in the network can't look for it at a server")
    }

    func testTheDoorTakesACodeOnceAndInTime() {
        let door = RemoteDoor(), secret = PairingCode.newSecret(), now = Date()
        XCTAssertNil(door.secret())
        door.show(secret, until: now.addingTimeInterval(600))
        XCTAssertEqual(door.secret(now: now), secret)
        XCTAssertNil(door.secret(now: now.addingTimeInterval(601)))
        XCTAssertFalse(door.take(secret, for: Data([1]), now: now.addingTimeInterval(601)))
        XCTAssertFalse(door.take(PairingCode.newSecret(), for: Data([1]), now: now))
        XCTAssertTrue(door.take(secret, for: Data([1]), now: now))
        XCTAssertFalse(door.take(secret, for: Data([2]), now: now), "it was used")
        XCTAssertTrue(door.take(secret, for: Data([1]), now: now), "the same phone, whose answer got lost")
        XCTAssertTrue(door.knows(Data([1])))
        XCTAssertFalse(door.knows(Data([2])))
        door.admit([])
        XCTAssertFalse(door.knows(Data([1])), "removed")
    }

    // MARK: A connection

    /// A Mac that listens on this machine only.
    @MainActor private final class Mac {
        let key = Noise.Key(), door = RemoteDoor()
        private(set) var links: [RemoteLink] = [], events: [RemoteLink.Event] = []
        var onMessage: ((RemoteLink, Data) -> Void)?
        private let listener: NWListener

        init() throws {
            let parameters = RemoteNetwork.home()
            parameters.requiredInterfaceType = .loopback
            listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { connection in
                MainActor.assumeIsolated {
                    let link = RemoteLink(mac: self.key, door: self.door, as: .init(name: "Mac", version: "1", at: .distantPast), over: connection)
                    self.links.append(link)
                    link.start { event in
                        self.events.append(event)
                        if case .message(_, let data) = event { self.onMessage?(link, data) }
                    }
                }
            }
        }

        func port() async -> NWEndpoint.Port {
            await withCheckedContinuation { done in
                listener.stateUpdateHandler = { [listener] in if case .ready = $0 { done.resume(returning: listener.port!) } }
                listener.start(queue: .main)
            }
        }
        func stop() { listener.cancel(); links.forEach { $0.close() } }
    }

    @MainActor private final class Phone {
        private(set) var events: [RemoteLink.Event] = []
        let link: RemoteLink
        init(_ key: Noise.Key, to mac: Data, secret: Data? = nil, port: NWEndpoint.Port) throws {
            link = try RemoteLink(phone: key, to: mac, secret: secret, as: .init(name: "Phone", version: "1"), over: NWConnection(host: "127.0.0.1", port: port, using: RemoteNetwork.home()))
            link.start { self.events.append($0) }
        }
        var opened: Bool { events.contains { if case .open = $0 { true } else { false } } }
        var end: RemoteLink.End? { events.lazy.compactMap { if case .ended(let why) = $0 { why } else { nil } }.first }
        var messages: [Data] { events.compactMap { if case .message(_, let data) = $0 { data } else { nil } } }
    }

    @MainActor private func wait(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), what)
    }

    @MainActor func testAPhoneComesInWithTheCodeOnceAndByItsKeyFromThenOn() async throws {
        let mac = try Mac(), port = await mac.port(), own = mac.key.publicKey.rawRepresentation
        defer { mac.stop() }
        let jamie = Noise.Key(), secret = PairingCode.newSecret()

        let early = try Phone(jamie, to: own, port: port)
        await wait("nobody knows it yet") { early.end == .refused(.stranger) }
        let none = try Phone(jamie, to: own, secret: secret, port: port)
        await wait("no code is on the screen") { none.end == .refused(.code) }

        mac.door.show(secret, until: Date().addingTimeInterval(600))
        let guess = try Phone(Noise.Key(), to: own, secret: PairingCode.newSecret(), port: port)
        await wait("a guess is none") { guess.end == .refused(.code) }
        let first = try Phone(jamie, to: own, secret: secret, port: port)
        await wait("the code lets it in") { first.opened }
        guard case .open(let mine, let key, let new) = first.events[0] else { return XCTFail() }
        XCTAssertEqual(mine.name, "Mac")
        XCTAssertLessThan(abs(mine.at.timeIntervalSinceNow), 30, "the Mac's time as it answers, whenever it wrote its name")
        XCTAssertEqual(key, own)
        XCTAssertTrue(new)
        await wait("the Mac knows who it is") { mac.events.contains { if case .open = $0 { true } else { false } } }
        XCTAssertTrue(mac.events.contains { if case .open(let who, let key, true) = $0 { who.name == "Phone" && key == jamie.publicKey.rawRepresentation } else { false } })

        let second = try Phone(Noise.Key(), to: own, secret: secret, port: port)
        await wait("the code was used") { second.end == .refused(.code) }
        let again = try Phone(jamie, to: own, port: port)
        await wait("known by its key") { again.opened }
        mac.door.admit([])
        let removed = try Phone(jamie, to: own, port: port)
        await wait("removed on the Mac") { removed.end == .refused(.stranger) }

        let wrong = try Phone(jamie, to: Noise.Key().publicKey.rawRepresentation, port: port)
        await wait("another Mac at that address can't answer") { wrong.end == .lost }
        for phone in [first, again] { phone.link.close() }
    }

    @MainActor func testMessagesOfAnySizeArriveWholeAndInOrder() async throws {
        let mac = try Mac(), port = await mac.port()
        defer { mac.stop() }
        let key = Noise.Key()
        mac.door.admit([key.publicKey.rawRepresentation])
        // Each comes back, then a large one that packs well, one that doesn't pack at all, and a last word.
        let text = Data(String(repeating: "A line of a long conversation.\n", count: 120_000).utf8)
        let noise = Data((0..<700_000).map { _ in UInt8.random(in: 0...255) })
        mac.onMessage = { link, data in
            link.send(.words, data)
            guard data == Data("more".utf8) else { return }
            link.send(.chat, text)
            link.send(.chat, noise)
            link.send(.words, Data("done".utf8))
        }
        let phone = try Phone(key, to: mac.key.publicKey.rawRepresentation, port: port)
        await wait("in") { phone.opened }
        let long = Data(String(repeating: "x", count: 200_000).utf8)
        for data in [Data("first".utf8), long, Data("more".utf8)] { phone.link.send(.words, data) }
        await wait("all of it") { phone.messages.count == 6 }
        XCTAssertEqual(phone.messages, [Data("first".utf8), long, Data("more".utf8), text, noise, Data("done".utf8)])
        XCTAssertFalse(mac.links[0].isBusy)
        phone.link.close()
        await wait("the Mac sees it leave") { mac.events.contains { if case .ended(.lost) = $0 { true } else { false } } }
    }

    @MainActor func testAPhoneCantSendMoreThanWords() async throws {
        let mac = try Mac(), port = await mac.port()
        defer { mac.stop() }
        let key = Noise.Key()
        mac.door.admit([key.publicKey.rawRepresentation])
        let phone = try Phone(key, to: mac.key.publicKey.rawRepresentation, port: port)
        await wait("in") { phone.opened }
        phone.link.send(.words, Data(count: 3 << 20))
        await wait("it is shown out") { phone.end != nil }
        XCTAssertFalse(mac.events.contains { if case .message = $0 { true } else { false } })
    }

    /// A browser, or anything else that finds the port.
    @MainActor func testWhatDoesntSpeakTheLanguageIsShownOut() async throws {
        let mac = try Mac(), port = await mac.port()
        defer { mac.stop() }
        for text in ["GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", String(repeating: "\0", count: 64)] {
            let count = mac.events.count
            let visitor = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            visitor.start(queue: .main)
            visitor.send(content: Data(text.utf8), completion: .idempotent)
            await wait("out") { mac.events.count > count }
            XCTAssertTrue(mac.events.allSatisfy { if case .ended = $0 { true } else { false } })
            visitor.cancel()
        }
    }

    /// Someone who recorded how a phone called can say the same again, and nothing after it.
    @MainActor func testARecordedCallIsNoPhone() async throws {
        let mac = try Mac(), port = await mac.port(), key = Noise.Key()
        defer { mac.stop() }
        mac.door.admit([key.publicKey.rawRepresentation])
        var caller = try Noise.Caller(key, to: mac.key.publicKey.rawRepresentation, prologue: Data("omux phone".utf8) + Data([1, 1]))
        let call = Data([1, 1]) + (try caller.call(RemoteCoding.data(RemoteIntroduction(name: "Phone", version: "1"))))
        let visitor = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { visitor.cancel() }
        visitor.start(queue: .main)
        visitor.send(content: withUnsafeBytes(of: UInt32(call.count).bigEndian) { Data($0) } + call, completion: .idempotent)
        var answered = false
        visitor.receive(minimumIncompleteLength: 4, maximumLength: 4) { data, _, _, _ in answered = data?.count == 4 }
        await wait("it gets an answer it can't read") { answered }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(mac.events.isEmpty, "the Mac doesn't take it for the phone")
        visitor.send(content: Data([0, 0, 0, 20]) + Data(count: 20), completion: .idempotent)
        await wait("out") { mac.events.count == 1 }
        guard case .ended(.lost) = mac.events[0] else { return XCTFail() }
    }

    // MARK: Words

    /// Held back on the way, its word makes the phone's clock slow: a request can only look too old.
    func testAPhoneGoesByTheMacsClock() {
        let said = Date(timeIntervalSince1970: 1_000), heard = ContinuousClock.now, clock = MacClock(said, heard: heard)
        XCTAssertEqual(clock.now(heard).timeIntervalSince(said), 0, accuracy: 0.001)
        XCTAssertEqual(clock.now(heard + .milliseconds(90_500)).timeIntervalSince(said), 90.5, accuracy: 0.001)
    }

    func testWhatALaterVersionAddsDoesntHideTheRest() throws {
        let id = UUID()
        var session = RemoteSession(id: id, project: UUID(), name: "Billing tests", agent: "claude", state: .needs)
        session.card = RemoteCard(id: "1", kind: .permission)
        let home = FromMac.home(RemoteHome(mac: "Mac", sessions: [session], needs: [id]))
        XCTAssertEqual(RemoteCoding.read(FromMac.self, RemoteCoding.data(home)), home)
        let later = String(decoding: RemoteCoding.data(home), as: UTF8.self)
            .replacingOccurrences(of: "\"needs\",", with: "\"asleep\",").replacingOccurrences(of: "\"state\":\"needs\"", with: "\"state\":\"asleep\",\"mood\":1")
            .replacingOccurrences(of: "\"kind\":\"permission\"", with: "\"kind\":\"vote\"")
        guard case .home(let read) = RemoteCoding.read(FromMac.self, Data(later.utf8)) else { return XCTFail(later) }
        XCTAssertEqual(read.sessions[0].state, .idle)
        XCTAssertEqual(read.sessions[0].card?.kind, .elsewhere, "a card it can't draw is one for the Mac")
        XCTAssertNil(RemoteCoding.read(FromMac.self, Data("{\"dance\":{}}".utf8)), "an unknown message is left alone")
        let chat = RemoteCoding.chat(RemoteCoding.chat(id, "{\"a\":1}"))
        XCTAssertEqual(chat?.session, id)
        XCTAssertEqual(chat?.payload, "{\"a\":1}")
    }
}

private extension Noise.Caller {
    func callForTest() throws -> Data {
        var caller = self
        return try caller.call(Data())
    }
}
