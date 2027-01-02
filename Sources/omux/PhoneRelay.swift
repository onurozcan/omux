import AppKit
import Foundation
import Network
import OmuxRemote

/// This Mac's line to a server of the user's own. When a phone calls there, the server says so on
/// it, and the Mac takes that call on a connection of its own. What is said on those is encrypted
/// between the phone and the Mac, as it is without a server.
@MainActor
final class PhoneRelay {
    enum State: Equatable { case connecting, connected, failed }

    private struct Word: Decodable { var call: String? }

    private(set) var state = State.connecting { didSet { if state != oldValue { changed() } } }
    /// A phone is on this one, and the server calls it this.
    var came: (NWConnection, _ call: String) -> Void = { _, _ in }
    var changed: () -> Void = {}

    private let server: RemoteServer
    private let room: String
    private let token: String
    private var line: NWConnection?
    private var tries = 0
    private var next: Task<Void, Never>?
    private var beat: Timer?
    private var answered = true
    /// The server passes on whoever calls, and could do that without end.
    private let bell = PhoneBell()
    private var woken: NSObjectProtocol?
    private var paths: NWPathMonitor?

    /// The token is this Mac's alone: the server lets nobody else wait for its phones.
    init(_ server: RemoteServer, room: String, token: String) {
        self.server = server
        self.room = room
        self.token = token
    }

    func start() {
        call()
        // Asleep the line was lost, and nothing has noticed yet.
        woken = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.again() }
        }
        let paths = NWPathMonitor()
        var known: NWPath?
        paths.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated {
                defer { known = path }
                if let known, known != path, path.status == .satisfied { self?.again() }
            }
        }
        paths.start(queue: .main)
        self.paths = paths
    }

    func stop() {
        if let woken { NSWorkspace.shared.notificationCenter.removeObserver(woken) }
        woken = nil
        paths?.cancel()
        paths = nil
        hangUp()
    }

    /// At once, whatever is waited for.
    private func again() {
        tries = 0
        call()
    }

    private func hangUp() {
        next?.cancel()
        beat?.invalidate()
        beat = nil
        line?.stateUpdateHandler = nil
        line?.cancel()
        line = nil
    }

    private func call() {
        hangUp()
        let line = RemoteNetwork.server(server.mac(room), token: token)
        self.line = line
        line.stateUpdateHandler = { [weak self, weak line] now in
            MainActor.assumeIsolated {
                guard let self, let line, self.line === line else { return }
                switch now {
                case .ready: self.isUp(line)
                case .failed, .waiting, .cancelled: self.lost()
                default: break
                }
            }
        }
        line.start(queue: .main)
    }

    private func isUp(_ line: NWConnection) {
        tries = 0
        state = .connected
        answered = true
        listen(line)
        beat = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.ping() } }
    }

    private func listen(_ line: NWConnection) {
        line.receiveMessage { [weak self, weak line] data, context, _, error in
            MainActor.assumeIsolated {
                guard let self, let line, self.line === line else { return }
                // A goodbye can bring its reason along.
                let about = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                guard error == nil, let data, about?.opcode != .close else { return self.lost() }
                if let call = (try? JSONDecoder().decode(Word.self, from: data))?.call, call.count == 32, call.allSatisfy(\.isHexDigit),
                   self.bell.rings(for: "", now: ProcessInfo.processInfo.systemUptime) {
                    self.came(RemoteNetwork.server(self.server.take(call, self.room), token: self.token), call)
                }
                self.listen(line)
            }
        }
    }

    /// This call is one of our phones. The server lets others make room for new ones first.
    func knows(_ call: String) {
        line?.send(content: Data(#"{"known":"\#(call)"}"#.utf8), contentContext: .init(identifier: "known", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)]), completion: .idempotent)
    }

    private func ping() {
        guard let line else { return }
        guard answered else { return lost() }
        answered = false
        let ping = NWProtocolWebSocket.Metadata(opcode: .ping)
        ping.setPongHandler(.main) { [weak self, weak line] error in
            MainActor.assumeIsolated { if let self, let line, self.line === line, error == nil { self.answered = true } }
        }
        line.send(content: Data(), contentContext: .init(identifier: "ping", metadata: [ping]), completion: .idempotent)
    }

    private func lost() {
        hangUp()
        // A moment without it is nothing to show.
        if tries > 0 || state != .connected { state = .failed }
        let wait = min(60, pow(2, Double(tries)))
        tries += 1
        next = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            self?.call()
        }
    }
}
