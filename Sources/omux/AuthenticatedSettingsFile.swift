import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security

enum SettingsFileError: LocalizedError, CustomStringConvertible {
    case unsafe, changed, keychain, noKeychain

    var description: String {
        switch self {
        case .unsafe: return "Use a private folder (0700) and a single regular file (0600), both owned by you."
        case .changed: return "These settings are unsigned or changed outside omux. Review and save your choices again."
        case .keychain: return "Omux can’t access its settings key. Check that your login Keychain is unlocked and try again."
        case .noKeychain: return "This profile has no default Keychain. Use your normal macOS login to save access."
        }
    }

    var errorDescription: String? { description }
}

/// Accessed only by the two main-actor settings stores. No key is created on
/// launch or in order to verify a file. Tests inject a private in-memory key.
final class SettingsSigningKey {
    static let keychain = SettingsSigningKey()
    static func ephemeral() -> SettingsSigningKey { SettingsSigningKey(SymmetricKey(size: .bits256)) }

    private var cached: SymmetricKey?
    private init(_ initial: SymmetricKey? = nil) { cached = initial }

    @MainActor fileprivate func load(create: Bool) throws -> SymmetricKey {
        if let cached { return cached }
        // SecItemAdd on the Mac file keychain can offer to reset the user's
        // keychains if the current home has no default. Check without writing.
        var flags = SecKeychainStatus()
        let availability = SecKeychainGetStatus(nil, &flags)
        guard availability != errSecNoDefaultKeychain, availability != errSecNoSuchKeychain else {
            throw SettingsFileError.noKeychain
        }
        let required = SecKeychainStatus(kSecUnlockStateStatus | kSecReadPermStatus | (create ? kSecWritePermStatus : 0))
        guard availability == errSecSuccess, flags & required == required else { throw SettingsFileError.keychain }
        let context = LAContext()
        context.interactionNotAllowed = true
        let service = (Bundle.main.bundleIdentifier ?? "net.pf1.omux") + ".settings"
        let item: [String: Any] = [
            kSecUseAuthenticationContext as String: context,
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "settings-integrity-v1"
        ]
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        let key: SymmetricKey
        if status == errSecItemNotFound {
            guard create else { throw SettingsFileError.changed }
            key = SymmetricKey(size: .bits256)
            var addition = item
            addition[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
            guard SecItemAdd(addition as CFDictionary, nil) == errSecSuccess else { throw SettingsFileError.keychain }
        } else {
            guard status == errSecSuccess, let data = result as? Data, data.count == 32 else { throw SettingsFileError.keychain }
            key = SymmetricKey(data: data)
        }
        cached = key
        return key
    }

    /// A key of its own for something else, which can't be told from this one or the other way
    /// round. It is made when the first is.
    @MainActor func derive(_ purpose: String) throws -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: try load(create: true), info: Data(purpose.utf8), outputByteCount: 32).withUnsafeBytes { Data($0) }
    }
}

/// Open relative to a checked directory descriptor. Never follow a final link,
/// block on a FIFO or chmod a path that another process could have swapped.
struct PrivateSettingsFile {
    let url: URL
    private var name: String { url.lastPathComponent }
    private var directory: URL { url.deletingLastPathComponent() }
    private static let limit = 16 * 1024 * 1024

    private func openDirectory(create: Bool = false, legacy: Bool = false) throws -> Int32? {
        if create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && !create && errno == ENOENT { return nil }
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == getuid(),
              legacy ? (info.st_mode & 0o022 == 0) : (info.st_mode & 0o7777 == 0o700) else {
            if fd >= 0 { close(fd) }
            throw SettingsFileError.unsafe
        }
        return fd
    }

    private func check(_ info: stat) throws {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_mode & 0o7777 == 0o600, info.st_size <= Self.limit else { throw SettingsFileError.unsafe }
    }

    /// Legacy storage used the app's general workspace directory. Its contents
    /// can only be shown for review, never used as an authenticated grant.
    func read(legacy: Bool = false) throws -> Data? {
        guard let parent = try openDirectory(legacy: legacy) else { return nil }
        defer { close(parent) }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw SettingsFileError.unsafe }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw SettingsFileError.unsafe }
        try check(info)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try handle.read(upToCount: Self.limit + 1) ?? Data()
        guard data.count == info.st_size else { throw SettingsFileError.unsafe }
        return data
    }

    private func existing(in parent: Int32) throws -> Bool {
        var info = stat()
        if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return false }
            throw SettingsFileError.unsafe
        }
        try check(info)
        return true
    }

    func write(_ contents: () throws -> Data) throws {
        guard let parent = try openDirectory(create: true) else { throw SettingsFileError.unsafe }
        defer { close(parent) }
        _ = try existing(in: parent)
        let data = try contents()
        guard data.count <= Self.limit else { throw SettingsFileError.unsafe }
        let tmp = ".omux-" + UUID().uuidString
        let fd = openat(parent, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd); unlinkat(parent, tmp, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try handle.write(contentsOf: data)
        guard renameat(parent, tmp, parent, name) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func archive() throws -> URL {
        guard let parent = try openDirectory() else { throw SettingsFileError.unsafe }
        defer { close(parent) }
        let backup = name + ".unverified-" + UUID().uuidString
        guard try existing(in: parent), renameat(parent, name, parent, backup) == 0 else { throw SettingsFileError.unsafe }
        return directory.appendingPathComponent(backup)
    }

    func remove() throws {
        guard let parent = try openDirectory() else { return }
        defer { close(parent) }
        if try existing(in: parent) { unlinkat(parent, name, 0) }
    }
}

/// A single atomic write covers both the original JSON bytes and their MAC.
/// The context prevents substituting a valid file from a different workspace.
@MainActor
struct AuthenticatedSettingsFile {
    private struct Envelope: Codable {
        let payload: Data
        let mac: Data
    }

    private let file: PrivateSettingsFile
    private let key: SettingsSigningKey

    init(_ url: URL, key: SettingsSigningKey = .keychain) {
        file = PrivateSettingsFile(url: url)
        self.key = key
    }

    private func input(_ data: Data) -> Data {
        let path = file.url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(file.url.lastPathComponent)
        return Data(("omux-settings-v1\0" + path.path + "\0").utf8) + data
    }

    func read() throws -> Data? {
        guard let bytes = try file.read() else { return nil }
        guard let entry = try? JSONDecoder().decode(Envelope.self, from: bytes),
              HMAC<SHA256>.isValidAuthenticationCode(entry.mac, authenticating: input(entry.payload),
                                                      using: try key.load(create: false)) else {
            throw SettingsFileError.changed
        }
        return entry.payload
    }

    func write(_ data: Data) throws {
        try file.write {
            // Resolve the signing context only after creating the directory.
            let mac = HMAC<SHA256>.authenticationCode(for: input(data), using: try key.load(create: true))
            return try JSONEncoder().encode(Envelope(payload: data, mac: Data(mac)))
        }
    }

    @discardableResult func archive() throws -> URL { try file.archive() }

    /// Never dispatch from this payload. It is a source of disabled drafts
    /// only, for a person to review in the server editor.
    func unverifiedDrafts() throws -> Data? {
        guard let bytes = try file.read() else { return nil }
        return (try? JSONDecoder().decode(Envelope.self, from: bytes))?.payload ?? bytes
    }
}
