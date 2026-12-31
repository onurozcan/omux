import AppKit
import SwiftUI
import WebKit

/// The Transcript view's conversation, drawn by WebKit from Resources/transcript: markdown with
/// highlighted code, diffs on edits, foldable tool runs. Everything is local; the page can't
/// load anything from the network, and links go to the default browser.
/// One page per slot: the single-session view has one, each pane has its own. A page outlives
/// the sessions it shows, so picking another session is a redraw inside a loaded page, not a
/// new WebKit process and a load. Each page is a content process, so there are few.
@MainActor
final class TranscriptPages {
    static let shared = TranscriptPages()
    private static let limit = 8

    /// Its own delegate while no pane shows it: before the first one, and between two.
    final class Page: NSObject, WKNavigationDelegate {
        let webView: PageWebView
        var loaded = false
        /// The session the page currently shows, and how far it has seen of it.
        var session: UUID?
        var sentVersion = -1
        var sentEnvelope: String?
        var themeJSON: String?
        var lastShown = Date()
        /// The coordinator drawing into the page now; an older one's teardown leaves it alone.
        weak var owner: AnyObject?
        init(webView: PageWebView) { self.webView = webView }

        /// Its process ended, and with it what it showed.
        func startOver() {
            loaded = false
            webView.startOver()
        }
        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // It has its own look again as well, until the next pane tells it.
            MainActor.assumeIsolated { loaded = true; session = nil; themeJSON = nil }
        }
        nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            MainActor.assumeIsolated { startOver() }
        }
    }

    private var pages: [String: Page] = [:]

    func page(for slot: String) -> Page? {
        pages[slot]?.lastShown = Date()
        return pages[slot]
    }

    func isLoaded(_ slot: String) -> Bool { pages[slot]?.loaded == true }

    /// Opens the search on the page that shows `session`; false when none does.
    func find(in session: UUID) -> Bool {
        guard let view = pages.values.first(where: { $0.session == session && $0.loaded && $0.webView.window != nil })?.webView else { return false }
        view.window?.makeFirstResponder(view)
        view.evaluateJavaScript("omux.find()")
        return true
    }

    /// Loads a slot's page ahead of its first use, so the first session shown doesn't pay for
    /// the WebKit process and the page load. Called at launch for the single-session view.
    func warm() {
        guard pages["single"] == nil else { return }
        let config = WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = false
        let view = TranscriptPageView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.allowsBackForwardNavigationGestures = false
        view.unregisterDraggedTypes()
        let page = Page(webView: view)
        view.navigationDelegate = page
        if let dir = Bundle.main.resourceURL?.appendingPathComponent("transcript", isDirectory: true) {
            view.loadFileURL(dir.appendingPathComponent("transcript.html"), allowingReadAccessTo: dir)
        }
        keep(page, for: "single")
    }

    func keep(_ page: Page, for slot: String) {
        pages[slot] = page
        while pages.count > Self.limit, let oldest = pages.filter({ $0.key != "single" }).min(by: { $0.value.lastShown < $1.value.lastShown }) {
            oldest.value.webView.removeFromSuperview()
            pages[oldest.key] = nil
        }
    }

    func forget(_ slot: String) {
        pages[slot]?.webView.removeFromSuperview()
        pages[slot] = nil
    }

    /// Drops the pages of panes that no longer exist.
    func prune(keeping slots: Set<String>) {
        for slot in pages.keys where !slots.contains(slot) { forget(slot) }
    }
}

/// A conversation's page. WebKit gives a Tab that comes in from outside to the page's first button
/// or its last one, which may be far from what is being read; the page is told, and goes on from there.
final class TranscriptPageView: PageWebView {
    override func becomeFirstResponder() -> Bool {
        guard let window, window.keyViewSelectionDirection != .directSelection else { return super.becomeFirstResponder() }
        evaluateJavaScript("omux.tab(true)")
        defer { evaluateJavaScript("omux.tab(false)") }
        return super.becomeFirstResponder()
    }
}

struct TranscriptWebView: NSViewRepresentable {
    /// The page to draw into.
    let slot: String
    /// Where the blocks come from, and the version they're at; the page gets only what changed since it last saw.
    let model: SessionTranscript
    let blocksVersion: Int
    /// The rest of the page's input as JSON: status, agents, summary, notices.
    let envelope: String
    let theme: Theme
    let style: TranscriptStyle
    /// A click anywhere on the page, before the page handles it: selects the pane.
    var onClick: (() -> Void)? = nil
    /// A session dragged over the page: the edge it would land on, or nil when it leaves.
    var onDragEdge: ((Edge?) -> Void)? = nil
    /// A session dropped on the page, with the edge it landed on.
    var onDropSession: ((UUID, Edge) -> Void)? = nil
    /// Messages the page posts; transcript.js lists them at its start.
    let onMessage: ([String: Any]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onMessage: onMessage) }

    /// The same drop-taking container the terminal sits in, so sessions dragged onto the
    /// page's edges split the pane. The web view gives up its own drag handling for that.
    func makeNSView(context: Context) -> TerminalHost.Container {
        let page: TranscriptPages.Page
        if let kept = TranscriptPages.shared.page(for: slot) {
            // The slot's page is still there; the next update redraws it for this session.
            page = kept
            page.webView.removeFromSuperview()
            page.webView.configuration.userContentController.removeScriptMessageHandler(forName: "omux")
            page.webView.configuration.userContentController.add(context.coordinator, name: "omux")
            page.webView.navigationDelegate = context.coordinator
        } else {
            let config = WKWebViewConfiguration()
            config.userContentController.add(context.coordinator, name: "omux")
            config.preferences.isElementFullscreenEnabled = false
            let view = TranscriptPageView(frame: .zero, configuration: config)
            view.navigationDelegate = context.coordinator
            view.setValue(false, forKey: "drawsBackground")
            view.allowsBackForwardNavigationGestures = false
            view.unregisterDraggedTypes()
            if let dir = Bundle.main.resourceURL?.appendingPathComponent("transcript", isDirectory: true) {
                view.loadFileURL(dir.appendingPathComponent("transcript.html"), allowingReadAccessTo: dir)
            }
            page = TranscriptPages.Page(webView: view)
            TranscriptPages.shared.keep(page, for: slot)
        }
        context.coordinator.page = page
        page.owner = context.coordinator
        // Navigation can finish between two SwiftUI owners with no delegate attached.
        if !page.loaded && page.webView.url != nil {
            page.webView.evaluateJavaScript("typeof window.omux?.render === 'function'") { [weak coordinator = context.coordinator] ready, _ in
                if ready as? Bool == true { coordinator?.ready() }
            }
        }
        let view = page.webView
        let container = TerminalHost.Container(frame: .zero)
        container.onClick = onClick
        container.onDragEdge = onDragEdge
        container.onDropSession = onDropSession
        view.autoresizingMask = [.width, .height]
        view.frame = container.bounds
        container.addSubview(view)
        return container
    }

    func updateNSView(_ container: TerminalHost.Container, context: Context) {
        container.onClick = onClick
        container.onDragEdge = onDragEdge
        container.onDropSession = onDropSession
        context.coordinator.update(model: model, envelope: envelope, theme: theme, style: style)
    }

    static func dismantleNSView(_ container: TerminalHost.Container, coordinator: Coordinator) {
        // The page stays for the slot; only this pane's hooks let go of it, and only while this
        // pane still owns it: SwiftUI builds the next pane before it tears down this one.
        guard let page = coordinator.page else { return }
        page.lastShown = Date()
        guard page.owner === coordinator else { return }
        page.webView.configuration.userContentController.removeScriptMessageHandler(forName: "omux")
        page.webView.navigationDelegate = page
        page.webView.removeFromSuperview()
        page.owner = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        /// The cached page this pane shows; what it has seen lives there, so a pane can come and go.
        var page: TranscriptPages.Page?
        var webView: WKWebView? { page?.webView }
        private let onMessage: ([String: Any]) -> Void
        /// What the page is to show, also when it starts over.
        private var wanted: (model: SessionTranscript, envelope: String)?

        init(onMessage: @escaping ([String: Any]) -> Void) { self.onMessage = onMessage }

        /// The page gets the blocks that changed since it last saw, and the envelope when it
        /// changed; a status tick doesn't resend the conversation. A different session than the
        /// page shows starts over with everything.
        func update(model: SessionTranscript, envelope: String, theme: Theme, style: TranscriptStyle) {
            guard let page else { return }
            let themeJSON = Self.themeJSON(theme, style: style)
            if themeJSON != page.themeJSON {
                page.themeJSON = themeJSON
                if page.loaded { page.webView.evaluateJavaScript("omux.setTheme(\(themeJSON))") }
            }
            wanted = (model, envelope)
            draw()
        }

        private func draw() {
            // Nothing goes to the page until both it and the conversation are ready: an empty
            // render followed by the real one would show as a load and a jump.
            guard let page, page.loaded, let (model, envelope) = wanted, model.loaded else { return }
            if page.session != model.tabID { page.session = model.tabID; page.sentVersion = -1; page.sentEnvelope = nil }
            let delta = model.delta(since: page.sentVersion)
            guard delta != nil || envelope != page.sentEnvelope else { return }
            page.sentVersion = model.version
            page.sentEnvelope = envelope
            send(blocks: delta, envelope: envelope, session: model.tabID)
        }

        private func send(blocks: String?, envelope: String, session: UUID) {
            // The envelope is a JSON object; the blocks and the session slot into it as its first members.
            let body = "{\"blocks\":" + (blocks ?? "null") + ",\"session\":\"\(session.uuidString)\"," + envelope.dropFirst()
            webView?.evaluateJavaScript("omux.render(\(body))")
        }

        static func themeJSON(_ theme: Theme, style: TranscriptStyle) -> String {
            func hex(_ color: NSColor) -> String {
                let c = color.usingColorSpace(.sRGB) ?? color
                return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
            }
            func luminance(_ color: NSColor) -> CGFloat {
                let c = color.usingColorSpace(.sRGB) ?? color
                return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
            }
            let accent = Appearance.accent(style.accent, theme: theme)
            let accentSoft = (accent.usingColorSpace(.sRGB) ?? accent)
            let soft = String(format: "rgba(%d,%d,%d,0.16)", Int(accentSoft.redComponent * 255), Int(accentSoft.greenComponent * 255), Int(accentSoft.blueComponent * 255))
            let font = Fonts.terminal()
            let object: [String: Any] = [
                "bg": theme.surfaceHex,
                "fg": theme.isLight ? "#161B20" : "#F5F6F7",
                "accent": hex(accent), "accentSoft": soft,
                "dark": luminance(theme.background) < 0.5, "neutral": style.accent == "neutral",
                "mono": "'\(font.familyName ?? "Menlo")', ui-monospace, Menlo, monospace",
                "font": style.fontStack, "size": style.size, "width": style.width, "density": style.density,
                "bubbles": style.bubbles, "timestamps": style.timestamps, "cards": style.groupsTurns, "chat": style.layout == "chat",
                "colorBlind": style.colorBlind, "readingMode": style.readingMode,
                "clock24": DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") == false,
            ]
            // In one order, since the page is only told of a theme when this text is another one.
            let data = (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data("{}".utf8)
            return String(decoding: data, as: UTF8.self)
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated { ready() }
        }

        func ready() {
            guard let page, page.owner === self, !page.loaded else { return }
            page.loaded = true
            page.session = nil
            if let themeJSON = page.themeJSON { page.webView.evaluateJavaScript("omux.setTheme(\(themeJSON))") }
            draw()
        }

        /// A page that is loaded again starts out empty.
        nonisolated func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            MainActor.assumeIsolated { page?.loaded = false }
        }

        nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            MainActor.assumeIsolated { page?.startOver() }
        }

        nonisolated func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            Task { @MainActor in
                guard let url = action.request.url else { decisionHandler(.cancel); return }
                if url.isFileURL { decisionHandler(.allow); return }
                if ["http", "https", "mailto"].contains(url.scheme ?? "") { Store.shared.openLink(url, in: self.page?.session) }
                decisionHandler(.cancel)
            }
        }

        // WebKit delivers script messages on the main thread.
        nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
                switch type {
                case "ready": ready()
                case "open":
                    if let href = body["href"] as? String, let url = URL(string: href),
                       ["http", "https", "mailto"].contains(url.scheme ?? "") {
                        Store.shared.openLink(url, in: page?.session)
                    }
                case "copy":
                    if let text = body["text"] as? String {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                default:
                    onMessage(body)
                }
            }
        }
    }
}
