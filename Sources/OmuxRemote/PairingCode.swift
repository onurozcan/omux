import CryptoKit
import Foundation

/// What the code on the Mac's screen says: whose it is, where to find it, and a secret that lets
/// one phone in. Nothing of it goes through a server.
public struct PairingCode: Equatable, Sendable {
    public var key: Data
    public var secret: Data
    public var name: String
    public var port: UInt16
    /// The Mac's addresses in its network, such as 192.168.1.20.
    public var hosts: [String]
    /// The server to go through from elsewhere, when there is one.
    public var server: String?

    static let start = "omux://pair#", secretLength = 16

    public init(key: Data, secret: Data = Self.newSecret(), name: String, port: UInt16, hosts: [String], server: String? = nil) {
        self.key = key
        self.secret = secret
        self.name = name
        self.port = port
        self.hosts = hosts
        self.server = server
    }

    public static func newSecret() -> Data { SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) } }

    /// The secret as the connection takes it.
    public static func shared(_ secret: Data) -> Data { Data(SHA256.hash(data: Data("omux pairing 1".utf8) + secret)) }

    /// As short as it goes, so the picture of it stays coarse enough for any camera.
    public var link: String {
        var data = Data([1]) + key + secret + Data([UInt8(port >> 8), UInt8(port & 255)])
        let places = hosts.compactMap(Self.bytes).prefix(6)
        data.append(UInt8(places.count))
        places.forEach { data.append($0) }
        let server = Data((server ?? "").utf8.prefix(200))
        data.append(UInt8(server.count))
        data.append(server)
        var name = name
        while name.utf8.count > 40 { name.removeLast() }
        data.append(contentsOf: name.utf8)
        return Self.start + data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// nil for any other code or link.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.start) else { return nil }
        var coded = text.dropFirst(Self.start.count).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        coded += String(repeating: "=", count: (4 - coded.count % 4) % 4)
        guard let data = Data(base64Encoded: coded) else { return nil }
        var rest = data[...]
        func take(_ count: Int) -> Data? {
            guard rest.count >= count else { return nil }
            defer { rest = rest.dropFirst(count) }
            return Data(rest.prefix(count))
        }
        guard take(1) == Data([1]), let key = take(32), let secret = take(Self.secretLength), let port = take(2), let count = take(1)?.first else { return nil }
        var hosts: [String] = []
        for _ in 0..<count {
            guard let place = take(4) else { return nil }
            hosts.append(place.map(String.init).joined(separator: "."))
        }
        guard let length = take(1)?.first, let server = take(Int(length)) else { return nil }
        self.init(key: key, secret: secret, name: String(decoding: rest, as: UTF8.self), port: UInt16(port[0]) << 8 | UInt16(port[1]), hosts: hosts,
                  server: server.isEmpty ? nil : String(decoding: server, as: UTF8.self))
    }

    private static func bytes(_ host: String) -> Data? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        return parts.count == 4 && parts.allSatisfy { $0 != nil } ? Data(parts.map { $0! }) : nil
    }

    /// What a Mac is called at a server, and in its own network. Both are made from its key, so they
    /// say nothing of whose it is, and whoever reads the one in the network can't look for it at a
    /// server: only its phones have the key.
    public static func room(of key: Data) -> String { number("omux mac 1", key) }
    public static func home(of key: Data) -> String { number("omux home 1", key) }
    private static func number(_ what: String, _ key: Data) -> String {
        SHA256.hash(data: Data(what.utf8) + key).prefix(10).map { String(format: "%02x", $0) }.joined()
    }
}
