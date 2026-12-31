import Foundation
import OmuxCLIProtocol

/// The MCP server behind omux's own tools for agents, on stdio only. Each call goes to the app
/// over the calling session's authenticated socket; this process reads none of the user's files.
enum ToolServer {
    typealias JSON = [String: Any]

    /// Read only a bounded frame. Drain excess bytes through the next newline
    /// and return one invalid frame, preserving the following request.
    private struct Input {
        private var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        private var start = 0, end = 0

        mutating func next() -> Data? {
            var line = Data(), oversized = false
            while true {
                if start == end {
                    start = 0
                    repeat { end = read(STDIN_FILENO, &buffer, buffer.count) } while end < 0 && errno == EINTR
                    if end <= 0 { return oversized ? Data() : (line.isEmpty ? nil : line) }
                }
                let newline = buffer[start..<end].firstIndex(of: 10)
                let segment = buffer[start..<(newline ?? end)]
                if line.count + segment.count > 256 * 1024 { oversized = true }
                if !oversized { line.append(contentsOf: segment) }
                if let newline {
                    start = newline + 1
                    return oversized ? Data() : line
                }
                start = end
            }
        }
    }

    /// JSON booleans bridge to NSNumber too, but are never integer request IDs.
    private static func requestID(_ value: Any?) -> AnyHashable? {
        if let text = value as? String { return text }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let integer = value as? Int else { return nil }
        return integer
    }

    /// One of omux's own tools for the session it runs in; the app answers when it's done.
    private static func call(_ tool: SessionTool, _ args: JSON) throws -> JSON {
        guard let path = env["OMUX_SOCKET"], let token = env["OMUX_TOKEN"], let id = env["OMUX_TAB_ID"] else {
            throw CLIUsageError("Run inside a session omux started.")
        }
        var request = try tool.request(args)
        request.from = id
        request.token = token
        let response = try checkedExchange(request, socketPath: path, patience: 60_000, staysOpen: true)
        guard response.ok, let result = response.result,
              let value = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? JSON else {
            throw CLIUsageError(response.error ?? "No answer from omux.")
        }
        return value
    }

    /// A tool's answer: a picture as one, everything else as text the agent reads.
    private static func content(_ value: JSON) throws -> JSON {
        var rest = value
        guard let image = rest.removeValue(forKey: "image") as? String else {
            let text = String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
            return ["content": [["type": "text", "text": text]], "structuredContent": value]
        }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: rest), as: UTF8.self)
        return ["content": [["type": "image", "data": image, "mimeType": "image/jpeg"], ["type": "text", "text": text]]]
    }

    // A long poll must not block new requests or cancellation.
    static func run() {
        let output = NSLock()
        let waits = OperationQueue()
        waits.maxConcurrentOperationCount = 2
        let version = "2026-07-28"
        let info = ["name": "omux", "version": "1.0.0"]
        let instructions = SessionTool.instructions
        let schemas = SessionTool.allCases.map(\.schema)
        var pending: [AnyHashable: Operation] = [:]
        func write(_ body: JSON) {
            guard var data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return }
            data.append(10)
            output.lock()
            defer { output.unlock() }
            FileHandle.standardOutput.write(data)
        }
        var input = Input()
        while let line = input.next() {
            guard let message = try? JSONSerialization.jsonObject(with: line) as? JSON else {
                write(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Invalid JSON"]]); continue
            }
            let id = message["id"] ?? NSNull()
            let requestKey = requestID(id)
            func error(_ code: Int, _ text: String) {
                write(["jsonrpc": "2.0", "id": requestKey == nil ? NSNull() : id, "error": ["code": code, "message": text]])
            }
            guard message["jsonrpc"] as? String == "2.0", let method = message["method"] as? String else {
                error(-32600, "Invalid request"); continue
            }
            let params = message["params"] as? JSON ?? [:]
            pending = pending.filter { !$0.value.isFinished }
            if id is NSNull {
                if method == "notifications/cancelled", let key = requestID(params["requestId"]) { pending[key]?.cancel() }
                continue
            }
            guard let key = requestKey, pending[key] == nil else {
                error(-32600, "Invalid request ID"); continue
            }
            let modern = method == "server/discover" || (params["_meta"] as? JSON)?["io.modelcontextprotocol/protocolVersion"] != nil
            func reply(_ raw: JSON) {
                var result = raw
                if modern { result["resultType"] = "complete" }
                if modern && (method == "server/discover" || method == "tools/list") {
                    result["ttlMs"] = 300_000
                    result["cacheScope"] = "private"
                }
                write(["jsonrpc": "2.0", "id": id, "result": result])
            }
            switch method {
            case "server/discover":
                reply(["supportedVersions": [version], "capabilities": ["tools": JSON()],
                       "_meta": ["io.modelcontextprotocol/serverInfo": info], "instructions": instructions])
            case "initialize":
                let requested = params["protocolVersion"] as? String ?? ""
                let supported = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
                reply(["protocolVersion": supported.contains(requested) ? requested : supported[0],
                       "capabilities": ["tools": JSON()], "serverInfo": info, "instructions": instructions])
            case "ping": reply([:])
            case "tools/list": reply(["tools": schemas])
            case "tools/call":
                guard let tool = (params["name"] as? String).flatMap(SessionTool.init(rawValue:)),
                      params["arguments"] == nil || params["arguments"] is JSON else { error(-32602, "Invalid tool or arguments"); continue }
                let args = params["arguments"] as? JSON ?? [:]
                func perform(_ op: Operation?) {
                    do {
                        let value = try call(tool, args)
                        if op?.isCancelled != true { reply(try content(value)) }
                    } catch {
                        if op?.isCancelled != true { reply(["isError": true, "content": [["type": "text", "text": String(describing: error)]]]) }
                    }
                }
                if [.wait, .openPage].contains(tool) {
                    guard pending.count < 8 else { error(-32603, "Too many waits"); continue }
                    let operation = BlockOperation()
                    operation.addExecutionBlock { [weak operation] in perform(operation) }
                    pending[key] = operation
                    waits.addOperation(operation)
                } else { perform(nil) }
            default: error(-32601, "Method not found")
            }
        }
        waits.cancelAllOperations()
    }
}
