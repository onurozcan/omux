import CryptoKit
import Foundation

/// The Noise protocol (noiseprotocol.org, revision 34) as far as a phone and a Mac need it: its IK
/// pattern over Curve25519, ChaChaPoly and SHA-256. The phone has the Mac's key from the code it
/// scanned, so only that Mac can read its first message, and the message says which phone it is.
/// The first time the one-time secret of the same code goes in as well (IKpsk1).
public enum Noise {
    public enum Problem: Error { case message, order }
    public typealias Key = Curve25519.KeyAgreement.PrivateKey

    /// The most one message of the protocol holds, and what of that isn't text.
    public static let most = 65_535
    public static let extra = 16

    /// Encrypts one direction. Messages are counted, so one that is missing, repeated or out of
    /// its order can't be opened.
    public struct Cipher: Sendable {
        private let key: SymmetricKey
        private var count: UInt64 = 0

        init(_ key: Data) { self.key = SymmetricKey(data: key) }

        private func nonce() throws -> ChaChaPoly.Nonce {
            // The last number is the protocol's own.
            guard count < .max else { throw Problem.order }
            return try ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: count.littleEndian) { Data($0) })
        }

        public mutating func seal(_ text: Data, with known: Data = Data()) throws -> Data {
            let box = try ChaChaPoly.seal(text, using: key, nonce: nonce(), authenticating: known)
            count += 1
            // A part of another text keeps its place in there: this one starts at 0.
            return Data(box.ciphertext) + box.tag
        }

        public mutating func open(_ sealed: Data, with known: Data = Data()) throws -> Data {
            guard sealed.count >= extra else { throw Problem.message }
            let box = try ChaChaPoly.SealedBox(nonce: nonce(), ciphertext: sealed.dropLast(extra), tag: sealed.suffix(extra))
            let text = try ChaChaPoly.open(box, using: key, authenticating: known)
            count += 1
            return text
        }
    }

    /// What both ends have when they know each other.
    public struct Channel: Sendable {
        public var send: Cipher
        public var receive: Cipher
        /// The same on both ends, and of this connection only.
        public let hash: Data
    }

    /// What both ends mix everything into that was said so far.
    private struct Talk {
        private var chain: Data
        private(set) var hash: Data
        private var cipher: Cipher?

        init(_ name: String, _ prologue: Data) {
            let name = Data(name.utf8)
            hash = name.count <= 32 ? name + Data(count: 32 - name.count) : Data(SHA256.hash(data: name))
            chain = hash
            mix(prologue)
        }

        mutating func mix(_ data: Data) { hash = Data(SHA256.hash(data: hash + data)) }

        private func derive(_ input: Data, _ count: Int) -> [Data] {
            func mac(_ data: Data, _ key: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))) }
            let base = mac(input, chain)
            var made: [Data] = []
            for number in 1...count { made.append(mac((made.last ?? Data()) + Data([UInt8(number)]), base)) }
            return made
        }

        mutating func mixKey(_ input: Data) {
            let made = derive(input, 2)
            chain = made[0]
            cipher = Cipher(made[1])
        }

        mutating func mixSecret(_ secret: Data) {
            let made = derive(secret, 3)
            chain = made[0]
            mix(made[1])
            cipher = Cipher(made[2])
        }

        mutating func seal(_ text: Data) throws -> Data {
            guard cipher != nil else { throw Problem.order }
            let sealed = try cipher!.seal(text, with: hash)
            mix(sealed)
            return sealed
        }

        mutating func open(_ sealed: Data) throws -> Data {
            guard cipher != nil else { throw Problem.order }
            let text = try cipher!.open(sealed, with: hash)
            mix(sealed)
            return text
        }

        /// From the one that began to the other, and back.
        func split() -> (Cipher, Cipher) {
            let made = derive(Data(), 2)
            return (Cipher(made[0]), Cipher(made[1]))
        }
    }

    private static func name(_ secret: Data?) -> String { secret == nil ? "Noise_IK_25519_ChaChaPoly_SHA256" : "Noise_IKpsk1_25519_ChaChaPoly_SHA256" }

    private static func agree(_ own: Key, _ other: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        let shared = try own.sharedSecretFromKeyAgreement(with: other).withUnsafeBytes { Data($0) }
        // What a key made for it would give, whatever the other key is.
        guard shared.contains(where: { $0 != 0 }) else { throw Problem.message }
        return shared
    }

    /// The end that begins: the phone.
    public struct Caller {
        private var talk: Talk
        private let own: Key, brief: Key, other: Curve25519.KeyAgreement.PublicKey, secret: Data?

        public init(_ own: Key, to other: Data, secret: Data? = nil, prologue: Data) throws { try self.init(own, to: other, secret: secret, prologue: prologue, brief: Key()) }

        init(_ own: Key, to other: Data, secret: Data?, prologue: Data, brief: Key) throws {
            self.own = own
            self.brief = brief
            self.other = try .init(rawRepresentation: other)
            self.secret = secret
            talk = Talk(Noise.name(secret), prologue)
            talk.mix(other)
        }

        /// What it says first, with `text` that only the other end can read.
        public mutating func call(_ text: Data) throws -> Data {
            let key = brief.publicKey.rawRepresentation
            talk.mix(key)
            if secret != nil { talk.mixKey(key) }
            talk.mixKey(try Noise.agree(brief, other))
            let who = try talk.seal(own.publicKey.rawRepresentation)
            talk.mixKey(try Noise.agree(own, other))
            if let secret { talk.mixSecret(secret) }
            return key + who + (try talk.seal(text))
        }

        public mutating func finish(_ answer: Data) throws -> (text: Data, channel: Channel) {
            guard answer.count >= 32 + extra else { throw Problem.message }
            let key = Data(answer.prefix(32)), theirs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
            talk.mix(key)
            if secret != nil { talk.mixKey(key) }
            talk.mixKey(try Noise.agree(brief, theirs))
            talk.mixKey(try Noise.agree(own, theirs))
            let text = try talk.open(Data(answer.dropFirst(32)))
            let (there, back) = talk.split()
            return (text, Channel(send: there, receive: back, hash: talk.hash))
        }
    }

    /// The end that is called: the Mac.
    public struct Host {
        private var talk: Talk
        private let own: Key, brief: Key, secret: Data?
        private var theirs: Curve25519.KeyAgreement.PublicKey?
        private var caller: Curve25519.KeyAgreement.PublicKey?

        public init(_ own: Key, secret: Data? = nil, prologue: Data) { self.init(own, secret: secret, prologue: prologue, brief: Key()) }

        init(_ own: Key, secret: Data?, prologue: Data, brief: Key) {
            self.own = own
            self.brief = brief
            self.secret = secret
            talk = Talk(Noise.name(secret), prologue)
            talk.mix(own.publicKey.rawRepresentation)
        }

        /// Who calls, and what that one says first. With a secret, only who has it too gets this far.
        public mutating func hear(_ call: Data) throws -> (text: Data, caller: Data) {
            guard call.count >= 32 + 48 + extra, theirs == nil else { throw Problem.message }
            let key = Data(call.prefix(32)), theirs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
            talk.mix(key)
            if secret != nil { talk.mixKey(key) }
            talk.mixKey(try Noise.agree(own, theirs))
            let who = try talk.open(Data(call.dropFirst(32).prefix(48)))
            let caller = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: who)
            talk.mixKey(try Noise.agree(own, caller))
            if let secret { talk.mixSecret(secret) }
            let text = try talk.open(Data(call.dropFirst(80)))
            (self.theirs, self.caller) = (theirs, caller)
            return (text, who)
        }

        public mutating func answer(_ text: Data) throws -> (message: Data, channel: Channel) {
            guard let theirs, let caller else { throw Problem.order }
            let key = brief.publicKey.rawRepresentation
            talk.mix(key)
            if secret != nil { talk.mixKey(key) }
            talk.mixKey(try Noise.agree(brief, theirs))
            talk.mixKey(try Noise.agree(brief, caller))
            let sealed = try talk.seal(text)
            let (there, back) = talk.split()
            return (key + sealed, Channel(send: back, receive: there, hash: talk.hash))
        }
    }
}
