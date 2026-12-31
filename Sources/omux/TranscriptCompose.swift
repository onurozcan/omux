import AppKit
import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// The transcript view's compose box: a field that types into the terminal, with slash commands,
// @ file mentions, history, attachments, dictation, and the model, effort and mode chips.

/// Drafts kept per session while you switch around, and a counter the compose box watches.
@MainActor
enum ComposeDrafts {
    static var text: [UUID: String] = load()
    /// Files attached per session; sent with the next message.
    static var attachments: [UUID: [URL]] = loadFiles()
    /// Sessions whose attached files are on their way to another machine, the message with them.
    static var copying: Set<UUID> = []
    /// Raised after something other than typing changed a draft or its attachments.
    static var version = 0 { didSet { changed.send() } }
    static let changed = PassthroughSubject<Void, Never>()
    static var pendingSection: [UUID: String] = [:]
    private static let key = "transcriptDrafts", filesKey = "transcriptDraftFiles"

    /// Drafts survive a relaunch, with their files; saved a moment after typing stops.
    static func save() {
        store(text.filter { !$0.value.isEmpty }, as: key)
        store(attachments.filter { !$0.value.isEmpty }.mapValues { $0.map(\.path) }, as: filesKey)
    }

    private static func store<Value>(_ kept: [UUID: Value], as key: String) {
        UserDefaults.standard.set(kept.isEmpty ? nil : Dictionary(uniqueKeysWithValues: kept.map { ($0.key.uuidString, $0.value) }), forKey: key)
    }

    /// A pasted picture lies in the temporary folder, which macOS empties now and then.
    static func loadFiles() -> [UUID: [URL]] {
        (UserDefaults.standard.dictionary(forKey: filesKey) as? [String: [String]] ?? [:]).reduce(into: [:]) {
            guard let id = UUID(uuidString: $1.key) else { return }
            let files = $1.value.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
            if !files.isEmpty { $0[id] = files }
        }
    }

    /// The session was closed.
    static func forget(_ id: UUID) {
        text[id] = nil; attachments[id] = nil; pendingSection[id] = nil
        save()
    }

    /// Puts prompts the agent never took in front of what has been written since.
    static func giveBack(_ unsent: String, to id: UUID) {
        let draft = text[id] ?? ""
        text[id] = draft.isEmpty ? unsent : unsent + "\n\n" + draft
        version += 1
        save()
    }

    private static func load() -> [UUID: String] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]).reduce(into: [UUID: String]()) {
            guard let id = UUID(uuidString: $1.key) else { return }
            $0[id] = $1.value
            // What of it was pasted isn't known any more.
            PastedText.remember($1.value)
        }
    }
}

/// Keep a single set of menus alive while the composer resizes. The model
/// title gets whatever space is left after the permission control.
struct ComposerControlsLayout: Equatable {
    let room: CGFloat

    /// Too narrow for the chips and the buttons in one row.
    static func stackActions(width: CGFloat) -> Bool { width < 330 }

    var showDetails: Bool { room >= 330 }
    var showModel: Bool { room >= 230 }
    var modelTextWidth: CGFloat { max(0, room - (showDetails ? 220 : 180)) }
}

struct ComposeBox: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var inspector = SessionInspector.shared
    @ObservedObject private var shelf = PromptShelf.shared
    @State private var expanded = false
    /// The send button has just become Stop.
    @State private var turning = false
    /// The width the chips have left of the composer's buttons.
    @State private var chipRoom: CGFloat = 0
    @State private var stackActions = false
    private var controls: ComposerControlsLayout { ComposerControlsLayout(room: chipRoom) }
    private var focusMode: Bool { inspector.layout.focus }
    private var additions: [PromptContext] { shelf.items[tabID] ?? [] }
    let tabID: UUID
    let name: String
    let provider: SessionProvider
    @ObservedObject var model: SessionTranscript
    /// What Claude Code says it runs on.
    @ObservedObject private var hooks: ClaudeLink
    @Binding var notice: String?
    /// The notice is kept there: the box follows it wherever it is shown.
    @ObservedObject private var delivery = PromptDelivery.shared
    @ObservedObject private var switching = AgentSwitch.shared
    /// The message, whether to go on to the next session that waits, and whether what is in the
    /// box stays there. False when it couldn't go.
    let send: (String, Bool, Bool) -> Bool
    /// The field took focus: the pane around it should become the selected one.
    var onFocus: () -> Void = {}
    /// The box serves several panes: it says which one it writes to.
    var addressed = false
    /// Reorders, removes or sends the queue: "up", "down", "remove" or "now", and the prompt's block.
    let onQueue: (String, Int) -> Bool

    @State private var draft: String
    @State private var suggestions: [Suggestion] = []
    @State private var comparing = false
    /// The draft is a goal to work towards rather than a message.
    @State private var aiming = false
    @AppStorage("goalRounds") private var goalRounds = 5
    @AppStorage("goalTokens") private var goalTokens = 250_000
    /// The task can go to both agents: it needs a folder on this Mac for their worktrees.
    private var canCompare: Bool { store.group(containing: tabID)?.localFolder != nil }
    @State private var selected = 0
    @State private var historyIndex: Int?
    @State private var mode: String?
    @State private var changingMode = false
    /// The screen output `readMode` last read the status line at.
    @State private var modeRead = ScreenReadMemo<UInt64>()
    @State private var commands = CommandIndex()
    @State private var agentTools: AgentSection?
    @State private var codexSkills: [String] = []
    @State private var files: FileIndex?
    @State private var saveWork: DispatchWorkItem?
    @State private var attachments: [URL]
    @State private var dropping = false
    /// ⌘V with an image or files on the clipboard attaches them; the field takes text as usual.
    @State private var pasteMonitor: Any?
    /// The message field has the keyboard; see `PromptEditor`.
    @State private var focused = false

    init(tabID: UUID, name: String, provider: SessionProvider, model: SessionTranscript, notice: Binding<String?>,
         send: @escaping (String, Bool, Bool) -> Bool, onFocus: @escaping () -> Void = {}, addressed: Bool = false,
         onQueue: @escaping (String, Int) -> Bool = { _, _ in false }) {
        self.tabID = tabID
        self.name = name
        self.provider = provider
        self.model = model
        hooks = ClaudeHooks.shared.link(tabID)
        _notice = notice
        self.send = send
        self.onFocus = onFocus
        self.addressed = addressed
        self.onQueue = onQueue
        // There from the first frame: filled in afterwards, the box opened empty and jumped.
        _draft = State(initialValue: ComposeDrafts.text[tabID] ?? "")
        _attachments = State(initialValue: ComposeDrafts.attachments[tabID] ?? [])
    }

    struct Suggestion: Identifiable, Equatable {
        let id: String
        let title: String
        let detail: String
        /// What replaces the token being typed.
        let insert: String
    }

    /// Full model ids, so the choice is exact; Claude Code takes them as `/model <id>`. Read from
    /// the installed Claude Code, so a new model is listed the day it learns of it.
    @ObservedObject private var claudeModels = ClaudeModels.shared
    /// What a Codex session's next turn runs with, for its chips.
    @ObservedObject private var codex = CodexManager.shared
    static let efforts = ["auto", "low", "medium", "high", "xhigh", "max"]
    /// Claude Code's permission modes, in the order shift-tab cycles them.
    static let modes = ["default", "accept edits", "plan", "auto"]

    private var isAgent: Bool { provider.isAgent }
    private var wordless: Bool { draft.allSatisfy(\.isWhitespace) }
    /// Nothing to send. A picture goes without words; an added diff or note alone asks nothing.
    private var empty: Bool { wordless && (attachments.isEmpty || !additions.isEmpty) }

    /// The agent asks something first. The box stays as it is, to go on writing in; nothing
    /// is sent from it, so a late Return can't land on the question.
    private var waiting: Bool {
        guard let runtime = store.runtime[tabID] else { return false }
        switch runtime.provider {
        case .codex: return runtime.hasInputDialog || codex.question(for: tabID)?.blocking == true
        case .claude: return runtime.hasInputDialog && (runtime.awaitsQuestion || model.pendingTool?.name == "AskUserQuestion")
        default: return false
        }
    }
    private static let answerFirst = "Answer the question first. Your message stays here."

    /// The word being typed: the text after the last whitespace.
    private var token: String {
        guard let last = draft.lastIndex(where: \.isWhitespace) else { return draft }
        return String(draft[draft.index(after: last)...])
    }

    var body: some View { WithRuntime(tabID) { _ in sessionBody } }

    /// Drawn again whenever this session's live state changes; see `WithRuntime`.
    private var sessionBody: some View {
        composerWithDrafts
        .task(id: "\(provider.rawValue):\(machine ?? ""):\(projectDirectory)") {
            let agent = provider, path = projectDirectory, local = machine == nil
            codexSkills = []
            let index = await Task.detached(priority: .userInitiated) {
                var index = CommandIndex()
                index.load(provider: agent, project: path, local: local)
                return index
            }.value
            guard !Task.isCancelled else { return }
            commands = index
            if token.hasPrefix("/") { refreshSuggestions() }
        }
        .task(id: needsCodexSkills) { await loadCodexSkills() }
        .popover(item: $agentTools) { section in toolsPopover(section) }
        .task(id: provider == .claude) {
            // Claude Code's permission mode, read from its status line now and then.
            guard provider == .claude else { mode = nil; return }
            while !Task.isCancelled {
                readMode()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var needsCodexSkills: Bool {
        provider == .codex && machine == nil && token.hasPrefix("$")
    }

    private func loadCodexSkills() async {
        guard needsCodexSkills else { return }
        let overview = await HarnessCatalog.load("skills", project: projectDirectory, provider: provider, tab: tabID)
        guard !Task.isCancelled else { return }
        let enabled = (overview?.rows ?? []).filter { $0.state != "off" }
        codexSkills = enabled.compactMap { HarnessCatalog.skillToken($0.name, provider: .codex) }
        refreshSuggestions()
    }

    private func toolsPopover(_ section: AgentSection) -> some View {
        AgentTools(project: projectDirectory, tabID: tabID, provider: provider, section: section) { token in
            if provider == .codex {
                draft += (draft.isEmpty ? "" : " ") + token + " "
            } else {
                draft = token + " " + draft
            }
            focused = true
        } manage: { overview, adding in
            guard machine == nil else { return }
            model.present(overview, adding: adding, in: store)
            focused = true
        }
    }

    private var composerWithDrafts: some View {
        composerBox
        .onPasteCommand(of: [UTType.fileURL, UTType.image, UTType.png, UTType.tiff]) { providers in Self.take(providers, add: add) }
        .onDrop(of: [UTType.fileURL, UTType.image, UTType.png, UTType.tiff], isTargeted: $dropping) { providers in Self.take(providers, add: add); return true }
        .onAppear {
            pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard focused, store.selectedTabID == tabID,
                      let editor = NSApp.keyWindow?.firstResponder as? PromptTextView,
                      editor.ownerID == tabID, !editor.hasMarkedText(),
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return event }
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "v": return Self.pasteFiles(add) ? nil : event
                // The page of a conversation that hasn't begun is out of sight behind the start screen.
                case "f": return !model.isEmptyConversation && TranscriptPages.shared.find(in: tabID) ? nil : event
                default: return event
                }
            }
            syncDraft()
            // Only the selected pane's box takes the keyboard; several panes appearing at once
            // would otherwise fight over it and move the selection to the last one.
            if store.selectedTabID == tabID { focused = true }
            files = machine.map { FileIndex.shared(for: remoteDirectory, host: $0) } ?? FileIndex.shared(for: projectDirectory)
        }
        .onChange(of: store.selectedTabID) { _, id in
            if id == tabID, !focused { focused = true }
        }
        .onReceive(TerminalPeek.shared.$tabs.map { $0.contains(tabID) }.removeDuplicates().dropFirst()) { peeking in
            // Back from the terminal: what is typed next is a message.
            if !peeking, store.selectedTabID == tabID, store.terminal(ifRunning: tabID)?.holdsKeyboard == true { focused = true }
        }
        .onChange(of: draft) { _, text in
            // A file dropped on the field lands as its path; an image becomes an attachment instead.
            if let (rest, found) = Self.imagePaths(in: text), !found.isEmpty {
                draft = rest
                add(found)
                return
            }
            ComposeDrafts.text[tabID] = text
            historyIndex = nil
            refreshSuggestions()
            saveSoon()
        }
        .onReceive(ComposeDrafts.changed) { PromptEditor.resizing { syncDraft() } }
        .onChange(of: focused) { _, now in if now { onFocus() } }
        .onDisappear { if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }; pasteMonitor = nil }
    }

    /// What is typed is the session's draft at once, not when SwiftUI next comes round to it:
    /// a change to another session's draft in between would bring the text before it back.
    private var typed: Binding<String> {
        Binding(get: { draft }, set: { draft = $0; ComposeDrafts.text[tabID] = $0 })
    }

    /// Takes over a draft that was changed elsewhere: sent, given back, quoted into.
    private func syncDraft() {
        let text = ComposeDrafts.text[tabID] ?? "", files = ComposeDrafts.attachments[tabID] ?? []
        if text != draft { draft = text }
        if files != attachments { attachments = files }
    }

    private var composerBorder: Color {
        if dropping { return Color.accent }
        return focused ? WorkspaceStyle.accent.opacity(0.56) : WorkspaceStyle.stroke
    }

    @ViewBuilder private var composerBox: some View {
        let empty = empty, waiting = waiting
        let runtime = store.runtime[tabID] ?? TabRuntime()
        VStack(alignment: .leading, spacing: 0) {
            queueShelf(runtime)
            if addressed {
                RecipientChip(tabID: tabID, name: name)
                    .padding(.horizontal, 12).padding(.top, 8)
            }
            if let next = switching.waiting[tabID] {
                HStack(spacing: 8) {
                    Text("Switches to \(next.agent.label) when this turn ends.").foregroundStyle(.secondary)
                    Button("Cancel") { switching.stay(tabID) }.buttonStyle(.plain).fontWeight(.medium)
                }
                .font(.caption).padding(.horizontal, 14).padding(.top, 8)
            }
            // With a queue above the box, the queue says what it waits for.
            if let notice, notice != PromptDelivery.holding || !Self.holdsQueue(runtime) || !model.blocks.contains(where: \.inQueue) {
                Text(notice).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(notice)
                    .padding(.horizontal, 14).padding(.top, 8)
            }
            if provider == .codex, let current = codex.activePermissions[tabID],
               let next = codex.settings[tabID]?.permission, current != next {
                Label("This turn · \(current.label)     →     Next turn · \(next.label)", systemImage: "clock")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.amber)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 13).padding(.top, 9)
            }
            if aiming {
                HStack(spacing: 8) {
                    Label("Work until this is true", systemImage: "scope").lineLimit(1)
                    Spacer()
                    Menu("Stop after \(provider == .codex ? GoalLimit.label(tokens: goalTokens > 0 ? goalTokens : nil).lowercased() : "\(goalRounds) rounds")") {
                        if provider == .codex {
                            ForEach(GoalLimit.tokens, id: \.self) { tokens in Button(GoalLimit.label(tokens: tokens)) { goalTokens = tokens ?? 0 } }
                        } else {
                            ForEach(GoalLimit.rounds, id: \.self) { rounds in Button("\(rounds) rounds") { goalRounds = rounds } }
                        }
                    }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    .help(provider == .codex ? "Codex stops when it has used this many tokens" : "A round ends when Claude Code thinks it is done and the goal is checked")
                    Button { aiming = false } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(size: 20)).help("Send as a message instead")
                }.font(.caption).foregroundStyle(WorkspaceStyle.accent).padding(.horizontal, 13).padding(.top, 7)
            }
            if !attachments.isEmpty || !additions.isEmpty { attachmentRow }
            promptField(empty: empty, waiting: waiting)
            composerControls(runtime, empty: empty, waiting: waiting)
        }
        .onChange(of: waiting) { _, now in
            guard !now else { return }
            if notice == Self.answerFirst { notice = nil }
            if store.selectedTabID == tabID { focused = true }
        }
        .background(WorkspaceStyle.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(composerBorder, lineWidth: dropping ? 1.5 : 1))
        .overlay(alignment: .top) { suggestionMenu }
        .onReceive(shelf.focus) { target in
            guard tabID == target else { return }
            draft = ComposeDrafts.text[tabID] ?? draft
            focused = true
        }
        .animation(.easeOut(duration: 0.12), value: dropping)
        // No band of its own behind it: the box stands on the panel it belongs to.
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private func promptField(empty: Bool, waiting: Bool) -> some View {
        PromptEditor(tabID: tabID, text: typed, focused: $focused,
                     placeholder: waiting || isAgent && store.runtime[tabID]?.shownState == .blocked ? "Answer above, or draft your next message…" : placeholder,
                     lines: expanded && !waiting ? 7...18 : (focusMode ? 1...10 : 2...10)) { key in
            switch key {
            case .submit: submit(); return true
            case .submitAndAdvance:
                guard !empty else { return false }
                submit(advance: true); return true
            case .up: return moveUp() == .handled
            case .down: return moveDown() == .handled
            case .tab: return accept()
            case .escape: return dismiss() == .handled
            }
        }
        .focusedValue(\.sendAndAdvance, empty ? nil : { submit(advance: true) })
        .padding(.horizontal, 14)
        .padding(.top, focusMode ? 10 : 12)
        .padding(.bottom, 8)
    }

    private func composerControls(_ runtime: TabRuntime, empty: Bool, waiting: Bool) -> some View {
        let layout = stackActions
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            chips(runtime)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipRoom = $0 }
            composerActions(runtime, canSend: !empty && !waiting).fixedSize()
        }
        .onGeometryChange(for: Bool.self) { ComposerControlsLayout.stackActions(width: $0.size.width) } action: { stackActions = $0 }
        .environment(\.chipPlain, focusMode)
        .padding(.horizontal, 9)
        .padding(.bottom, 9)
    }

    private func composerActions(_ runtime: TabRuntime, canSend: Bool) -> some View {
        HStack(spacing: 6) {
            if expanded {
                Button { resize() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                    .buttonStyle(IconButtonStyle(size: 24)).foregroundStyle(.secondary).help("Smaller message box")
            }
            Button { dictate() } label: { Image(systemName: "mic") }
                .buttonStyle(IconButtonStyle(size: 24))
                .foregroundStyle(.secondary)
                .help("Dictate into the message")
            sendOrStop(runtime, canSend: canSend)
        }
    }

    /// One place for both: it sends what is written, and stops the agent while there is nothing
    /// to send. ⌘. stops it either way.
    private func sendOrStop(_ runtime: TabRuntime, canSend: Bool) -> some View {
        let working = isAgent && runtime.statusState == .working
        let stops = Self.stops(working: working, empty: empty)
        return Button { if stops { store.interruptTurn(tabID) } else { submit() } } label: {
            Image(systemName: stops ? "stop.fill" : "arrow.up")
                .font(.system(size: stops ? 10 : 12, weight: .bold))
                .foregroundStyle(stops ? WorkspaceStyle.paper : canSend ? WorkspaceStyle.onAccent : Color.secondary)
                .frame(width: 30, height: 30)
                .background(stops ? WorkspaceStyle.ink : canSend ? WorkspaceStyle.accent : Color.primary.opacity(0.08), in: Circle())
                .opacity(stops && turning ? 0.45 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(stops ? turning : !canSend)
        .keyboardShortcut(stops ? nil : KeyboardShortcut(.return, modifiers: .command))
        .help(stops ? "Stop the agent (⌘.)" : "Send (Return) · Shift-Return for a new line" + (working ? " · ⌘. stops the agent" : ""))
        .accessibilityLabel(stops ? "Stop the agent" : "Send")
        .contextMenu {
            if !stops {
                Button("Send and Go to Next Waiting Session  ⇧⌘↩") { submit(advance: true) }.disabled(!canSend)
            }
        }
        .background {
            Button("Stop the agent") { store.interruptTurn(tabID) }.keyboardShortcut(".", modifiers: .command)
                .disabled(!working && !(isAgent && runtime.statusState == .blocked)).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        // The second click of a double click on Send must not stop what the first one started.
        .task(id: stops) {
            guard stops else { turning = false; return }
            turning = true
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { turning = false }
        }
    }

    nonisolated static func stops(working: Bool, empty: Bool) -> Bool { working && empty }

    private func resize() {
        PromptEditor.resizing { expanded.toggle() }
        focused = true
    }

    private var placeholder: String {
        if aiming { return "All tests pass and the build has no warnings…" }
        if provider == .custom { return "Type into \(name)…" }
        if provider == .shell {
            return UserDefaults.standard.string(forKey: Prefs.playAgent) == "codex" ? "Start Codex…" : "Start Claude Code…"
        }
        return model.blocks.isEmpty ? "Message \(provider.label)…" : "Ask a follow-up…"
    }

    private func chips(_ runtime: TabRuntime) -> some View {
        HStack(spacing: 6) {
            contextMenu
            if provider == .gemini, let session = store.gemini[tabID] {
                GeminiControls(session: session, modelTextWidth: controls.modelTextWidth) { pick($0, model: "default") }
                    .environment(\.chipCompact, !controls.showDetails)
            } else if provider != .custom { modelChip.environment(\.chipCompact, !controls.showModel) }
            Group {
                if provider == .codex, let settings = codex.settings[tabID] { codexModeChip(settings) }
                if provider == .claude, let mode {
                    Menu {
                        ForEach(Self.modes + (runtime.skipsPrompts ? ["bypass"] : []), id: \.self) { name in
                            Toggle(Self.modeName(name), isOn: Binding(get: { mode == name }, set: { if $0 { cycle(to: name) } }))
                        }
                    } label: { ChipLabel(text: Self.modeName(mode), icon: Self.modeIcon(mode)) }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(changingMode || runtime.hasInputDialog)
                    .help(runtime.hasInputDialog ? "Answer the open dialog before changing permissions." : "Claude Code permissions · \(Self.modeName(mode))")
                }
            }
            .environment(\.chipCompact, !controls.showDetails)
        }
    }

    private var contextMenu: some View {
        Menu {
            Button("Attach Files…", systemImage: "paperclip") { attach() }
            if GoalLimit.available(provider, remote: machine != nil) {
                Button("Work Towards a Goal", systemImage: "scope") { aiming = true; focused = true }
            }
            if canCompare {
                Button("Try with Claude and Codex", systemImage: "arrow.triangle.branch") { compare() }
                    .disabled(wordless || comparing)
            }
            if let group = store.group(containing: tabID) {
                Button("Add Project Notes", systemImage: "note.text") {
                    Task { @MainActor in
                        guard let document = await NotesDocument.readyPage(for: group), !document.text.isEmpty else {
                            if store.selectedTabID == tabID { store.showPanel(.notes) }
                            return
                        }
                        guard store.group(containing: tabID)?.id == group.id else { return }
                        shelf.add(.notes(document.text), to: tabID)
                    }
                }
            }
            if let turn = inspector.turn, turn.tabID == tabID {
                Menu("Add Turn Diff") {
                    ForEach(turn.files) { file in
                        Button(file.path) { shelf.add(.diff(path: file.path, patch: file.patch), to: tabID) }
                    }
                }
            }
            Button("Choose a Working Tree Diff…", systemImage: "plusminus") { store.showPanel(.changes) }
            Button("Browse Project Files…", systemImage: "folder") { store.showPanel(.files) }
            Divider()
            Button("Send and Go to Next Waiting Session  ⇧⌘↩", systemImage: "arrow.up.forward") { submit(advance: true) }
                .disabled(empty || waiting)
            Button(expanded ? "Smaller Message Box" : "Larger Message Box",
                   systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { resize() }
            if isAgent {
                Section(provider.label) {
                    ForEach(AgentSection.allCases) { section in
                        Button(section.label(for: provider), systemImage: section.icon) {
                            if machine == nil { agentTools = section }
                            else if draft.isEmpty { draft = "/" + section.rawValue; focused = true }
                            else { flash("Keep this draft and use /\(section.rawValue) in the remote terminal.") }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 15)).frame(width: 22, height: 24).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Add files, notes or a diff, set a goal, and open skills, MCP servers and permissions")
    }

    private var projectDirectory: String {
        store.configurationFolder(tabID)
    }

    /// The machine this session runs on, when it isn't this Mac.
    private var machine: String? { store.group(containing: tabID).flatMap { $0.isRemote ? $0.host : nil } }

    /// The session's folder there, as the project names it: "~" is that machine's home.
    private var remoteDirectory: String {
        store.tab(tabID)?.directory ?? store.group(containing: tabID)?.directory ?? "~"
    }

    // MARK: Chips

    /// The model in force: what the agent says it runs on, else the one chosen here, else the
    /// project's, else what the transcript shows, else Claude Code's own default.
    private var modelNow: String? {
        if provider == .codex, let live = codex.settings[tabID]?.model { return live }
        let own = store.tab(tabID)?.model ?? store.group(containing: tabID)?.model
        guard provider == .claude else { return own ?? model.lastModel }
        return Self.claudeModel(own: own, running: hooks.model, last: model.lastModel ?? AgentConfig.claudeDefaults().model).map(claudeModels.full)
    }

    /// "opusplan" goes from Opus to Sonnet and back by itself: it stays as it was chosen.
    static func claudeModel(own: String?, running: String?, last: String?) -> String? {
        own == "opusplan" ? own : running ?? chosen(own) ?? last
    }

    /// The effort in force, in the same order.
    private var effortNow: String {
        if provider == .codex { return codexEffortNow }
        let model = modelNow, defaults = AgentConfig.claudeDefaults()
        let own = defaults.forcedEffort ?? store.tab(tabID)?.effort ?? store.group(containing: tabID)?.effort ?? defaults.savedEffort(for: model)
        return Self.claudeEffort(own: own, running: hooks.effort, model: model)
    }

    /// "auto" is the model's own default, which nobody chose.
    static func claudeEffort(own: String?, running: String?, model: String?) -> String {
        let own = chosen(own)
        guard let running else { return own ?? "auto" }
        return own == nil && running == AgentConfig.defaultEffort(of: model) ? "auto" : running
    }

    /// Codex's effort: what the running thread says, else what was chosen here or for the project.
    /// "auto" is the model's own default, which nobody chose.
    private var codexEffortNow: String {
        let own = Self.chosen(store.tab(tabID)?.effort) ?? Self.chosen(store.group(containing: tabID)?.effort)
        guard let live = codex.settings[tabID]?.effort else { return own ?? "auto" }
        return own == nil && live == codexModel?.defaultEffort ? "auto" : live
    }

    /// A saved model or effort that names one; nil for the words that leave it to the agent.
    private static func chosen(_ name: String?) -> String? {
        name.flatMap { ["", "default", "auto"].contains($0) ? nil : $0 }
    }

    /// The Codex model in force, from Codex's own list; its default when none is chosen.
    private var codexModel: CodexModels.Model? {
        let list = CodexModels.list(), id = modelNow
        return id.map { id in list.first { $0.id == id } } ?? list.first(where: \.isDefault)
    }

    /// The levels the model in force takes. Codex's differ from one model to the next.
    private var effortLevels: [String] {
        guard provider == .codex else { return Self.efforts }
        let levels = codexModel?.efforts ?? []
        return ["auto"] + (levels.isEmpty ? ["low", "medium", "high"] : levels)
    }

    /// Agent and model in one menu: Claude Code's models under its mark, Codex's under OpenAI's.
    /// Picking a model of the other agent switches the session to it.
    private var modelChip: some View {
        let current = modelNow
        let codexModels = CodexModels.list()
        let title = isAgent ? (current.map { provider == .codex ? Self.codexName($0, in: codexModels) : TranscriptPanel.shortModel($0) } ?? (provider == .codex ? (codexModels.first { $0.isDefault }?.name ?? "Model") : "Model")) : "Choose agent"
        let combined = isAgent && provider != .gemini
        let level = combined ? Self.effortName(effortNow).replacingOccurrences(of: " effort", with: "") : ""
        return Menu {
            if combined {
                Menu("Reasoning effort · \(level)") {
                    ForEach(effortLevels, id: \.self) { effort in
                        Toggle(Self.effortName(effort), isOn: Binding(get: { effortNow == effort }, set: { if $0 { pickEffort(effort) } }))
                    }
                }
                Divider()
            }
            Section {
                let listed = claudeModels.list + (provider == .claude ? (current.map { claudeModels.list.contains($0) ? [] : [$0] } ?? []) : [])
                ForEach(listed, id: \.self) { id in
                    Toggle(isOn: Binding(get: { provider == .claude && (current == id || (id == "default" && current == nil)) }, set: { if $0 { pick(.claude, model: id) } })) {
                        Text(id == "default" ? "Default" : id)
                    }
                }
            } header: {
                Label { Text("Claude Code") } icon: { if let image = ProviderLogo.image(for: .claude) { Image(nsImage: image) } }
            }
            Section {
                if codexModels.isEmpty {
                    Toggle(isOn: Binding(get: { provider == .codex && current == nil }, set: { if $0 { pick(.codex, model: "default") } })) { Text("Default") }
                    Text("Loading the model list…")
                } else {
                    ForEach(codexModels, id: \.id) { model in
                        Toggle(isOn: Binding(get: { provider == .codex && (current == model.id || (model.isDefault && current == nil)) }, set: { if $0 { pick(.codex, model: model.id) } })) {
                            Text(model.name)
                        }
                    }
                }
            } header: {
                Label { Text("Codex") } icon: { if let image = ProviderLogo.image(for: .codex) { Image(nsImage: image) } }
            }
            if machine == nil {
                Section("Gemini") {
                    Button("Gemini CLI default") { pick(.gemini, model: "default") }
                }
            }
        } label: {
            // Plain, like the other chips; the marks live in the menu.
            ChipLabel(text: combined ? title + " · " + level : title, icon: "sparkle",
                      logo: isAgent ? ProviderLogo.image(for: provider) : nil, maxTextWidth: controls.modelTextWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        // Named here too: in a narrow session the chip is its mark alone.
        .help(isAgent ? "\(title): agent and model for this session. A model of the other agent switches the session to it." : "Choose an agent and model for this session.")
    }

    private static func codexName(_ id: String, in models: [CodexModels.Model]) -> String {
        models.first { $0.id == id }?.name ?? id
    }

    /// A model of the session's own agent is set live (Claude Code's /model; Codex resumes its
    /// thread with the model); a model of the other agent switches the session to that agent.
    private func pick(_ agent: SessionProvider, model id: String) {
        let model: String? = id == "default" ? nil : id
        let runtime = store.runtime[tabID], up = runtime.map { !$0.exited } ?? false && !store.agentIsGone(tabID)
        guard agent == provider else {
            // The other agent, once this one's turn is over: what it hasn't seen goes along.
            switching.change(tabID, to: .init(agent: agent, model: model), in: store)
            return
        }
        // Back to the one it has, while the other was waiting for the end of the turn.
        switching.stay(tabID)
        if agent == .claude, up { pickModel(id); return }
        if agent == .codex, up, switching.setCodexModel(model, for: tabID, in: store) { return }
        if !up, agent != .gemini {
            store.updateTab(tabID) { $0.model = agent == .claude ? id : model }
            flash("Used when \(agent.label) starts")
            return
        }
        switching.change(tabID, to: .init(agent: agent, model: model), in: store)
    }

    /// How far an agent that is starting has come.
    enum Start: Equatable { case waiting, ready, asks, failed(String) }

    /// Read off the session's state and the last lines of its screen. `starting` is omux still
    /// bringing the agent up, before its command is typed.
    static func start(of rt: TabRuntime, screen: [String], starting: Bool) -> Start {
        if rt.statusState == .error { return .failed(rt.statusDetail ?? "see the terminal") }
        if rt.exited { return .waiting }
        if Store.asksFirst(screen, provider: rt.provider ?? .claude) { return .asks }
        if TranscriptPanel.takesInput(rt) { return .ready }
        let prompt = rt.provider == .codex ? Store.showsCodexComposer(screen) : ClaudeScreen.showsPrompt(screen)
        return !starting && prompt ? .ready : .waiting
    }

    /// Codex's permissions and plan mode, set on the running thread.
    private func codexModeChip(_ settings: CodexSettings) -> some View {
        Menu {
            Section("Permissions") {
                ForEach(CodexSettings.Permission.choices, id: \.self) { choice in
                    Toggle(choice.detail, isOn: Binding(get: { settings.permission == choice }, set: { if $0 { pickPermission(choice) } }))
                }
                if settings.permission == .custom { Toggle(CodexSettings.Permission.custom.detail, isOn: .constant(true)).disabled(true) }
            }
            Section {
                Toggle("Plan mode", isOn: Binding(get: { settings.plan }, set: { updateCodex(settings.planUpdate($0)) }))
            }
        } label: {
            let active = codex.activePermissions[tabID] ?? settings.permission
            ChipLabel(text: settings.plan ? "Plan" : active.label, icon: settings.plan ? Self.modeIcon("plan") : active.icon)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Next turn · \(settings.permission.label). A running turn keeps its current permissions.")
    }

    private func pickPermission(_ choice: CodexSettings.Permission) {
        guard let update = choice.update else { return }
        if choice == .full {
            let alert = NSAlert()
            alert.messageText = "Give Codex full access in \(name)?"
            alert.informativeText = "It will run commands and edit any file on \(machine ?? "this Mac") without a sandbox and without asking, with network access."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Full Access")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.keyEquivalent = ""
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        updateCodex(update)
    }

    /// The chip follows once Codex confirms the change.
    private func updateCodex(_ change: [String: Any]) {
        let working = store.runtime[tabID]?.statusState == .working
        Task { @MainActor in
            do {
                try await codex.update(tabID, change)
                if working, change["permissions"] == nil { flash("Counts from the next turn") }
            } catch { flash("Codex didn't take it: \(error.localizedDescription)") }
        }
    }

    private func flash(_ text: String) { PromptDelivery.shared.flash(text, tabID) }

    /// Remembered on the session, so it holds across restarts and is passed when the session starts.
    /// "default" too: with nothing remembered, it would be the project's.
    private func pickModel(_ id: String) {
        let before = store.tab(tabID)?.model
        store.updateTab(tabID) { $0.model = id }
        hooks.chose("/model")
        change("/model", to: id, called: id == "default" ? "the default model" : id) { $0.model = before }
    }

    private func change(_ command: String, to value: String, called name: String, undo: @escaping (inout TabItem) -> Void) {
        switching.set(.init(command: command, value: value, name: name, undo: undo), for: tabID, in: store)
    }

    private func pickEffort(_ level: String) {
        let before = store.tab(tabID)?.effort
        store.updateTab(tabID) { $0.effort = level == "auto" && provider == .codex ? nil : level }
        hooks.chose("/effort")
        if provider == .codex {
            // A stopped session takes it when it starts.
            guard codex.settings[tabID] != nil else { flash("Used when Codex starts"); return }
            // Codex has no "auto" to go back to: the project's level, else the model's default.
            let project = Self.chosen(store.group(containing: tabID)?.effort)
            if let effort = level == "auto" ? project ?? codexModel?.defaultEffort : level { updateCodex(["effort": effort]) }
            return
        }
        guard store.runtime[tabID].map({ !$0.exited }) ?? false, !store.agentIsGone(tabID) else {
            flash("Used when \(provider.label) starts")
            return
        }
        change("/effort", to: level, called: Self.effortName(level).lowercased()) { $0.effort = before }
    }

    /// "auto" → "Auto effort", "xhigh" → "X-high effort".
    static func effortName(_ level: String) -> String {
        (level == "xhigh" ? "X-high" : level.prefix(1).uppercased() + level.dropFirst()) + " effort"
    }

    static func modeName(_ mode: String) -> String {
        switch mode {
        case "default": "Ask first"
        case "accept edits": "Accept edits"
        case "plan": "Plan"
        case "auto": "Auto mode"
        case "bypass": "Skip prompts"
        default: mode.prefix(1).uppercased() + mode.dropFirst()
        }
    }

    static func modeIcon(_ mode: String) -> String {
        switch mode {
        case "accept edits": "pencil"
        case "plan": "list.bullet"
        case "auto": "bolt.fill"
        case "bypass": "shield.slash"
        default: "hand.raised"
        }
    }

    // MARK: The queue

    /// Prompts sent while the agent works wait here, on top of the box they were typed in,
    /// until it takes them.
    ///
    /// Always here while the agent runs, and never in the conversation: a message that changed
    /// places with every state of its turn was on both, or on neither for a moment.
    static func holdsQueue(_ runtime: TabRuntime) -> Bool { !runtime.exited }

    @ViewBuilder private func queueShelf(_ runtime: TabRuntime) -> some View {
        let items = Self.holdsQueue(runtime) ? model.blocks.filter(\.inQueue) : []
        if !items.isEmpty {
            // Claude Code's queue can be changed while it works, and Gemini's is omux's own; Codex
            // reads what it was sent on its own.
            let gemini = provider == .gemini ? store.gemini[tabID] : nil
            let editable = gemini != nil || (provider == .claude && runtime.statusState == .working)
            VStack(spacing: 1) {
                HStack(spacing: 8) {
                    Text("Queued · \(items.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(queueNote(runtime))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if editable, items.contains(where: { $0.pending == .queued }) {
                        Button("Send now") { _ = onQueue("now", items[0].id) }
                            .buttonStyle(PromptButtonStyle(.secondary, .row))
                            .help(gemini == nil ? "Interrupt the turn and send the queue now (⌃X ⌃S)" : "Interrupt the turn and send the queue now")
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .frame(height: 24)
                ForEach(Array(items.enumerated()), id: \.element.id) { index, block in
                    QueueRow(number: index + 1, text: block.text.isEmpty ? "Image" : block.text, first: index == 0, last: index == items.count - 1,
                             editable: editable && block.pending == .queued) { action in
                        if action == "edit" {
                            // Back into the box to be changed; sending it queues it again.
                            // Its images come back with it, as paths the box turns into attachments.
                            let text = gemini?.queued(block.id) ?? model.sentText(block.id) ?? block.text
                            guard onQueue("remove", block.id) else { return }
                            let words = SessionTranscript.ownWords(text)
                            draft = draft.isEmpty ? words : draft + "\n" + words
                            focused = true
                        } else {
                            _ = onQueue(action, block.id)
                        }
                    }
                }
            }
            .padding(4)
            Hairline()
        }
    }

    /// When what waits is read.
    private func queueNote(_ runtime: TabRuntime) -> String {
        if notice == PromptDelivery.holding { return "goes out once you’ve answered" }
        guard runtime.statusState == .working || runtime.statusState == .blocked else { return "on its way" }
        let codex = CodexManager.shared
        return provider == .claude || provider == .codex && codex.canSend(tabID) && !codex.holdsMessages(tabID) ? "read after the running step, in order" : "sent when the turn ends"
    }

    // MARK: Suggestions

    /// Over the conversation, standing on the box. Inside the box it made it jump with each
    /// letter, from three lines to fourteen and back.
    private var suggestionMenu: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            if !suggestions.isEmpty {
                suggestionList
                    .background(WorkspaceStyle.raised, in: shape)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(WorkspaceStyle.stroke).allowsHitTesting(false))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 3)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.1), value: suggestions.isEmpty)
        .alignmentGuide(.top) { $0[.bottom] + 6 }
    }

    private var suggestionList: some View {
        VStack(spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 8) {
                    Text(item.title).font(.system(size: 12, design: item.insert.hasPrefix("/") ? .default : .monospaced)).lineLimit(1)
                    Text(item.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(index == selected ? Color.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { selected = index; _ = accept() }
            }
        }
        .padding(4)
    }

    /// The commands `query` can stand for. The one it spells out comes first, so that Return
    /// runs the command as typed and not a longer one it is part of.
    static func commands(_ items: [CommandIndex.Command], matching query: String) -> [CommandIndex.Command] {
        let found = items.filter { query.isEmpty || $0.name.lowercased().contains(query) }
        guard let exact = found.firstIndex(where: { $0.name.lowercased() == query }) else { return found }
        return [found[exact]] + found[..<exact] + found[(exact + 1)...]
    }

    /// Whether Return takes the suggestion: not when it is what was typed already, which is sent.
    static func completes(_ item: Suggestion, token: String) -> Bool {
        item.insert != token
    }

    private func refreshSuggestions() {
        let token = token
        if isAgent, token.hasPrefix("/"), draft == token {
            let query = token.dropFirst().lowercased()
            var items = commands.items
            if provider == .gemini, let live = store.gemini[tabID] {
                var names = Set(items.map(\.name))
                for command in live.commands where names.insert(command.id).inserted {
                    items.append(.init(name: command.id, detail: command.detail))
                }
            }
            suggestions = Self.commands(items, matching: query)
                .prefix(8)
                .map { Suggestion(id: "/" + $0.name, title: "/" + $0.name, detail: $0.detail, insert: "/" + $0.name) }
        } else if provider == .codex, token.hasPrefix("$"), machine == nil {
            suggestions = codexSkills.filter { $0.lowercased().hasPrefix(token.lowercased()) }.prefix(8)
                .map { Suggestion(id: $0, title: $0, detail: "Codex skill", insert: $0) }
        } else if isAgent, token.hasPrefix("@"), token.count >= 2, let files {
            let query = String(token.dropFirst())
            suggestions = files.search(query, limit: 8).map { Suggestion(id: "@" + $0, title: ($0 as NSString).lastPathComponent, detail: $0, insert: "@" + $0) }
        } else {
            suggestions = []
        }
        selected = 0
    }

    private func accept() -> Bool {
        guard suggestions.indices.contains(selected) else { return false }
        let item = suggestions[selected]
        draft = String(draft.dropLast(token.count)) + item.insert + " "
        suggestions = []
        return true
    }

    private func moveUp() -> KeyPress.Result {
        if !suggestions.isEmpty { selected = max(0, selected - 1); return .handled }
        guard !model.history.isEmpty, draft.isEmpty || historyIndex != nil else { return .ignored }
        let index = (historyIndex ?? model.history.count) - 1
        guard index >= 0 else { return .handled }
        draft = model.history[index]
        PastedText.remember(draft)
        DispatchQueue.main.async { historyIndex = index }
        return .handled
    }

    private func moveDown() -> KeyPress.Result {
        if !suggestions.isEmpty { selected = min(suggestions.count - 1, selected + 1); return .handled }
        guard let current = historyIndex else { return .ignored }
        let index = current + 1
        if index >= model.history.count { draft = ""; DispatchQueue.main.async { historyIndex = nil } }
        else { draft = model.history[index]; DispatchQueue.main.async { historyIndex = index } }
        return .handled
    }

    /// Escape closes the suggestions if any; otherwise it interrupts the agent, like the stop button.
    private func dismiss() -> KeyPress.Result {
        if !suggestions.isEmpty { suggestions = []; return .handled }
        if GoBackDesk.shared.cancel(tabID) { return .handled }
        guard isAgent, store.runtime[tabID]?.statusState == .working else { return .ignored }
        store.interruptTurn(tabID)
        return .handled
    }

    private func submit() { submit(advance: false) }

    /// The message as it is sent. Attached files go after the text as paths, the way a drop onto
    /// the terminal lands.
    static func message(_ draft: String, files: [String], context: [PromptContext]) -> String {
        let quoted = files.map { $0.contains(" ") ? "\"\($0)\"" : $0 }
        let text = quoted.isEmpty ? draft : (draft.trimmingCharacters(in: .whitespacesAndNewlines) + " " + quoted.joined(separator: " ")).trimmingCharacters(in: .whitespaces)
        return PromptContext.message(text, with: context)
    }

    /// Has the agent work until the draft is true.
    private func aim() {
        let original = draft
        let text = Self.message(original, files: attachments.map(\.path), context: additions).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let command = GoalLimit.command(text) else {
            notice = text.isEmpty ? nil : "Keep the goal under \(GoalLimit.mostCharacters) characters and say what should be true at the end."
            return
        }
        notice = nil
        func taken() {
            aiming = false
            if draft == original { draft = "" }
            ComposeDrafts.attachments[tabID] = nil
            attachments = []
            shelf.clear(tabID)
        }
        if provider == .claude {
            guard send(command, false, true) else { return }
            ClaudeHooks.shared.link(tabID).goal = .init(limit: goalRounds)
            taken()
            return
        }
        let budget = goalTokens > 0 ? goalTokens : nil
        Task {
            if !codex.canSend(tabID) {
                notice = "Starting Codex…"
                store.start(tabID)
                for _ in 0..<120 where !codex.canSend(tabID) { try? await Task.sleep(for: .milliseconds(500)) }
            }
            do {
                try await codex.setGoal(text, budget: budget, tabID: tabID)
                notice = nil
                taken()
            } catch { notice = error.localizedDescription }
        }
    }

    /// Gives the draft to Claude Code and Codex at once, each in a worktree of its own. The draft
    /// stays until both have been started.
    private func compare() {
        let text = draft
        let message = Self.message(text, files: attachments.map(\.path), context: additions)
        guard !comparing, SessionToolRules.validPrompt(message) else { notice = "Write the task first, in plain words."; return }
        comparing = true
        notice = nil
        Task {
            let result = await store.compareAgents(message, from: tabID)
            comparing = false
            if let problem = result.problem { notice = problem }
            guard result.started else { return }
            if draft == text { draft = "" }
            ComposeDrafts.attachments[tabID] = nil
            attachments = []
            shelf.clear(tabID)
        }
    }

    /// A Return shortcut can arrive before the editor finishes changing tabs.
    /// Space on a keyboard-focused Send button has no text view as responder.
    static func canSubmit(tabID: UUID, foreground: UUID?, editor: PromptTextView?, event: NSEvent?) -> Bool {
        guard editor?.hasMarkedText() != true, editor?.composing != true else { return false }
        guard let event, event.type == .keyDown else { return true }
        guard foreground == tabID, !event.isARepeat else { return false }
        if event.keyCode == 36 || event.keyCode == 76 || editor != nil {
            return editor?.ownerID == tabID
        }
        return true
    }

    private func submit(advance: Bool) {
        guard Self.canSubmit(tabID: tabID, foreground: store.selectedTabID,
                             editor: NSApp.keyWindow?.firstResponder as? PromptTextView,
                             event: NSApp.currentEvent) else { return }
        if waiting {
            if !empty { notice = Self.answerFirst }
            return
        }
        // One behind the other: the files of the last message are still being copied.
        guard !ComposeDrafts.copying.contains(tabID) else { return }
        // Handle settings before building a prompt from attachments or the selected context.
        if isAgent, machine == nil, let section = AgentSection.command(draft) {
            draft = ""
            suggestions = []
            agentTools = section
            return
        }
        if suggestions.indices.contains(selected), Self.completes(suggestions[selected], token: token), accept() { return }
        suggestions = []
        if aiming { aim(); return }
        let draft = draft
        let context = additions
        if !context.isEmpty, wordless { return }
        func message(_ paths: [String]) -> String { Self.message(draft, files: paths, context: context) }
        // An agent on another machine can't read a file on this one: what is attached is
        // copied there first, and it is the copy's path that goes into the prompt.
        if let machine, !attachments.isEmpty {
            copy(attachments, to: machine) { paths in send(message(paths), advance, true) } failed: {
                ComposeDrafts.giveBack(draft, to: tabID)
                for item in context { shelf.add(item, to: tabID) }
            }
            return
        }
        let text = message(attachments.map(\.path))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // The panel clears the draft, attachments included, once the message went out; that
        // may be now, or once the agent is up or a dialog answered.
        _ = send(text, advance, false)
    }

    /// The message leaves the box at once, as every other does, and comes back when a file
    /// couldn't be copied or `send` turns it away.
    private func copy(_ files: [URL], to machine: String, send: @escaping ([String]) -> Bool, failed: @escaping () -> Void) {
        let id = tabID, delivery = PromptDelivery.shared
        let copying = "Copying \(files.count == 1 ? files[0].lastPathComponent : "\(files.count) files") to \(machine)…"
        func back() {
            ComposeDrafts.attachments[id] = files + (ComposeDrafts.attachments[id] ?? []).filter { !files.contains($0) }
            failed()
        }
        ComposeDrafts.copying.insert(id)
        ComposeDrafts.text[id] = ""
        ComposeDrafts.attachments[id] = nil
        shelf.clear(id)
        ComposeDrafts.version += 1
        delivery.say(copying, id, lasts: true)
        Task {
            var paths: [String] = []
            for file in files {
                guard let path = await RemoteMachines.upload(file, to: machine) else { break }
                paths.append(path)
            }
            ComposeDrafts.copying.remove(id)
            if delivery.notice(id) == copying { delivery.say(nil, id) }
            if paths.count == files.count {
                if !send(paths) { back() }
                return
            }
            back()
            Notices.shared.post("Couldn't send \(files[paths.count].lastPathComponent) to \(machine)", detail: "The message is back in the box. Check the connection and try again.", isError: true)
        }
    }

    private func saveSoon() {
        saveWork?.cancel()
        let work = DispatchWorkItem { ComposeDrafts.save() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// macOS dictation into the field.
    private func dictate() {
        focused = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
        }
    }

    // MARK: Attachments

    /// Attached files as chips above the field: a thumbnail for an image, an icon for the rest.
    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(additions) { item in
                    HStack(spacing: 5) {
                        Image(systemName: "text.alignleft")
                        Text(item.label).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
                        Button { shelf.remove(item, from: tabID) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).help("Remove from draft")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Palette.done.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                    .help(String(item.body.prefix(400)))
                }
                ForEach(attachments, id: \.self) { url in
                    AttachmentChip(url: url) { remove(url) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
        }
    }

    /// Picks files and attaches them, the way a drop onto the terminal does.
    private func attach() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    /// ⌘V: files copied in Finder attach by path; an image with no text alongside attaches as
    /// a PNG. Text is left to the field. True when the paste was taken here.
    static func pasteFiles(_ add: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let pasteboard = NSPasteboard.general
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            add(urls)
            return true
        }
        guard pasteboard.string(forType: .string) == nil else { return false }
        let types = pasteboard.types ?? []
        guard let type = [NSPasteboard.PasteboardType.png, .tiff].first(where: types.contains)
                ?? types.first(where: { UTType($0.rawValue)?.conforms(to: .image) == true }),
              let data = pasteboard.data(forType: type) else { return false }
        let kind = UTType(type.rawValue) ?? .image
        DispatchQueue.global(qos: .userInitiated).async {
            guard let url = try? savePNG(data, type: kind) else { return }
            Task { @MainActor in add([url]) }
        }
        return true
    }

    /// Pasted or dropped items: files by their path, images saved as PNG off the main thread.
    static func take(_ providers: [NSItemProvider], add: @escaping @MainActor ([URL]) -> Void) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                    let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    guard let url else { return }
                    Task { @MainActor in add([url]) }
                }
            } else if let type = [UTType.png, UTType.tiff, UTType.image].first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) {
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                    guard let data, let url = try? savePNG(data, type: type) else { return }
                    Task { @MainActor in add([url]) }
                }
            }
        }
    }

    /// Writes image data as a PNG under the temporary folder. PNG bytes go straight to disk;
    /// anything else is converted first. Runs on the provider's queue, not the main thread.
    nonisolated private static func savePNG(_ data: Data, type: UTType) throws -> URL {
        let png: Data
        if type == .png {
            png = data
        } else {
            guard let rep = NSBitmapImageRep(data: data) ?? NSImage(data: data).flatMap({ $0.tiffRepresentation }).flatMap({ NSBitmapImageRep(data: $0) }),
                  let converted = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            png = converted
        }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("omux-paste", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("image-\(UUID().uuidString).png")
        try png.write(to: url, options: .atomic)
        return url
    }

    /// Whether the text could hold a path to an image: a slash, and an image's extension after
    /// a dot. Asked on every key, so it goes through the bytes once and no further.
    static func mayNameImage(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            guard bytes.contains(UInt8(ascii: "/")) else { return false }
            return bytes.indices.contains { dot in
                bytes[dot] == UInt8(ascii: ".") && imageExtensions.contains { name in
                    // Setting the bit that tells the cases of a letter apart.
                    dot + name.count < bytes.count && name.indices.allSatisfy { bytes[dot + 1 + $0] | 0x20 == name[$0] }
                }
            }
        }
    }
    private static let imageExtensions = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tif"].map { Array($0.utf8) }
    private static let imagePath = try! NSRegularExpression(pattern: #"(?:"((?:/|~/)[^"\n]+\.(?:png|jpe?g|gif|webp|heic|tiff?))"|((?:/|~/)\S+\.(?:png|jpe?g|gif|webp|heic|tiff?)))"#, options: .caseInsensitive)

    /// Absolute paths to image files that exist, pulled out of the text: the rest, and the files.
    static func imagePaths(in text: String) -> (String, [URL])? {
        guard mayNameImage(text) else { return nil }
        var out = text
        var urls: [URL] = []
        for match in imagePath.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let quoted = Range(match.range(at: 1), in: text).map { String(text[$0]) }
            guard let path = quoted ?? Range(match.range(at: 2), in: text).map({ String(text[$0]) }) else { continue }
            let full = (path as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: full), UTType(filenameExtension: (full as NSString).pathExtension)?.conforms(to: .image) == true,
                  let whole = Range(match.range, in: out) else { continue }
            urls.insert(URL(fileURLWithPath: full), at: 0)
            out.removeSubrange(whole)
        }
        guard !urls.isEmpty else { return nil }
        return (out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression), urls)
    }

    private func add(_ urls: [URL]) {
        PromptEditor.resizing { for url in urls where !attachments.contains(url) { attachments.append(url) } }
        ComposeDrafts.attachments[tabID] = attachments
        saveSoon()
        focused = true
    }

    private func remove(_ url: URL) {
        PromptEditor.resizing { attachments.removeAll { $0 == url } }
        ComposeDrafts.attachments[tabID] = attachments.isEmpty ? nil : attachments
        saveSoon()
    }

    // MARK: Mode

    /// Wait for each confirmed footer change before sending the next Shift-Tab.
    /// A slow redraw must never turn one choice into a second key press.
    private func cycle(to target: String) {
        guard !changingMode, target != mode, !store.inputDialogOpen(tabID) else { return }
        changingMode = true
        Task { @MainActor in
            defer { changingMode = false }
            var seen = Set<String>()
            for _ in 0..<Self.modes.count {
                guard let before = readMode(force: true), seen.insert(before).inserted,
                      !store.inputDialogOpen(tabID) else { break }
                if before == target { return }
                store.sendKeys("\u{1b}[Z", to: tabID)
                for _ in 0..<12 {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !store.inputDialogOpen(tabID) else { break }
                    guard let current = readMode(force: true), current != before else { continue }
                    if current == target { return }
                    break
                }
            }
            flash("Claude couldn’t confirm \(Self.modeName(target)). Check the terminal with ⌥⌘P.")
        }
    }

    @discardableResult
    private func readMode(force: Bool = false) -> String? {
        guard provider == .claude, !(store.runtime[tabID]?.exited ?? true) else {
            modeRead.key = nil
            if mode != nil { mode = nil }
            return nil
        }
        let output = store.outputGeneration(tabID)
        if !force, mode != nil, let output, output == modeRead.key { return mode }
        modeRead.key = output
        guard let found = ClaudeScreen.permissionMode(store.screenLines(tabID, count: 10)) else { return nil }
        if mode != found { mode = found }
        if found == "bypass" { store.update(tabID) { $0.skipsPrompts = true } }
        return found
    }
}

// MARK: - Indexes

/// Slash commands for the compose box: the agent's built-ins plus the user's and project's own.
struct CommandIndex {
    struct Command { let name: String; let detail: String }
    var items: [Command] = []

    static let claude: [Command] = [
        .init(name: "mcp", detail: "MCP servers · overview here"), .init(name: "plugins", detail: "Installed plugins · overview here"),
        .init(name: "skills", detail: "Skills · overview here"), .init(name: "agents", detail: "Custom agents · overview here"),
        .init(name: "hooks", detail: "Hooks · overview here"), .init(name: "permissions", detail: "Allowed and denied tools · overview here"),
        .init(name: "commands", detail: "Custom commands · overview here"), .init(name: "status", detail: "Version and account · overview here"),
        .init(name: "clear", detail: "Start a fresh conversation"), .init(name: "compact", detail: "Summarize the conversation to free context"),
        .init(name: "config", detail: "Settings · opens in the terminal"), .init(name: "cost", detail: "Token usage and cost"), .init(name: "doctor", detail: "Check the installation"),
        .init(name: "help", detail: "Commands and shortcuts"), .init(name: "init", detail: "Write a CLAUDE.md for the project"),
        .init(name: "memory", detail: "Edit memory files"), .init(name: "model", detail: "Choose the model"), .init(name: "effort", detail: "Thinking effort"),
        .init(name: "plan", detail: "Plan before editing"), .init(name: "review", detail: "Review a pull request"),
        .init(name: "resume", detail: "Resume a conversation"), .init(name: "rewind", detail: "Go back to an earlier message"),
        .init(name: "context", detail: "What's in the context window"), .init(name: "usage", detail: "Plan limits"),
        .init(name: "remote-control", detail: "Continue this session from claude.ai or your phone"),
        .init(name: "add-dir", detail: "Let the agent work in another folder too"), .init(name: "fast", detail: "Faster output, on or off"),
        .init(name: "code-review", detail: "Review the current changes for bugs"), .init(name: "security-review", detail: "Security review of the pending changes"),
        .init(name: "simplify", detail: "Clean up the changed code"), .init(name: "diff", detail: "Changes in the working tree · opens in the terminal"),
        .init(name: "goal", detail: "Keep working until a condition is met"), .init(name: "btw", detail: "Ask a side question · answered in the terminal"),
        .init(name: "branch", detail: "Go on in a copy of the conversation"), .init(name: "rename", detail: "Rename the conversation"),
        .init(name: "recap", detail: "One-line summary of the conversation"),
        .init(name: "loop", detail: "Repeat a prompt or command on an interval"), .init(name: "schedule", detail: "Scheduled cloud agents"),
        .init(name: "output-style", detail: "How replies are written · opens in the terminal"), .init(name: "export", detail: "Save the conversation · opens in the terminal"),
        .init(name: "tasks", detail: "Background tasks · opens in the terminal"),
        .init(name: "ide", detail: "Connect an editor · opens in the terminal"), .init(name: "statusline", detail: "Set up the status line"),
        .init(name: "terminal-setup", detail: "Key bindings for the terminal"),
        .init(name: "release-notes", detail: "What's new in Claude Code"), .init(name: "feedback", detail: "Send feedback to Anthropic"),
        .init(name: "upgrade", detail: "Change plan"), .init(name: "login", detail: "Sign in · opens in the terminal"), .init(name: "logout", detail: "Sign out"),
    ] + machines
    static let codex: [Command] = [
        .init(name: "plugins", detail: "Installed plugins · overview here"), .init(name: "agents", detail: "Custom agents · overview here"),
        .init(name: "mcp", detail: "MCP servers · overview here"), .init(name: "skills", detail: "Skills · overview here"),
        .init(name: "hooks", detail: "Hooks · overview here"), .init(name: "permissions", detail: "Approvals and sandbox · overview here"),
        .init(name: "model", detail: "Choose the model and reasoning"), .init(name: "review", detail: "Review changes"),
        .init(name: "new", detail: "Start a new thread"), .init(name: "init", detail: "Write an AGENTS.md"), .init(name: "compact", detail: "Summarize the thread"),
        .init(name: "diff", detail: "Show the diff"), .init(name: "status", detail: "Session status"),
        .init(name: "quit", detail: "Exit Codex"),
    ] + machines
    /// omux's own, about the machines projects run on; they never reach the agent.
    static let machines: [Command] = [
        .init(name: "machines", detail: "Machines projects run on · overview here"),
        .init(name: "machine", detail: "How this session's machine is · overview here"),
        .init(name: "remote", detail: "New project on another machine: /remote devbox ~/code/app"),
    ]

    mutating func load(provider: SessionProvider, project: String, local: Bool = true) {
        var list = provider == .codex ? Self.codex : provider == .claude ? Self.claude : []
        guard local else { items = list; return }
        if provider == .gemini {
            items = AgentSection.allCases.map { Command(name: $0 == .plugins ? "extensions" : $0.rawValue, detail: $0.label + " · Gemini") } + Self.machines
            return
        }
        guard provider == .claude else { items = list; return }
        let home = NSHomeDirectory()
        for (root, label) in [("\(home)/.claude/commands", "user command"), ("\(project)/.claude/commands", "project command")] {
            for name in Self.markdownNames(in: root) { list.append(.init(name: name, detail: label)) }
        }
        for (root, label) in [("\(home)/.claude/skills", "skill"), ("\(project)/.claude/skills", "project skill")] {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for name in names.sorted() where FileManager.default.fileExists(atPath: "\(root)/\(name)/SKILL.md") {
                list.append(.init(name: name, detail: label))
            }
        }
        list += Self.pluginCommands(project: project)
        var seen: Set<String> = []
        items = list.filter { seen.insert($0.name).inserted }
    }

    /// Commands and skills of installed plugins, as Claude Code names them: "plugin:command".
    /// A plugin installed for one project counts only in that project.
    static func pluginCommands(project: String, registry: String = NSHomeDirectory() + "/.claude/plugins/installed_plugins.json") -> [Command] {
        var found: [Command] = []
        for plugin in AgentConfig.installedPlugins(project: project, registry: registry) where plugin.enabled && !plugin.path.isEmpty {
            let path = plugin.path
            for name in markdownNames(in: path + "/commands") {
                found.append(.init(name: "\(plugin.name):\(name)", detail: "\(plugin.name) plugin"))
            }
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: path + "/skills")) ?? []).sorted()
            where FileManager.default.fileExists(atPath: "\(path)/skills/\(name)/SKILL.md") {
                found.append(.init(name: "\(plugin.name):\(name)", detail: "\(plugin.name) plugin skill"))
            }
        }
        return found
    }

    private static func markdownNames(in root: String) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: root) else { return [] }
        var names: [String] = []
        for case let path as String in enumerator where path.hasSuffix(".md") {
            names.append(String(path.dropLast(3)).replacingOccurrences(of: "/", with: ":"))
        }
        return names.sorted()
    }
}

/// A project's files, for @ mentions: walked once in the background, hidden and build folders
/// skipped, shared by every compose box on the project and refreshed when it gets old.
final class FileIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    private var loadedAt: Date?
    private var loading = false
    let root: String

    private static var indexes: [String: FileIndex] = [:]
    private static let registry = NSLock()
    private static let skipped: Set<String> = ["node_modules", ".git", ".build", "build", "dist", ".next", "target", "DerivedData", "Pods", ".worktrees", "vendor", ".venv", "venv", "__pycache__"]
    private static let maxAge: TimeInterval = 120

    /// The machine the folder is on, when it isn't this Mac.
    let host: String?

    private init(root: String, host: String? = nil) { self.root = root; self.host = host }

    static func shared(for root: String, host: String? = nil) -> FileIndex {
        registry.lock(); defer { registry.unlock() }
        let key = host.map { $0 + ":" + root } ?? root
        let index = indexes[key] ?? FileIndex(root: root, host: host)
        indexes[key] = index
        index.refreshIfStale()
        return index
    }

    private func refreshIfStale() {
        lock.lock()
        let stale = loadedAt.map { Date().timeIntervalSince($0) > Self.maxAge } ?? true
        guard stale, !loading else { lock.unlock(); return }
        loading = true
        lock.unlock()
        let root = root
        if let host {
            // A folder on another machine is listed there, in one go.
            Task.detached { [self] in
                let found = await RemoteMachines.files(on: host, in: root)
                take(found)
            }
            return
        }
        DispatchQueue.global(qos: .utility).async { [self] in
            var found: [String] = []
            let url = URL(fileURLWithPath: root)
            if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for case let file as URL in enumerator {
                    let name = file.lastPathComponent
                    if Self.skipped.contains(name) { enumerator.skipDescendants(); continue }
                    if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
                    found.append(String(file.path.dropFirst(root.count + 1)))
                    if found.count >= 8000 { break }
                }
            }
            lock.lock()
            paths = found
            loadedAt = Date()
            loading = false
            lock.unlock()
        }
    }

    /// What a listing found. A listing from another machine that came back empty, as when it
    /// couldn't be reached, leaves what was known in place.
    private func take(_ found: [String]) {
        lock.lock()
        if !found.isEmpty { paths = found }
        loadedAt = Date()
        loading = false
        lock.unlock()
    }

    func search(_ query: String, limit: Int) -> [String] {
        lock.lock(); let paths = self.paths; lock.unlock()
        let q = query.lowercased()
        guard !q.isEmpty else { return Array(paths.prefix(limit)) }
        var scored: [(String, Int)] = []
        for path in paths {
            let lower = path.lowercased()
            let name = (lower as NSString).lastPathComponent
            if name.hasPrefix(q) { scored.append((path, 0)) }
            else if name.contains(q) { scored.append((path, 1)) }
            else if lower.contains(q) { scored.append((path, 2)) }
            else if Self.subsequence(q, in: name) { scored.append((path, 3)) }
            if scored.count > 400 { break }
        }
        return scored.sorted { $0.1 == $1.1 ? $0.0.count < $1.0.count : $0.1 < $1.1 }.prefix(limit).map(\.0)
    }

    /// The full path of the file whose path ends with `tail` ("/Store/notes.txt"), the one
    /// nearest the top of the folder when several do.
    func first(endingWith tail: String) -> String? {
        lock.lock(); let paths = self.paths; lock.unlock()
        return paths.filter { ("/" + $0).hasSuffix(tail) }.min { $0.count < $1.count }
            .map { (root as NSString).appendingPathComponent($0) }
    }

    private static func subsequence(_ query: String, in text: String) -> Bool {
        var i = query.startIndex
        for c in text where i < query.endIndex && c == query[i] { i = query.index(after: i) }
        return i == query.endIndex
    }
}

/// One attached file: a thumbnail or icon, its name, and an ✕ that shows on hover.
struct AttachmentChip: View {
    let url: URL
    let remove: () -> Void
    @State private var thumbnail: NSImage?
    @State private var hovering = false

    private var isImage: Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true }

    var body: some View {
        HStack(spacing: 6) {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 20, height: 20)
            }
            Text(url.lastPathComponent)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(.primary.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(hovering ? 1 : 0.35)
            .help("Remove")
        }
        .padding(.leading, isImage ? 4 : 8)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1), lineWidth: 1))
        .onHover { hovering = $0 }
        .help(url.path)
        .task(id: url) {
            guard isImage else { thumbnail = nil; return }
            let path = url.path
            thumbnail = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 112, kCGImageSourceCreateThumbnailWithTransform: true]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
                return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            }.value
        }
    }
}

/// One prompt waiting in the queue: its place, its text, and on hover what can be done with it.
private struct QueueRow: View {
    let number: Int
    let text: String
    let first: Bool
    let last: Bool
    let editable: Bool
    let act: (String) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text("\(number)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .trailing)
            Text(text.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 12))
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if editable, hovering {
                HStack(spacing: 0) { actions(icons: true) }
                    .buttonStyle(IconButtonStyle(size: 20))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .frame(height: 26)
        .background(.primary.opacity(hovering ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(text)
        .contextMenu { if editable { actions(icons: false) } }
        .accessibilityElement(children: .combine)
        .accessibilityActions { if editable { actions(icons: false) } }
    }

    /// In the row under the pointer, in its menu and for VoiceOver.
    private func actions(icons: Bool) -> some View {
        ForEach([("up", "Earlier", "arrow.up"), ("down", "Later", "arrow.down"), ("edit", "Edit", "pencil"), ("remove", "Remove", "xmark")], id: \.0) { action, name, icon in
            Button { act(action) } label: { if icons { Image(systemName: icon) } else { Text(name) } }
                .disabled(action == "up" && first || action == "down" && last)
                .help(name)
        }
    }
}
