import CryptoKit
import Foundation
import OmuxCLIProtocol
import Security

/// A session token travels through the agent's environment. omux's own tools and Claude Code's
/// hooks additionally require the real bundled tool, launched by this tab's process.
/// The kernel supplies this identity on every connection. There is no second
/// bearer secret in an MCP config, argument, or inherited environment.
struct ToolPeer {
    let executable: URL
    private let requirement: SecRequirement

    /// Pin the CLI signed into this running app's resource seal. Check the seal
    /// once on the socket queue, before trusting an identity obtained from disk.
    static func bundled() -> Self? {
        var app: SecCode?
        var bundle: SecStaticCode?
        guard let bin = CommandServer.binDirectory,
              SecCodeCopySelf([], &app) == errSecSuccess, let app,
              SecCodeCheckValidity(app, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(app, [], &bundle) == errSecSuccess, let bundle,
              SecStaticCodeCheckValidity(bundle, [], nil) == errSecSuccess else { return nil }
        return Self(executable: URL(fileURLWithPath: bin + "/omux"))
    }

    /// The tool's own designated requirement: its name and the team that signed it. An update
    /// puts a new tool in the place of this one while the app still runs, and Claude Code's
    /// hooks run that one from then on. A tool without a team only ever stands for its exact self.
    init?(executable: URL) {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(executable as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else { return nil }
        self.executable = executable.resolvingSymlinksInPath()
        self.requirement = requirement
    }

    /// Use the connection's audit token, not a PID supplied by a caller or a
    /// code lookup by PID, which can refer to a different process after exec.
    func verifiedParent(of socket: Int32) -> pid_t? {
        var audit = audit_token_t(), pid = pid_t()
        var size = socklen_t(MemoryLayout.size(ofValue: audit))
        var pidSize = socklen_t(MemoryLayout.size(ofValue: pid))
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &audit, &size) == 0,
              size == MemoryLayout.size(ofValue: audit),
              getsockopt(socket, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidSize) == 0,
              pidSize == MemoryLayout.size(ofValue: pid), let parent = Self.process(pid)?.parent else { return nil }
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: &audit) { Data($0) }]
        var guest: SecCode?
        var image: SecStaticCode?
        var url: CFURL?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &guest) == errSecSuccess, let guest,
              SecCodeCheckValidity(guest, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(guest, [], &image) == errSecSuccess, let image,
              SecCodeCopyPath(image, [], &url) == errSecSuccess, let url,
              (url as URL).resolvingSymlinksInPath().path == executable.path else { return nil }
        return parent
    }

    struct ProcessInfo {
        let parent: pid_t
        let name: String
    }

    static func process(_ pid: pid_t) -> ProcessInfo? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard pid > 1, sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0,
              info.kp_proc.p_pid == pid, info.kp_eproc.e_ppid > 1 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ProcessInfo(parent: info.kp_eproc.e_ppid, name: name)
    }
}

/// A connection whose answer comes later, when the user has decided. It closes once: with the
/// answer, without one, or because the tool at the other end is gone.
final class HeldReply: @unchecked Sendable {
    private let queue = DispatchQueue(label: "omux.cli.held", qos: .userInitiated)
    private let source: DispatchSourceRead
    private let client: Int32
    private var open = true
    private var gone: (@MainActor () -> Void)?

    init(_ client: Int32) {
        self.client = client
        source = DispatchSource.makeReadSource(fileDescriptor: client, queue: queue)
        source.setCancelHandler { Darwin.close(client) }
        // The tool sends nothing more: something to read is the end of the connection.
        source.setEventHandler { [weak self] in self?.finish(nil, tell: true) }
        source.resume()
    }

    deinit { if open { source.cancel() } }

    /// Runs when the tool goes away before it was answered.
    func onGone(_ action: @escaping @MainActor () -> Void) {
        queue.async { [self] in
            if open { gone = action } else { DispatchQueue.main.async { MainActor.assumeIsolated(action) } }
        }
    }

    func send(_ response: CLIResponse) { queue.async { self.finish(response, tell: false) } }

    /// No answer from omux: Claude Code's own prompt stays the place to answer.
    func close() { queue.async { self.finish(nil, tell: false) } }

    private func finish(_ response: CLIResponse?, tell: Bool) {
        guard open else { return }
        open = false
        if let response { CommandServer.write(response, to: client) }
        source.cancel()
        if tell, let gone { DispatchQueue.main.async { MainActor.assumeIsolated(gone) } }
        gone = nil
    }
}

/// Serves the `omux` command line tool. The socket lives in a folder only this user can
/// open, each connection must come from this user, and each request must carry the token
/// of the session it says it comes from, which only that session has in its environment.
final class CommandServer: @unchecked Sendable {
    static let shared = CommandServer()

    /// Fresh on every launch; never leaves the app.
    private let secret = SymmetricKey(size: .bits256)

    /// The session's own token, given to it as OMUX_TOKEN. One token for every session let a
    /// session pass for another by changing OMUX_TAB_ID to an id `omux list` shows, and then
    /// type into that session and steer the sessions it started. A token tied to the id
    /// proves the id: another session's token can't be made from one's own.
    func token(for session: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(session.utf8), using: secret).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether `request` carries the token of the session it names, compared in constant time.
    func authenticates(_ request: CLIRequest) -> Bool {
        guard let mac = Self.bytes(hex: request.token) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(request.from.utf8), using: secret)
    }

    private static func bytes(hex: String) -> Data? {
        let digits = Array(hex.utf8)
        guard digits.count == 64 else { return nil }
        var data = Data(capacity: 32)
        for index in stride(from: 0, to: 64, by: 2) {
            guard let byte = UInt8(String(decoding: digits[index...index + 1], as: UTF8.self), radix: 16) else { return nil }
            data.append(byte)
        }
        return data
    }

    private(set) var socketPath: String?
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "omux.cli", qos: .userInitiated)
    private lazy var toolPeer = ToolPeer.bundled()
    private let ownsParent: @MainActor (pid_t, UUID) -> Bool
    private let ownsHook: @MainActor (pid_t, UUID) -> Bool
    /// Answers a request whose token checked out. The app's Store, or a stand-in in tests.
    /// With it comes the process that started the bundled tool, for what the user may be asked about.
    var handler: @MainActor (CLIRequest, pid_t?) -> CLIOutcome = { ShellGate.shared.outcome(of: $0, parent: $1, in: Store.shared) }
    /// Puts a question to the user; the answer goes to the connection.
    var asker: @MainActor (ShellRequest, CLIRequest, HeldReply) -> Void = { ShellGate.shared.ask($0, for: $1, reply: $2, in: Store.shared) }
    /// Takes an event from Claude Code itself; a permission request comes with the connection its answer goes to.
    var hookHandler: @MainActor (CLIRequest, UUID, HeldReply?) -> Void = { ClaudeHooks.shared.receive($0, for: $1, reply: $2) }

    /// Runs one of omux's own tools for an agent; the answer goes to the connection when it's there.
    var toolHandler: @MainActor (CLIRequest, UUID, HeldReply) -> Void = { SessionToolbox.shared.receive($0, from: $1, reply: $2) }

    init() {
        ownsParent = { Store.shared.isAgentParent($0, of: $1) }
        ownsHook = { Store.shared.runsClaude($0, in: $1) }
    }

    #if DEBUG
    /// Exercise the real socket and bundled-helper check without creating a Store.
    init(testPeer: ToolPeer, ownsParent: @escaping @MainActor (pid_t, UUID) -> Bool) {
        self.ownsParent = ownsParent
        self.ownsHook = ownsParent
        self.toolPeer = testPeer
    }
    #endif

    /// Where the tool is in the app bundle; sessions get it on their PATH.
    static var binDirectory: String? {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("bin").path,
              FileManager.default.isExecutableFile(atPath: dir + "/omux") else { return nil }
        return dir
    }

    func start() {
        guard socketPath == nil else { return }
        removeStaleFolders()
        let dir = NSTemporaryDirectory() + "omux-\(getpid())"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = dir + "/cli.sock"
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        // Sessions are forked from this process; they must not inherit the socket.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else { close(fd); unlink(path); return }
        listenFD = fd
        socketPath = path
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept() }
        source.resume()
        self.source = source
        // Now, while the app on disk is still the one that runs, and not at the first hook.
        queue.async { [weak self] in _ = self?.toolPeer }
    }

    /// Folders of earlier instances that didn't get to clean up (a crash, a kill).
    private func removeStaleFolders() {
        let tmp = NSTemporaryDirectory()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: tmp)) ?? [] where name.hasPrefix("omux-") {
            guard let pid = Int32(name.dropFirst("omux-".count)), pid != getpid(), kill(pid, 0) != 0, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(atPath: tmp + name)
        }
    }

    func stop() {
        source?.cancel()
        source = nil
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
        if let path = socketPath {
            unlink(path)
            rmdir((path as NSString).deletingLastPathComponent)
        }
        socketPath = nil
    }

    private func accept() {
        let client = Darwin.accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        var held = false
        defer { if !held { close(client) } }
        // A session started while this request is answered (omux new) would otherwise inherit
        // the connection, keep it open, and leave the tool waiting for the end of the reply.
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)
        var uid = uid_t(0), gid = gid_t(0)
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { return }
        guard let line = readLine(client) else { return }
        let response: CLIResponse
        if let request = try? JSONDecoder().decode(CLIRequest.self, from: line) {
            if !authenticates(request) {
                // Decided here, before anything in the app is touched.
                response = .failure("bad token; run omux inside a session omux started")
            } else if request.command == ClaudeHook.command {
                // Only from the bundled tool, run by the session's own Claude Code: a command an
                // agent runs can't put a question on the user's screen in its name.
                guard let parent = toolPeer?.verifiedParent(of: client), let tab = UUID(uuidString: request.from) else {
                    Self.write(.failure("hooks come from Claude Code"), to: client)
                    return
                }
                let reply = ClaudeHook.awaited.contains(request.name ?? "") ? HeldReply(client) : nil
                held = reply != nil
                // Claude Code waits for the tool, so the tool isn't kept waiting for the main thread.
                if reply == nil { Self.write(CLIResponse(ok: true), to: client) }
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard self.ownsHook(parent, tab) else { reply?.close(); return }
                    self.hookHandler(request, tab, reply)
                } }
                return
            } else if request.command == SessionTool.command {
                guard let parent = toolPeer?.verifiedParent(of: client), let tab = UUID(uuidString: request.from) else {
                    Self.write(.failure("Only this session's own agent can use omux's tools."), to: client)
                    return
                }
                let reply = HeldReply(client)
                held = true
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard self.ownsParent(parent, tab) else {
                        reply.send(.failure("Only this session's own agent can use omux's tools."))
                        return
                    }
                    self.toolHandler(request, tab, reply)
                } }
                return
            } else {
                let parent = ["new", "send"].contains(request.command) ? toolPeer?.verifiedParent(of: client) : nil
                switch DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { handler(request, parent) } }) {
                case .answer(let answer): response = answer
                case let .ask(question, call):
                    let reply = HeldReply(client)
                    held = true
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.asker(question, call, reply) } }
                    return
                }
            }
        } else {
            response = .failure("malformed request")
        }
        Self.write(response, to: client)
    }

    fileprivate static func write(_ response: CLIResponse, to client: Int32) {
        guard var data = try? JSONEncoder().encode(response) else { return }
        data.append(UInt8(ascii: "\n"))
        // A tool that hung up before the reply would make a plain write raise SIGPIPE, which
        // kills the app and every session in it; SIGPIPE isn't ignored app-wide because shells
        // inherit that. Not SO_NOSIGPIPE either: a socket whose peer left before accept()
        // refuses the option with EINVAL, and that is the case it would be there for.
        // SIGPIPE is also held back on this thread while the reply is written, so the write is
        // safe whatever a system's kernel makes of the flag: a signal raised anyway stays pending
        // here and is taken off before the thread's signals are let through again.
        var pipe = sigset_t(), before = sigset_t()
        sigemptyset(&pipe)
        sigaddset(&pipe, SIGPIPE)
        pthread_sigmask(SIG_BLOCK, &pipe, &before)
        defer {
            var pending = sigset_t()
            sigpending(&pending)
            if sigismember(&pending, SIGPIPE) == 1 { var taken: Int32 = 0; sigwait(&pipe, &taken) }
            pthread_sigmask(SIG_SETMASK, &before, nil)
        }
        var sent = 0, flags = MSG_NOSIGNAL
        while sent < data.count {
            let n = data.withUnsafeBytes { raw in Darwin.send(client, raw.baseAddress! + sent, data.count - sent, flags) }
            // A kernel that doesn't know the flag refuses it: the write goes without, behind the mask.
            if n < 0, errno == EINVAL, flags != 0 { flags = 0; continue }
            guard n > 0 else { return }
            sent += n
        }
    }

    /// One request line, within 2 seconds and 1 MB.
    private func readLine(_ fd: Int32) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let deadline = Date().addingTimeInterval(2)
        while true {
            let remaining = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
            guard remaining > 0, poll(&poller, 1, remaining) > 0 else { return nil }
            let n = read(fd, &buffer, buffer.count)
            guard n > 0 else { return nil }
            let end = buffer[..<n].firstIndex(of: 10)
            let count = end ?? n
            guard data.count + count <= 1 << 20 else { return nil }
            data.append(buffer, count: count)
            if end != nil { return data }
        }
    }
}
