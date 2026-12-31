import SwiftUI

/// A project remembers its reading layout. Making the inspector wide is temporary
/// so dragging the gutter and returning from a large diff keep the normal width.
@MainActor
final class SessionInspector: ObservableObject {
    static let shared = SessionInspector()

    struct Layout: Codable, Equatable {
        var focus = false
        var visible: Bool?
        var tab: PanelTab = .changes
        var width = 316.0

        func shown(transcript: Bool, terminalDefault: Bool) -> Bool {
            visible ?? (transcript ? !focus : terminalDefault)
        }
    }

    private let defaults: UserDefaults
    private(set) var project: UUID?
    @Published private(set) var layout = Layout()
    @Published var expanded = false
    @Published var turn: TurnReview?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ id: UUID) -> String { "sessionInspector." + id.uuidString }

    func select(_ id: UUID?) {
        guard project != id else { return }
        project = id
        expanded = false
        turn = nil
        layout = id.flatMap { defaults.data(forKey: key($0)) }
            .flatMap { try? JSONDecoder().decode(Layout.self, from: $0) } ?? Layout()
    }

    func change(_ edit: (inout Layout) -> Void) {
        var value = layout
        edit(&value)
        value.width = min(PanelHandle.maxWidth, max(PanelHandle.minWidth, value.width))
        guard value != layout else { return }
        layout = value
        if let project, let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key(project)) }
    }

    func setFocus(_ on: Bool) {
        expanded = false
        change { $0.focus = on; $0.visible = !on }
    }

    func show(_ tab: PanelTab? = nil) {
        change {
            if let tab { $0.tab = tab }
            $0.visible = true
        }
    }

    func hide() {
        expanded = false
        change { $0.visible = false }
    }
}

/// Edits recorded by the transcript for one user request. These may differ from
/// today's working tree. Never take the patch or a file path from page markup.
struct TurnReview: Identifiable {
    struct File: Identifiable {
        let path: String
        var id: String { path }
        var name: String { (path as NSString).lastPathComponent }
        var patch = ""
        var added = 0
        var removed = 0
    }

    let id = UUID()
    let tabID: UUID
    let files: [File]

    init?(tabID: UUID, startingAt id: Int, blocks: [ChatBlock]) {
        guard blocks.indices.contains(id), blocks[id].kind == .user else { return nil }
        var edits: [File] = []
        var index: [String: Int] = [:]
        for block in blocks.dropFirst(id + 1) {
            if block.kind == .user && !block.inQueue && block.pending != .removed { break }
            guard block.kind == .tools else { continue }
            for row in block.tools {
                // Gemini's "edit" is there before it is done.
                guard !row.isError, ["Edit", "Write", "MultiEdit", "NotebookEdit", "edit"].contains(row.name),
                      row.name != "edit" || row.result != nil, let path = row.path, !path.isEmpty else { continue }
                let patch: String
                if let diff = row.unified {
                    // The two characters that end a line in a file from Windows are one to Swift.
                    patch = diff.replacingOccurrences(of: "\r\n", with: "\n")
                } else if row.old != nil || row.new != nil {
                    let location = row.line.map { "@@ line \($0) @@" } ?? "@@ edit @@"
                    let lines = DiffPreview.lines(old: row.old, new: row.new).map { line in
                        switch line.kind {
                        case .same: " " + line.text
                        case .removed: "-" + line.text
                        case .added: "+" + line.text
                        case .gap: "@@ … @@"
                        }
                    }
                    patch = ([location] + lines).joined(separator: "\n")
                } else { continue }
                if index[path] == nil { index[path] = edits.count; edits.append(File(path: path)) }
                guard let i = index[path] else { continue }
                if !edits[i].patch.isEmpty && !edits[i].patch.hasSuffix("\n") { edits[i].patch += "\n" }
                edits[i].patch += patch
                for line in patch.split(separator: "\n") {
                    if line.hasPrefix("+"), !line.hasPrefix("+++ ") { edits[i].added += 1 }
                    if line.hasPrefix("-"), !line.hasPrefix("--- ") { edits[i].removed += 1 }
                }
            }
        }
        guard !edits.isEmpty else { return nil }
        self.tabID = tabID
        files = edits
    }
}

/// A local snapshot, removed with its chip or when the message is accepted.
/// It is kept separate from the editable draft until the user sends it.
struct PromptContext: Identifiable, Equatable {
    let id: String
    let label: String
    let body: String
    static let limit = 24_000

    init(id: String, label: String, body: String) {
        self.id = id
        self.label = body.utf8.count <= Self.limit ? label : label + " (truncated)"
        self.body = body.utf8.count <= Self.limit ? body :
            String(decoding: body.utf8.prefix(Self.limit), as: UTF8.self) + "\n[Excerpt truncated by omux]"
    }

    static func diff(path: String, patch: String) -> Self {
        Self(id: "diff:" + path, label: "Diff · " + (path as NSString).lastPathComponent,
             body: "Diff for \(path)\n" + patch)
    }

    /// A file the agent is to look at, or a passage of it, each its own.
    static func file(_ url: URL, excerpt: String = "") -> Self {
        excerpt.isEmpty ? Self(id: "file:" + url.path, label: url.lastPathComponent, body: "File: " + url.path)
            : Self(id: "excerpt:" + url.path + excerpt, label: url.lastPathComponent + " excerpt", body: "From \(url.path):\n\n" + excerpt)
    }

    static func notes(_ text: String, selection: Bool = false) -> Self {
        let label = selection ? "Notes excerpt" : ProjectNotes.fileName
        return Self(id: "notes", label: label, body: label + "\n" + text)
    }

    @MainActor static func message(_ draft: String, with additions: [Self]) -> String {
        for item in additions { PastedText.remember(item.body) }
        return ([draft] + additions.map(\.body)).joined(separator: "\n\n")
    }
}

@MainActor
extension Store {
    var promptTarget: UUID? {
        guard let id = selectedTabID, SessionViewMode.showsTranscript(id, store: self) else { return nil }
        return id
    }

    func switchReadingMode() {
        let inspector = SessionInspector.shared
        inspector.setFocus(!inspector.layout.focus)
        if !inspector.layout.focus { showPanel() }
    }
}
