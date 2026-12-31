import Foundation
import OmuxCore

struct GeminiError: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

/// A dedicated ACP connection per running conversation. The CLI resolves credentials,
/// project trust, policy, extensions and MCP servers using its normal configuration.
@MainActor
final class GeminiConnection {
    typealias JSON = [String: Any]
    var onUpdate: ((String, JSON) -> Void)?
    var onPermission: ((Any, JSON) -> Void)?
    var onExit: ((String) -> Void)?
    private var child: Process?
    var launcherPID: pid_t? {
        guard let child, child.isRunning else { return nil }
        return child.processIdentifier
    }
    private var input: FileHandle?
    private var output: FileHandle?
    private var receiveTask: Task<Void, Never>?
    private let writer = DispatchQueue(label: "omux.gemini.stdin")
    private var serial = 0
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var deadlines: [Int: Task<Void, Never>] = [:]
    private var closed = false
    /// Whether this version of the CLI takes images as part of a prompt.
    private(set) var acceptsImages = false

    func start(in folder: String, environment: [String: String]? = nil) async throws {
        var env = environment ?? ProcessInfo.processInfo.environment
        if environment == nil { env["PATH"] = await ShellPath.load() }
        guard !closed, child == nil else { throw CancellationError() }
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: env["SHELL"] ?? "/bin/zsh")
        process.arguments = ["-lc", "exec gemini --acp"]
        process.environment = env
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        input = stdin.fileHandleForWriting
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        child = process
        let reader = stdout.fileHandleForReading
        output = reader
        let stream = AsyncStream<Data> { continuation in
            reader.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; continuation.finish() }
                else { continuation.yield(data) }
            }
        }
        receiveTask = Task.detached(priority: .userInitiated) { [weak self] in
            var buffer = Data()
            for await bytes in stream {
                guard !Task.isCancelled else { return }
                // A large inline image spans many reads. The pending prefix has
                // already been scanned and contains no newline.
                var start = buffer.endIndex
                buffer.append(bytes)
                while let end = buffer[start...].firstIndex(of: 10) {
                    let line = buffer[..<end]
                    if let message = try? JSONSerialization.jsonObject(with: line) as? JSON {
                        await self?.receive(message)
                    }
                    buffer.removeSubrange(...end)
                    start = buffer.startIndex
                }
                if buffer.count > 16 * 1024 * 1024 { break }
            }
            await self?.disconnected()
        }
        let result = try await request("initialize", ["protocolVersion": 1, "clientCapabilities": JSON(),
                                                    "clientInfo": ["name": "omux", "version": "1"]])
        guard result["protocolVersion"] as? Int == 1 else { throw GeminiError("Unsupported Gemini CLI protocol. Update Gemini CLI.") }
        let prompts = (result["agentCapabilities"] as? JSON)?["promptCapabilities"] as? JSON
        acceptsImages = prompts?["image"] as? Bool == true
    }

    private func disconnected() {
        guard !closed else { return }
        let message = "Gemini CLI disconnected. Check that gemini --acp works in a login shell."
        close()
        onExit?(message)
    }

    func close() {
        guard !closed else { return }
        closed = true
        if let handle = input { writer.async { try? handle.close() } }
        input = nil
        receiveTask?.cancel()
        receiveTask = nil
        output?.readabilityHandler = nil
        output = nil
        if let child, child.isRunning { child.terminate() }
        child = nil
        for task in deadlines.values { task.cancel() }
        deadlines.removeAll()
        let waiting = pending.values
        pending.removeAll()
        for request in waiting { request.resume(throwing: CancellationError()) }
    }

    private func write(_ object: JSON) throws {
        guard let input, !closed else { throw GeminiError("Gemini CLI is offline.") }
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(10)
        let packet = data
        writer.async { [weak self] in
            do { try input.write(contentsOf: packet) }
            catch { Task { @MainActor in self?.disconnected() } }
        }
    }

    func request(_ method: String, _ params: JSON) async throws -> JSON {
        serial += 1
        let id = serial
        try write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            if method != "session/prompt" {
                deadlines[id] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(45))
                    guard !Task.isCancelled, let self else { return }
                    self.deadlines[id] = nil
                    self.pending.removeValue(forKey: id)?.resume(throwing: GeminiError("Gemini CLI timed out during \(method)."))
                }
            }
        }
    }

    func cancel(session: String) {
        try? write(["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": session]])
    }

    func reply(to id: Any, option: String?) {
        let value: JSON = option.map { ["outcome": "selected", "optionId": $0] } ?? ["outcome": "cancelled"]
        try? write(["jsonrpc": "2.0", "id": id, "result": ["outcome": value]])
    }

    private func receive(_ message: JSON) {
        guard !closed else { return }
        if let method = message["method"] as? String {
            let params = message["params"] as? JSON ?? [:]
            if let id = message["id"] {
                if method == "session/request_permission", let onPermission { onPermission(id, params) }
                else { try? write(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unsupported client method"]]) }
            } else if method == "session/update", let session = params["sessionId"] as? String, let update = params["update"] as? JSON {
                onUpdate?(session, update)
            }
            return
        }
        guard let id = message["id"] as? Int, let callback = pending.removeValue(forKey: id) else { return }
        deadlines.removeValue(forKey: id)?.cancel()
        if let error = message["error"] as? JSON {
            let detail = (error["message"] as? String) ?? "Gemini CLI request failed."
            callback.resume(throwing: GeminiError(String(detail.prefix(450))))
        } else {
            callback.resume(returning: message["result"] as? JSON ?? [:])
        }
    }
}
