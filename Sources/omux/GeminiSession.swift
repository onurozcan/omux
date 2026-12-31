import Foundation
import OmuxCore
import Combine

/// Gemini provides the option IDs. Only return an option offered on this exact request.
struct GeminiApproval: Identifiable {
    struct Option: Identifiable {
        let id: String
        let name: String
        let kind: String
    }
    let id = UUID()
    let request: Any
    let title: String
    let options: [Option]
    let detail: String
    let toolID: String?
    let oldText: String?
    let newText: String?
    init(request: Any, params: [String: Any]) {
        self.request = request
        let tool = params["toolCall"] as? [String: Any] ?? [:]
        toolID = tool["toolCallId"] as? String
        let diff = (tool["content"] as? [[String: Any]])?.first { $0["type"] as? String == "diff" }
        oldText = diff?["oldText"] as? String
        newText = diff?["newText"] as? String
        title = tool["title"] as? String ?? "Tool request"
        let raw = tool["rawInput"] as? [String: Any]
        detail = (raw?["command"] ?? raw?["file_path"] ?? diff?["path"]) as? String ?? ""
        options = (params["options"] as? [[String: Any]] ?? []).compactMap {
            guard let id = $0["optionId"] as? String, let kind = $0["kind"] as? String, let name = $0["name"] as? String else { return nil }
            return Option(id: id, name: name, kind: kind)
        }
    }
}

@MainActor
final class GeminiSession: ObservableObject {
    typealias JSON = [String: Any]
    struct Choice: Identifiable, Equatable {
        let id: String
        let name: String
        let detail: String
        init?(_ value: JSON, key: String) {
            guard let id = value[key] as? String, !id.isEmpty else { return nil }
            self.id = id
            name = value["name"] as? String ?? id
            detail = value["description"] as? String ?? ""
        }
    }

    let folder: String
    private(set) var sessionID: UUID?
    private var connection: GeminiConnection?
    var launcherPID: pid_t? { connection?.launcherPID }
    private let transcript: SessionTranscript
    private let environment: [String: String]?
    private var pending: [JSON] = []
    private var flushTask: Task<Void, Never>?
    private var replaying = false
    private var replay: [JSON] = []
    private var persistID = false
    private var requestedModel: String?
    private var cancelTimer: Task<Void, Never>?
    private var closing = false
    /// A prompt held until the running turn ends: Gemini takes one at a time and has no queue.
    private struct Held {
        var block: Int
        let text: String
        let images: Bool
    }
    private var queue = [Held]()
    /// The running turn's prompt has gone to Gemini; before that there is nothing to cancel there.
    private var prompted = false
    /// The running turn was asked to stop.
    private var stopping = false
    private(set) var commands = [Choice]()
    @Published private(set) var mode = "default"
    @Published private(set) var model = "auto"
    @Published private(set) var modes = [Choice]()
    @Published private(set) var models = [Choice]()
    @Published private(set) var approvals = [GeminiApproval]()
    @Published private(set) var connecting = false
    @Published private(set) var working = false
    @Published private(set) var changing = false
    @Published private(set) var ready = false
    @Published private(set) var error: String?
    var sharedServers: () -> [SharedMCPServer] = { [] }
    var onStatus: ((TabRuntime.StatusState, String?) -> Void)?
    var onConversation: ((UUID, String) -> Void)?
    var onModel: ((String) -> Void)?
    /// Prompts that were waiting when the turn was stopped or Gemini went away, to be edited or sent again.
    var onUnsent: ((String) -> Void)?

    init(folder: String, sessionID: UUID?, model: String?, transcript: SessionTranscript,
         environment: [String: String]? = nil) {
        self.folder = folder
        self.sessionID = sessionID
        requestedModel = model
        self.transcript = transcript
        self.environment = environment
    }

    func connect() async {
        guard !connecting, !ready, !closing else { return }
        connecting = true
        error = nil
        let client = GeminiConnection()
        connection = client
        let prior = sessionID
        replaying = prior != nil
        client.onUpdate = { [weak self] id, update in self?.receive(id, update) }
        client.onPermission = { [weak self, weak client] request, params in
            guard let self, self.ready, self.working, self.sessionID?.uuidString.lowercased() == params["sessionId"] as? String else {
                client?.reply(to: request, option: nil)
                return
            }
            self.flush()
            let approval = GeminiApproval(request: request, params: params)
            self.approvals.append(approval)
            var call = params["toolCall"] as? JSON ?? [:]
            call["sessionUpdate"] = "tool_call"
            self.updateAgents([call])
            self.onStatus?(.blocked, self.approvals.first?.title)
        }
        client.onExit = { [weak self] message in self?.disconnect(message) }
        do {
            let servers = try await SharedMCPServer.geminiServers(sharedServers(), environment: environment)
            guard connection === client else { return }
            try await client.start(in: folder, environment: environment)
            var params: JSON = ["cwd": folder, "mcpServers": servers]
            if let prior { params["sessionId"] = prior.uuidString.lowercased() }
            let result = try await client.request(prior == nil ? "session/new" : "session/load", params)
            guard connection === client else { return }
            guard let id = prior ?? (result["sessionId"] as? String).flatMap(UUID.init(uuidString:)) else {
                throw GeminiError("Gemini CLI did not return a session ID.")
            }
            sessionID = id
            persistID = prior == nil
            transcript.beginGeminiConversation(id, replay: replay)
            updateAgents(replay, replaying: true)
            replay.removeAll()
            replaying = false
            if let settings = result["modes"] as? JSON {
                modes = (settings["availableModes"] as? [JSON] ?? []).compactMap { Choice($0, key: "id") }
                if let current = settings["currentModeId"] as? String { mode = current }
            }
            if let settings = result["models"] as? JSON {
                models = (settings["availableModels"] as? [JSON] ?? []).compactMap { Choice($0, key: "modelId") }
                model = settings["currentModelId"] as? String ?? "auto"
            }
            if let preferred = requestedModel, !preferred.isEmpty, preferred != "default", preferred != model {
                _ = try await client.request("session/set_model", ["sessionId": id.uuidString.lowercased(), "modelId": preferred])
                model = preferred
            }
            guard connection === client else { return }
            ready = true
            connecting = false
            onStatus?(.idle, nil)
        } catch {
            guard connection === client else { return }
            disconnect(error.localizedDescription)
        }
    }

    private func receive(_ id: String, _ update: JSON) {
        guard let sessionID, sessionID.uuidString.lowercased() == id else { return }
        let kind = update["sessionUpdate"] as? String
        if kind == "available_commands_update" {
            commands = (update["availableCommands"] as? [JSON] ?? []).compactMap { Choice($0, key: "name") }
        } else if kind == "current_mode_update", let new = update["currentModeId"] as? String {
            mode = new
        } else if !working, let text = (update["content"] as? JSON)?["text"] as? String, kind == "agent_message_chunk",
                  text.hasPrefix("[MODE_UPDATE] "), modes.contains(where: { "[MODE_UPDATE] " + $0.id == text }) {
            mode = String(text.dropFirst("[MODE_UPDATE] ".count))
        } else if replaying {
            replay.append(update)
        } else if working {
            pending.append(update)
            if flushTask == nil {
                flushTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(32))
                    guard !Task.isCancelled else { return }
                    self?.flush()
                }
            }
        }
    }

    private func flush() {
        flushTask?.cancel()
        flushTask = nil
        transcript.geminiUpdates(pending)
        if pending.contains(where: { $0["toolCallId"] != nil }) { updateAgents(pending) }
        pending.removeAll(keepingCapacity: true)
    }

    private func updateAgents(_ events: [JSON] = [], replaying: Bool = false, ended: Bool = false) {
        let calls = events.filter { ["tool_call", "tool_call_update"].contains($0["sessionUpdate"] as? String ?? "") }
        BackgroundAgents.shared.updateGemini(transcript.tabID, calls: calls, waiting: Set(approvals.compactMap(\.toolID)),
                                              ended: ended, replay: replaying)
    }

    /// Sends a prompt to an idle Gemini. `images` sends the contents of the image files it names
    /// too: only for what the user wrote, since another agent's prompt could name any file.
    @discardableResult
    func send(_ text: String, images: Bool = false) -> Bool {
        guard begin(text, images: images) else { return false }
        transcript.remember(text)
        return true
    }

    /// Sends a prompt now, or once the running turn ends.
    @discardableResult
    func submit(_ text: String, images: Bool = false) -> Bool {
        guard working else { return send(text, images: images) }
        guard ready, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        queue.append(Held(block: transcript.queueForGemini(text), text: text, images: images))
        transcript.remember(text)
        return true
    }

    private func begin(_ text: String, images: Bool) -> Bool {
        guard ready, let client = connection, let sessionID, !changing, !working,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        working = true
        prompted = false
        stopping = false
        error = nil
        transcript.geminiPrompt(text)
        onStatus?(.working, nil)
        if persistID, !TranscriptParser.isCommand(text) {
            persistID = false
            let title = TranscriptParser.inlineImages(in: text, thumbnails: false).text
            onConversation?(sessionID, title.isEmpty ? "Image" : title)
        }
        let attaches = images && client.acceptsImages && ComposeBox.mayNameImage(text)
        Task { [weak self] in
            do {
                let found = attaches ? await Task.detached(priority: .userInitiated) { GeminiImages.read(from: text) }.value : GeminiImages()
                guard let self, self.connection === client else { return }
                if self.stopping { self.ended(stopped: true); return }
                if found.leftOut > 0 {
                    self.transcript.note("Couldn't attach \(found.leftOut == 1 ? "an image" : "\(found.leftOut) images"). Gemini got the file path instead.")
                }
                self.prompted = true
                let result = try await client.request("session/prompt", [
                    "sessionId": sessionID.uuidString.lowercased(), "prompt": [["type": "text", "text": text]] + found.pictures.map(\.block)
                ])
                guard self.connection === client else { return }
                let usage = result["usage"] as? JSON
                self.transcript.geminiUsage(model: self.model, output: usage?["outputTokens"] as? Int ?? 0)
                self.ended(stopped: result["stopReason"] as? String == "cancelled")
            } catch {
                guard let self, self.connection === client else { return }
                self.finish()
                self.giveBack()
                self.error = error.localizedDescription
                self.onStatus?(.error, self.error)
            }
        }
        return true
    }

    /// The turn is over: the next prompt in the queue goes at once, so the session doesn't
    /// report itself done in between.
    private func ended(stopped: Bool) {
        finish()
        if stopped { transcript.note("Interrupted") }
        if let next = queue.first {
            transcript.dismissEcho(next.block)
            queue.removeFirst()
            if begin(next.text, images: next.images) { return }
            queue.insert(next, at: 0)
            giveBack()
        }
        onStatus?(stopped ? .idle : .done, nil)
    }

    private func giveBack() {
        guard !queue.isEmpty else { return }
        let texts = queue.map(\.text)
        for held in queue { transcript.dismissEcho(held.block) }
        queue.removeAll()
        onUnsent?(texts.joined(separator: "\n\n"))
    }

    /// The prompt behind a block in the queue, with the paths of its images.
    func queued(_ block: Int) -> String? { queue.first { $0.block == block }?.text }

    /// "up", "down" or "remove" for a prompt in the queue; "now" stops the turn to send the queue.
    /// False when it has gone out already.
    @discardableResult
    func requeue(_ action: String, block: Int) -> Bool {
        guard let index = queue.firstIndex(where: { $0.block == block }) else { return false }
        switch action {
        case "now": stopTurn()
        case "remove":
            transcript.dismissEcho(block)
            queue.remove(at: index)
        case "up" where index > 0: swap(index - 1)
        case "down" where index < queue.count - 1: swap(index)
        default: return false
        }
        return true
    }

    /// A block's id is its place, so the prompts from there on are shown anew in their new order.
    private func swap(_ index: Int) {
        queue.swapAt(index, index + 1)
        for place in index..<queue.count {
            transcript.dismissEcho(queue[place].block)
            queue[place].block = transcript.queueForGemini(queue[place].text)
        }
    }

    func answer(_ token: UUID, option: String?) {
        guard let first = approvals.first, first.id == token,
              option == nil || first.options.contains(where: { $0.id == option }) else { return }
        approvals.removeFirst()
        updateAgents()
        connection?.reply(to: first.request, option: option)
        onStatus?(approvals.isEmpty ? .working : .blocked, approvals.first?.title)
    }

    func change(_ value: String, mode isMode: Bool) async {
        guard ready, !working, !changing, let client = connection, let sessionID,
              (isMode ? modes : models).contains(where: { $0.id == value }) else { return }
        error = nil
        changing = true
        defer { changing = false }
        do {
            _ = try await client.request(isMode ? "session/set_mode" : "session/set_model",
                                         ["sessionId": sessionID.uuidString.lowercased(), isMode ? "modeId" : "modelId": value])
            guard connection === client else { return }
            if isMode { mode = value }
            else { model = value; requestedModel = value; onModel?(value) }
        } catch { if connection === client { self.error = error.localizedDescription } }
    }

    /// Stops the turn. What was waiting behind it comes back to the message box; what is sent
    /// from here on goes once Gemini has stopped.
    func cancel() {
        guard working else { return }
        giveBack()
        stopTurn()
    }

    private func stopTurn() {
        guard working, let sessionID, let connection else { return }
        stopping = true
        if prompted { connection.cancel(session: sessionID.uuidString.lowercased()) }
        for item in approvals { connection.reply(to: item.request, option: nil) }
        approvals.removeAll()
        updateAgents(ended: true)
        cancelTimer?.cancel()
        cancelTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, self?.working == true { self?.disconnect("Stopped Gemini. Reconnect to resume.") }
        }
    }

    private func finish() {
        flush()
        cancelTimer?.cancel()
        approvals.removeAll()
        working = false
    }

    private func disconnect(_ reason: String?) {
        connection?.close()
        connection = nil
        ready = false
        connecting = false
        replaying = false
        replay.removeAll()
        finish()
        giveBack()
        if let reason {
            error = reason
            onStatus?(.error, reason)
        }
    }

    func close() {
        closing = true
        disconnect(nil)
    }
}
