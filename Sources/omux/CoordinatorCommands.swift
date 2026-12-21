import Darwin
import Foundation
import OmuxCLIProtocol
import OmuxCore

extension CoordinatorHub {
    typealias JSON = [String: Any]

    func handle(_ request: CLIRequest, owner: UUID, store: Store) -> CLIResponse {
        guard let grant = access(owner, in: store) else {
            return .failure("No coordinator access. Open HQ or use Session → Coordinate projects… in omux.")
        }
        guard let tool = CoordinatorTool(rawValue: request.target ?? ""), let text = request.text,
              text.utf8.count < 256 * 1024,
              let args = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON else {
            return .failure("Invalid coordinator request.")
        }
        do {
            try tool.validate(args)
            let value = try execute(tool, args, owner: owner, grant: grant, store: store)
            let data = try JSONSerialization.data(withJSONObject: value)
            guard data.count <= 512 * 1024 else { throw CLIUsageError("Result too large. Request less data.") }
            var response = CLIResponse(ok: true)
            response.result = String(decoding: data, as: UTF8.self)
            return response
        } catch let error as CLIUsageError { return .failure(error.message) }
        catch { return .failure("Could not complete coordinator request.") }
    }

    static func resolve<T: Identifiable>(_ argument: Any?, in items: [T], name: (T) -> String) throws -> T where T.ID == UUID {
        guard let key = argument as? String else { throw CLIUsageError("Target required.") }
        let id = UUID(uuidString: key)
        let matches = items.filter { id != nil ? $0.id == id : name($0).caseInsensitiveCompare(key) == .orderedSame }
        if matches.count > 1 { throw CLIUsageError("Ambiguous name. Use the ID.") }
        guard let match = matches.first else { throw CLIUsageError("Target unavailable or not granted.") }
        return match
    }

    static func validPrompt(_ text: String) -> Bool {
        // A terminal sees the leading scalar before any combining marks.
        let scalars = text.unicodeScalars
        guard let first = scalars.first(where: { !$0.properties.isWhitespace }),
              !"/!#>".unicodeScalars.contains(first) else { return false }
        return !scalars.contains {
            $0 != "\n" && (CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0))
        }
    }

    private func execute(_ tool: CoordinatorTool, _ args: JSON, owner: UUID, grant: CoordinatorAccess, store: Store) throws -> JSON {
        let groups = store.groups.filter { grant.mode($0) != .off }
        if tool == .projects {
            let list = groups.map { group -> JSON in
                ["id": group.id.uuidString, "name": group.name, "access": grant.mode(group).rawValue]
            }
            return ["projects": list, "remainingActions": state.remaining(owner), "parallel": grant.parallel, "resume": grant.resume]
        }
        if tool == .jobs || tool == .wait || tool == .cancel {
            let jobs = state.jobs.filter { job in
                job.owner == owner && groups.contains { $0.id == job.project && grant.mode($0) == .control }
            }
            if tool == .jobs { return ["jobs": jobs.suffix(50).reversed().map { report($0, in: store) }] }
            guard let id = (args["job"] as? String).flatMap(UUID.init(uuidString:)),
                  let job = jobs.first(where: { $0.id == id }) else { throw CLIUsageError("Job unavailable.") }
            if tool == .cancel {
                guard job.state.pending else { throw CLIUsageError("Prompt already dispatched or closed.") }
                try update(id, .cancelled)
                return ["id": id.uuidString, "state": "cancelled"]
            }
            return report(job, in: store)
        }

        let group = try Self.resolve(args["project"], in: groups, name: \.name)
        if tool.writes && grant.mode(group) != .control { throw CLIUsageError("Project access is read-only.") }
        switch tool {
        case .sessions:
            let visible = group.tabs.filter { grant.contains($0, in: group, cwd: store.runtime[$0.id]?.cwd) }
            return ["sessions": visible.map { sessionInfo($0, group: group, owner: owner, store: store) }]
        case .notes: return try Self.notes(group)
        case .workflows, .workflow, .manage:
            return try workflow(tool, args, group: group, owner: owner, ownerName: store.tab(owner)?.name)
        case .create:
            guard let name = args["name"] as? String, let provider = SessionProvider(rawValue: args["provider"] as? String ?? ""),
                  provider.isAgent, let folder = group.workflowRoot,
                  provider.startsAutomatically(in: folder), Self.folderExists(folder),
                  !group.tabs.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw CLIUsageError("Choose an existing project folder, supported agent and unique session name.")
            }
            let clean = CheckLog.plain(name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean == name, name.count <= 80, !name.contains(where: \.isNewline) else { throw CLIUsageError("Invalid session name.") }
            var tab = TabItem(name: name, directory: folder, command: provider.command)
            tab.provider = provider
            tab.autoName = false
            guard Self.supported(tab, in: group) else { throw CLIUsageError("Cannot start this agent. Check the project and Claude permission settings.") }
            try commit { try $0.charge(owner) }
            store.addSession(tab, to: group.id, select: false, fresh: true)
            if provider == .gemini { store.prepareGemini(tab.id) }
            Notices.shared.post("Coordinator started \(name)", detail: group.name, isError: false)
            return sessionInfo(tab, group: group, owner: owner, store: store)
        case .status, .conversation, .prompt:
            let target = try Self.resolve(args["session"], in: group.tabs, name: \.name)
            guard grant.contains(target, in: group, cwd: store.runtime[target.id]?.cwd) else {
                throw CLIUsageError("Target unavailable or not granted.")
            }
            if tool == .status { return sessionInfo(target, group: group, owner: owner, store: store) }
            guard target.id == owner || state.access[target.id] == nil else { throw CLIUsageError("Another coordinator is private.") }
            if tool == .conversation { return try conversation(target, store: store, limit: args["limit"] as? Int ?? 10) }
            guard let prompt = args["prompt"] as? String, Self.validPrompt(prompt), target.id != owner,
                  Self.supported(target, in: group) else {
                throw CLIUsageError("Use a normal prompt and a local agent session. Shells, commands and other coordinators are unavailable.")
            }
            let key = args["request_id"] as? String
            if let key, let prior = state.jobs.last(where: { $0.owner == owner && $0.key == key }) {
                guard prior.session == target.id, prior.project == group.id else { throw CLIUsageError("Request ID already used.") }
                return report(prior, in: store)
            }
            let job = CoordinatorJob(owner: owner, group: group, target: target, text: prompt, key: key)
            try commit { data in
                try data.checkQueueSpace(for: owner)
                try data.charge(owner)
                data.jobs.removeAll { !$0.state.pending && !$0.state.active && Date().timeIntervalSince($0.changed) > 86400 }
                data.jobs.append(job)
            }
            return report(job, in: store)
        default: throw CLIUsageError("Unknown tool.")
        }
    }

    static func folderExists(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    private func report(_ job: CoordinatorJob, in store: Store) -> JSON {
        let blocked = (job.state.active || job.state == .queued) && Self.blocked(job.session, in: store)
        return ["id": job.id.uuidString, "session": job.session.uuidString, "project": job.project.uuidString,
                "state": blocked ? "blocked" : job.state.rawValue,
                "detail": blocked ? "Answer the question or approval in omux." : job.detail]
    }

    private func sessionInfo(_ tab: TabItem, group: TabGroup, owner: UUID, store: Store) -> JSON {
        let rt = store.runtime[tab.id]
        let stopped = rt?.exited != false || store.terminal(ifRunning: tab.id) == nil
        let status = stopped ? "stopped" : (rt?.statusState?.rawValue ?? "running")
        return ["id": tab.id.uuidString, "name": tab.name, "project": group.id.uuidString,
                "provider": tab.resolvedProvider(in: group).rawValue, "state": status,
                "permissionMode": stopped ? "Stopped" : CoordinatorMode.current(tab.id, in: store).rawValue,
                "decision": rt?.needsDecision == true, "kind": rt?.statusKind ?? "",
                "queued": state.jobs.filter { $0.owner == owner && $0.session == tab.id && $0.state.pending }.count]
    }

    private func conversation(_ tab: TabItem, store: Store, limit: Int) throws -> JSON {
        let id = tab.id, provider = store.provider(of: tab)
        guard provider.isAgent else { throw CLIUsageError("Only agent conversations are readable.") }
        let models = TranscriptModels.shared
        let model = models.model(for: tab, provider: provider,
            claudeFile: { [weak store] in store?.claudeTranscriptURL(for: id) },
            claudeFolder: { [weak store] in store?.claudeProjectFolderURL(for: id) },
            codexThread: { [weak store] in store?.tab(id)?.codexThreadID })
        let refreshing = provider != .gemini && model.pausedAt != nil
        readBriefly(model)
        return ["session": id.uuidString, "loading": !model.loaded || refreshing,
                "stale": refreshing && model.loaded, "messages": Self.messages(model.blocks, limit: limit)]
    }

    static func messages(_ blocks: [ChatBlock], limit: Int) -> [JSON] {
        let recent = blocks.reversed().lazy.filter { ($0.kind == .user || $0.kind == .assistant) && $0.pending == nil }.prefix(limit)
        return recent.reversed().map {
            ["role": $0.kind.rawValue, "text": String(decoding: $0.text.utf8.prefix(8192), as: UTF8.self), "truncated": $0.text.utf8.count > 8192]
        }
    }

    static func notes(_ group: TabGroup) throws -> JSON {
        let path = ProjectNotes.place(for: group).url
        let fd = Darwin.open(path.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return ["exists": false] }
            throw CLIUsageError("Notes unavailable.")
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG, metadata.st_nlink == 1 else {
            throw CLIUsageError("Only regular project notes are readable.")
        }
        let data = try file.read(upToCount: 65537) ?? Data()
        return ["exists": true, "text": String(decoding: data.prefix(65536), as: UTF8.self), "truncated": data.count > 65536]
    }

    private func workflow(_ tool: CoordinatorTool, _ args: JSON, group: TabGroup, owner: UUID, ownerName: String?) throws -> JSON {
        let hub = FlowHub.shared
        guard let root = group.workflowRoot else { throw CLIUsageError("Missing project folder.") }
        let items = hub.flows.filter { $0.project == group.id && $0.root == root }
        if let name = args["name"] as? String, name.contains(where: \.isNewline) || CheckLog.plain(name) != name {
            throw CLIUsageError("Invalid name.")
        }
        if tool == .workflows {
            return ["workflows": items.map { flow -> JSON in
                ["id": flow.id.uuidString, "name": flow.name,
                 "counts": Dictionary(grouping: flow.steps, by: { $0.phase.rawValue }).mapValues(\.count)]
            }]
        }
        if tool == .manage, args["action"] as? String == "create", let name = args["name"] as? String {
            let origin = FlowCoordinatorChange(.created, session: owner, name: ownerName)
            let flow = Flow(name: name, project: group.id, root: root, coordinatorOrigin: origin)
            try commit { try $0.charge(owner) }
            hub.flows.append(flow)
            Notices.shared.post("Coordinator \(origin.name) created a workflow", detail: "\(group.name) · \(name)", isError: false)
            return ["id": flow.id.uuidString, "name": name]
        }
        var flow = try Self.resolve(args["workflow"], in: items, name: \.name)
        if tool == .workflow {
            let tasks = flow.steps.map { step -> JSON in
                ["id": step.id.uuidString, "name": step.name, "phase": step.phase.rawValue, "agent": step.agent.rawValue,
                 "after": step.after.map(\.uuidString), "summary": step.summary]
            }
            return ["id": flow.id.uuidString, "name": flow.name, "tasks": tasks]
        }
        let id: UUID
        let change: FlowCoordinatorChange
        let taskName: String
        switch args["action"] as? String {
        case "add":
            guard let name = args["name"] as? String, let prompt = args["prompt"] as? String,
                  Self.validPrompt(prompt), flow.steps.count < 100 else {
                throw CLIUsageError("Add requires name, prompt and room for another task.")
            }
            let agent = FlowAgent.allCases.first { $0.rawValue.lowercased() == args["provider"] as? String } ?? .codex
            change = FlowCoordinatorChange(.added, session: owner, name: ownerName)
            let task = FlowStep(name: name, prompt: prompt, agent: agent, coordinatorOrigin: change)
            taskName = name
            id = task.id
            flow.steps.append(task)
        case "hold", "accept":
            let task = try Self.resolve(args["task"], in: flow.steps, name: \.name)
            id = task.id
            let hold = args["action"] as? String == "hold"
            guard task.phase == (hold ? .queued : .review), task.node != .approval,
                  flow.moveCard(id, to: hold ? .backlog : .done, before: nil) == nil,
                  let index = flow.steps.firstIndex(where: { $0.id == id }) else {
                throw CLIUsageError("Only queued tasks can be held and reviewed results accepted. Approval steps require a person.")
            }
            change = FlowCoordinatorChange(hold ? .held : .accepted, session: owner, name: ownerName)
            flow.steps[index].lastCoordinatorDecision = change
            taskName = task.name
        default: throw CLIUsageError("Invalid workflow action.")
        }
        guard let index = hub.flows.firstIndex(where: { $0.id == flow.id }) else { throw CLIUsageError("Missing workflow.") }
        try commit { try $0.charge(owner) }
        hub.flows[index] = flow
        Notices.shared.post("Coordinator \(change.name) \(change.action.rawValue) a task",
                            detail: "\(group.name) · \(flow.name) · \(taskName)", isError: false)
        return ["id": flow.id.uuidString, "task": id.uuidString]
    }
}
