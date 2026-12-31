import AppKit
import Combine
import SwiftUI
import WebKit

// A small editor for the Files panel: edit a text file in place and save it. The page is the
// textarea-over-highlight trick (Resources/transcript/editor.*), so editing is native and the
// colors are highlight.js's. Nothing here tries to be an IDE.

/// A text file open for editing: its contents, whether they differ from disk, and what to do
/// when the file changes under us.
@MainActor
final class FileDocument: ObservableObject {
    let url: URL
    /// The file as last read or written: what is typed is measured against it.
    @Published private(set) var text = ""
    @Published private(set) var dirty = false
    /// The file changed on disk while there were unsaved edits.
    @Published private(set) var changedOnDisk = false
    /// On its way to the machine the file is on.
    @Published private(set) var saving = false
    @Published private(set) var error: String?
    /// Bumped when `text` should replace what the editor shows: a load, a reload, a revert.
    @Published private(set) var generation = 0
    /// The editor showing this document, so the Save buttons can ask what it holds.
    weak var editor: CodeEditorView.Coordinator?
    private var watcher: DispatchSourceFileSystemObject?

    /// Where each file was left, by path: the line at the top of the view, in the editor and on the
    /// page a Markdown file is read on.
    static var places: [String: Double] = [:]
    /// Typing that isn't saved, by path. It is kept here because the view goes as soon as another
    /// file, tab or session is shown, and with the text it began from, so that a file changed
    /// meanwhile isn't written over unseen.
    private static var drafts: [String: (typed: String, base: String)] = [:]
    /// The files with typing that isn't saved.
    static var unsaved: [String] { drafts.keys.sorted() }
    static func draft(of url: URL) -> String? { drafts[key(url)]?.typed }
    /// A line someone named along with a file, such as Store.swift:120, until the file shows it.
    private static var named: (path: String, line: Int)?
    private static let naming = PassthroughSubject<Void, Never>()
    private var listening: AnyCancellable?
    static func name(_ line: Int, in path: String) {
        named = line > 0 ? (path, line) : nil
        naming.send()
    }
    /// Hands that line over once, to whoever shows the file.
    func takeLine() -> Int? {
        guard isNamed else { return nil }
        defer { Self.named = nil }
        return Self.named?.line
    }
    private var isNamed: Bool { Self.named?.path == RemoteFiles.origin(of: url)?.path ?? url.path }
    /// Not `standardizedFileURL`, which spells some paths another way once the file is deleted.
    private static func key(_ url: URL) -> String { url.standardized.path }

    init(url: URL) {
        self.url = url
        load()
        if let draft = Self.drafts[Self.key(url)] {
            text = draft.base
            dirty = true
            changedOnDisk = changed
        }
        watch()
        // Open already, it goes there without being loaded again.
        listening = Self.naming.sink { [weak self] in if let self, isNamed { objectWillChange.send() } }
    }

    deinit { watcher?.cancel() }

    private func load() {
        do {
            text = try Self.read(url)
            error = nil
        } catch {
            text = ""
            self.error = error.localizedDescription
        }
        dirty = false
        changedOnDisk = false
        generation += 1
    }

    private static func read(_ url: URL) throws -> String {
        guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSLocalizedDescriptionKey: "Not a UTF-8 text file"])
        }
        return text
    }

    /// Whether the file now holds something that is neither what was read from it nor what was
    /// typed. A deleted one holds nothing that could be written over.
    private var changed: Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let now = try? Self.read(url) else { return true }
        return now != text && now != Self.draft(of: url)
    }

    /// Follows writes and replacements (editors and agents often write a new file over the old).
    private func watch() {
        watcher?.cancel()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in self?.fileChanged() }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    private var looking = false
    private static let gone = "The file was deleted"
    private func fileChanged(after wait: Double = 0.2) {
        // One look for all the writes of a moment.
        guard !looking else { return }
        looking = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            looking = false
            // Away while git changes branches, or for good: looked for until it is back.
            guard FileManager.default.fileExists(atPath: url.path) else {
                if error != Self.gone { error = Self.gone }
                return fileChanged(after: 1)
            }
            // A replaced file needs a new descriptor to keep following it.
            watch()
            if Self.draft(of: url) == nil {
                if changed || error != nil { load() }
            } else {
                changedOnDisk = changed
                if error == Self.gone { error = nil }
            }
        }
    }

    /// What the editor holds now, or nil when that is `text`; `dirty` follows from it.
    func edited(_ typed: String?) {
        Self.drafts[Self.key(url)] = typed.map { ($0, text) }
        if dirty != (typed != nil) { dirty = typed != nil }
        // Typed back to where it began, so there is nothing to keep: the file's newer text shows.
        if !dirty, changedOnDisk { load() }
    }

    /// Writes in place, so permissions and the inode stay; refuses to overwrite a file that
    /// changed on disk unless told to.
    @discardableResult
    func save(_ contents: String, overwrite: Bool = false) -> Bool {
        if !overwrite {
            // Looked at once more: a change made a moment ago hasn't been noticed yet.
            changedOnDisk = changed
            if changedOnDisk { return false }
        }
        if RemoteFiles.origin(of: url) != nil { send(contents, overwrite: overwrite); return false }
        do {
            try Data(contents.utf8).write(to: url)
            // A file that was deleted is another one now.
            watch()
            saved(contents)
            return true
        } catch {
            self.error = "Couldn't save: \(error.localizedDescription)"
            return false
        }
    }

    /// A file on another machine is saved once it is there: until then the typing stays a draft.
    private func send(_ contents: String, overwrite: Bool) {
        guard !saving else { return }
        saving = true
        Task {
            // The copy here follows the file there only every few seconds.
            if !overwrite { changedOnDisk = await !RemoteFiles.update(url) || changed }
            if !changedOnDisk || overwrite, await RemoteFiles.send(contents, to: url) {
                saved(contents)
                editor?.markSaved(contents)
            }
            saving = false
        }
    }

    /// The file holds `contents` now. What was typed since is still to be saved.
    private func saved(_ contents: String) {
        text = contents
        let typed = Self.draft(of: url).flatMap { $0 == contents ? nil : $0 }
        Self.drafts[Self.key(url)] = typed.map { ($0, contents) }
        dirty = typed != nil
        changedOnDisk = false
        error = nil
    }

    /// The Save buttons: writes what the editor holds now, which can be newer than the last ⌘S.
    func saveEditorText(overwrite: Bool = false) {
        editor?.text { self.save(typed: $0, overwrite: overwrite) }
    }

    /// Saves text from the editor and tells the page it's on disk. A blank page never empties a
    /// file that has text.
    func save(typed text: String, overwrite: Bool = false) {
        guard !text.isEmpty || self.text.isEmpty else { return }
        if save(text, overwrite: overwrite) { editor?.markSaved(text) }
    }

    /// Drops the edits and shows what's on disk.
    func revert() {
        Self.drafts[Self.key(url)] = nil
        load()
        watch()
    }
}

/// The editor page in a web view, fed a document and reporting edits and saves.
struct CodeEditorView: NSViewRepresentable {
    @ObservedObject var document: FileDocument
    let language: String?
    let wrap: Bool
    let theme: Theme

    func makeCoordinator() -> Coordinator { Coordinator(document: document) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "omux")
        let view = PageWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.allowsBackForwardNavigationGestures = false
        context.coordinator.webView = view
        document.editor = context.coordinator
        if let dir = Bundle.main.resourceURL?.appendingPathComponent("transcript", isDirectory: true) {
            view.loadFileURL(dir.appendingPathComponent("editor.html"), allowingReadAccessTo: dir)
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.update(text: document.text, generation: document.generation, language: language, wrap: wrap, theme: theme)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        // By the time the page answers, the last keys typed into it have reached the draft.
        view.evaluateJavaScript("0") { _, _ in
            view.configuration.userContentController.removeScriptMessageHandler(forName: "omux")
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        let document: FileDocument
        private var ready = false
        private var shownGeneration = -1
        private var shownWrap: Bool?
        private var themeJSON: String?
        /// What the page is to show, once it is ready.
        private var wanted: (text: String, generation: Int, language: String?, wrap: Bool)?

        init(document: FileDocument) { self.document = document }

        func update(text: String, generation: Int, language: String?, wrap: Bool, theme: Theme) {
            let themeJSON = Self.themeJSON(theme)
            if themeJSON != self.themeJSON {
                self.themeJSON = themeJSON
                if ready { webView?.evaluateJavaScript("editor.setTheme(\(themeJSON))") }
            }
            wanted = (text, generation, language, wrap)
            show()
        }

        private func show() {
            // The page doesn't take the keyboard when a file opens: the arrow keys go on walking the
            // list, and a click in the text is what starts an edit.
            guard ready, let (text, generation, language, wrap) = wanted else { return }
            if generation != shownGeneration {
                let first = shownGeneration < 0
                shownGeneration = generation
                shownWrap = wrap
                var doc: [String: Any] = ["text": text, "language": language ?? "", "wrap": wrap, "line": FileDocument.places[document.url.path] ?? 0]
                doc["draft"] = FileDocument.draft(of: document.url)
                webView?.evaluateJavaScript("editor.\(first ? "load" : "replace")(\(Self.json(doc)))")
            } else if wrap != shownWrap {
                shownWrap = wrap
                webView?.evaluateJavaScript("editor.setWrap(\(wrap))")
            }
            if let line = document.takeLine() { webView?.evaluateJavaScript("editor.goTo(\(line))") }
        }

        /// Tells the page `text` is what's on disk now.
        func markSaved(_ text: String) { webView?.evaluateJavaScript("editor.markSaved(\(Self.json(["text": text])).text)") }

        /// Hands over what the page holds right now.
        func text(_ done: @escaping @MainActor (String) -> Void) {
            webView?.evaluateJavaScript("editor.text()") { result, _ in
                if let text = result as? String { done(text) }
            }
        }

        private static func json(_ object: [String: Any]) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
            return String(decoding: data, as: UTF8.self)
        }

        private static func themeJSON(_ theme: Theme) -> String {
            func hex(_ color: NSColor) -> String {
                let c = color.usingColorSpace(.sRGB) ?? color
                return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
            }
            func luminance(_ color: NSColor) -> CGFloat {
                let c = color.usingColorSpace(.sRGB) ?? color
                return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
            }
            let font = Fonts.terminal()
            return json(["bg": theme.surfaceHex, "fg": hex(theme.foreground),
                         "dark": luminance(theme.background) < 0.5, "size": 12,
                         "mono": "'\(font.familyName ?? "Menlo")', ui-monospace, Menlo, monospace"])
        }

        nonisolated func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            Task { @MainActor in decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel) }
        }

        nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            MainActor.assumeIsolated {
                ready = false
                (webView as? PageWebView)?.startOver()
            }
        }

        nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
                switch type {
                case "ready":
                    ready = true
                    // Said again when the page had to be loaded again: it is empty then.
                    shownGeneration = -1
                    if let themeJSON { webView?.evaluateJavaScript("editor.setTheme(\(themeJSON))") }
                    show()
                case "dirty":
                    document.edited(body["text"] as? String)
                case "place":
                    if let line = body["line"] as? Double, line.isFinite { FileDocument.places[document.url.path] = line }
                case "save":
                    if let text = body["text"] as? String { document.save(typed: text) }
                default:
                    break
                }
            }
        }
    }
}

/// A text file in the Files panel: the editor, a line underneath with the file's state and the
/// Save and Revert buttons, and a notice when the file changed on disk during edits.
struct FileEditorPane: View {
    let url: URL
    let wrap: Bool
    let theme: Theme
    @StateObject private var document: FileDocument

    init(url: URL, wrap: Bool, theme: Theme) {
        self.url = url
        self.wrap = wrap
        self.theme = theme
        _document = StateObject(wrappedValue: FileDocument(url: url))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let error = document.error {
                Text(error).font(.caption).foregroundStyle(Palette.error).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
            CodeEditorView(document: document, language: Self.language(for: url), wrap: wrap, theme: theme)
                .padding(.leading, RightPanel.gutter)
            if document.changedOnDisk {
                HStack(spacing: 8) {
                    Circle().fill(Palette.needs).frame(width: 7, height: 7)
                    Text("Changed on disk while you were editing.").font(.system(size: 11))
                    Button("Reload") { document.revert() }.buttonStyle(.bordered)
                    Button("Save mine") { document.saveEditorText(overwrite: true) }.buttonStyle(.borderedProminent)
                    Spacer()
                }
                .controlSize(.small)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Palette.needs.opacity(0.1))
            }
            HStack(spacing: 10) {
                if document.dirty {
                    Circle().fill(Palette.needs).frame(width: 6, height: 6)
                    Text(document.saving ? "Saving…" : "Modified").font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("Revert") { document.revert() }.buttonStyle(.plain).foregroundStyle(.secondary)
                } else {
                    Text(Self.language(for: url).map { "\($0) · " } ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
                        + Text("⌘S saves").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Save") { document.saveEditorText() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .disabled(!document.dirty || document.changedOnDisk || document.saving)
                    .help("Save (⌘S)")
            }
            .font(.system(size: 11))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .overlay(alignment: .top) { Hairline() }
        }
    }

    /// highlight.js language names by extension, from the common bundle the app ships.
    static func language(for url: URL) -> String? {
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        switch name {
        case "dockerfile", "makefile", ".zshrc", ".bashrc", ".zprofile", ".bash_profile", ".profile": return name == "makefile" ? "makefile" : "bash"
        case ".gitignore", ".env", ".env.local", ".env.example", ".editorconfig": return name == ".env" || name.hasPrefix(".env.") ? "bash" : "ini"
        default: break
        }
        switch ext {
        case "swift": return "swift"
        case "ts", "tsx", "mts", "cts": return "typescript"
        case "js", "jsx", "mjs", "cjs": return "javascript"
        case "py": return "python"
        case "rb": return "ruby"
        case "go": return "go"
        case "rs": return "rust"
        case "java": return "java"
        case "kt", "kts": return "kotlin"
        case "c", "h": return "c"
        case "cpp", "cc", "cxx", "hpp", "hh": return "cpp"
        case "m", "mm": return "objectivec"
        case "cs": return "csharp"
        case "php": return "php"
        case "sh", "zsh", "bash", "command": return "bash"
        case "json", "jsonc", "lock": return "json"
        case "yaml", "yml": return "yaml"
        case "toml", "ini", "cfg", "conf", "plist": return ext == "plist" ? "xml" : "ini"
        case "xml", "html", "htm", "svg", "xib", "storyboard", "entitlements": return "xml"
        case "css": return "css"
        case "scss": return "scss"
        case "less": return "less"
        case "md", "markdown", "mdx", "mdc": return "markdown"
        case "sql": return "sql"
        case "lua": return "lua"
        case "r": return "r"
        case "pl": return "perl"
        case "diff", "patch": return "diff"
        case "graphql", "gql": return "graphql"
        case "txt", "log", "csv": return nil
        default: return nil
        }
    }
}
