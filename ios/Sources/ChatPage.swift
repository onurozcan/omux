import Observation
import OmuxRemote
import SwiftUI
import UIKit
import WebKit

/// The chat as omux on the Mac draws it: the same page, fed with what the Mac sends. One is kept,
/// so a session opens without loading it again.
@MainActor @Observable
final class ChatPage: NSObject {
    /// The session that is drawn on it.
    private(set) var shown: UUID?
    /// The page lost everything: iOS took its memory.
    @ObservationIgnored var lost: () -> Void = {}

    @ObservationIgnored private(set) lazy var web = make()
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var waiting: [(UUID, String)] = []
    @ObservationIgnored private var theme: [String: Any] = [:]
    /// The session last drawn, which may not be on the screen yet.
    @ObservationIgnored private var coming: UUID?

    private func make() -> WKWebView {
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        settings.userContentController.add(Ear(self), name: "omux")
        settings.userContentController.addUserScript(.init(source: Self.start, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: settings)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.navigationDelegate = self
        web.scrollView.keyboardDismissMode = .interactive
        #if DEBUG
        web.isInspectable = true
        #endif
        load(web)
        return web
    }

    private func load(_ web: WKWebView) {
        ready = false
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("transcript", isDirectory: true) else { return }
        web.loadFileURL(folder.appendingPathComponent("transcript.html"), allowingReadAccessTo: folder)
    }

    /// Has the page ready before something is to be read on it.
    func warm() { _ = web }

    /// Draws what the Mac sent: all of a session, or what changed in it.
    func draw(_ session: UUID, _ payload: String) {
        guard ready else { _ = web; return waiting.append((session, payload)) }
        let first = coming != session
        coming = session
        // As data and not as part of a script, whatever stands in it.
        web.callAsyncJavaScript("omux.render(JSON.parse(payload));" + (first ? Self.seen : ""), arguments: ["payload": payload], in: nil, in: .page) { [weak self] _ in
            if first, self?.coming == session { self?.shown = session }
        }
    }

    /// A chat that opens counts as there once it is on the screen, a moment after it is drawn.
    private static let seen = "const frame = () => new Promise(done => requestAnimationFrame(done)); await Promise.race([frame().then(frame), new Promise(done => setTimeout(done, 500))]);"

    /// Shows a session as it was here last, and gives what of it is here: the Mac sends the rest.
    func reopen(_ session: UUID, then: @escaping (RemoteStamp?) -> Void) {
        tell("reopen", session) { [weak self] has in
            then(has)
            guard let self, has != nil, self.coming == nil else { return }
            self.coming = session
            self.web.callAsyncJavaScript(Self.seen, arguments: [:], in: nil, in: .page) { [weak self] _ in
                if self?.coming == session { self?.shown = session }
            }
        }
    }

    /// What of a session is here, without drawing it.
    func has(_ session: UUID, then: @escaping (RemoteStamp?) -> Void) { tell("has", session, then) }

    private func tell(_ what: String, _ session: UUID, _ then: @escaping (RemoteStamp?) -> Void) {
        guard ready else { _ = web; return then(nil) }
        web.callAsyncJavaScript("return JSON.stringify(omux.\(what)(session))", arguments: ["session": session.uuidString], in: nil, in: .page) { result in
            then(((try? result.get()) as? String).flatMap { RemoteCoding.read(RemoteStamp.self, Data($0.utf8)) })
        }
    }

    /// Another session comes: what is there isn't its chat.
    func forget() {
        waiting = []
        coming = nil
        if shown != nil { shown = nil }
    }

    /// The phone's own colours and text size.
    func wear(dark: Bool, size: CGFloat) {
        let new: [String: Any] = [
            "bg": dark ? "#131516" : "#FCFDFD", "fg": dark ? "#F5F6F7" : "#161B20", "accent": "#808086", "accentSoft": "rgba(128,128,134,0.16)", "dark": dark, "neutral": true,
            "mono": "ui-monospace, Menlo, monospace", "font": "-apple-system, 'SF Pro Text', system-ui, sans-serif", "size": Int(size.rounded()), "width": "full", "density": "comfortable",
            "bubbles": "tinted", "timestamps": true, "cards": true, "chat": true, "colorBlind": UIAccessibility.shouldDifferentiateWithoutColor, "readingMode": "review", "clock24": Self.clock24
        ]
        guard !NSDictionary(dictionary: new).isEqual(to: theme) else { return }
        theme = new
        if ready { dress() }
    }

    private func dress() { web.callAsyncJavaScript("omux.setTheme(theme)", arguments: ["theme": theme], in: nil, in: .page) { _ in } }

    private static let clock24 = !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")

    fileprivate func heard(_ body: [String: Any]) {
        switch body["type"] as? String {
        case "ready":
            ready = true
            if !theme.isEmpty { dress() }
            let all = waiting
            waiting = []
            for (session, payload) in all { draw(session, payload) }
        case "open": if let href = body["href"] as? String, let url = URL(string: href) { open(url) }
        case "copy": if let text = body["text"] as? String { UIPasteboard.general.string = text }
        // The rest is for a Mac: its files, its message box.
        default: break
        }
    }

    fileprivate func open(_ url: URL) {
        if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url) }
    }

    /// The page is made for a window and a mouse. Here it is as wide as the phone, what shows under
    /// a pointer is there without one, and what only works on the Mac isn't offered.
    private static let start = """
    const view = document.createElement('meta');
    view.name = 'viewport';
    view.content = 'width=device-width, initial-scale=1, maximum-scale=1';
    document.head.appendChild(view);
    const style = document.createElement('style');
    style.textContent = `
      html { -webkit-text-size-adjust: 100%; -webkit-tap-highlight-color: transparent; }
      .actions button:not([data-act=copy]), .save-reply, .turn-commit, .row-actions, .manage, [data-info-action], [data-form], body.chat .prompt-tools { display: none !important; }
      .assistant pre .copy { opacity: 1; padding: 4px 9px; }
      body.chat .assistant > .foot { opacity: 1; margin-bottom: -6px; }
      body.chat .assistant > .foot .actions button { padding: 5px 8px; }
      .path { border-bottom: 0; }
      .path, .turn-files, .turn-agents button, .tool .agent { pointer-events: none; }
      body.chat :is(.tool, .fold) { height: 34px; }
      body.chat .step-toggle { padding-block: 6px; }
    `;
    document.head.appendChild(style);
    """
}

extension ChatPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if url.isFileURL { return decisionHandler(.allow) }
        open(url)
        decisionHandler(.cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        forget()
        load(webView)
        lost()
    }
}

/// The page holds on to who listens to it, so that isn't the page's owner.
private final class Ear: NSObject, WKScriptMessageHandler {
    weak var page: ChatPage?
    init(_ page: ChatPage) { self.page = page }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any] { page?.heard(body) }
    }
}

/// A chat page on the screen, in the phone's colours.
struct ChatPageView: UIViewRepresentable {
    let page: ChatPage
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 15

    func makeUIView(context: Context) -> Frame { Frame(page: page) }

    func updateUIView(_ view: Frame, context: Context) { page.wear(dark: scheme == .dark, size: min(size, 24)) }

    /// Holds the page while its screen is there. The page never gets a size of nothing: it would
    /// forget where its reader was.
    final class Frame: UIView {
        private let page: ChatPage

        init(page: ChatPage) {
            self.page = page
            super.init(frame: .zero)
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil, !bounds.isEmpty else { return }
            if page.web.superview !== self { addSubview(page.web) }
            if page.web.frame != bounds { page.web.frame = bounds }
        }
    }
}
