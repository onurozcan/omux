import LocalAuthentication
import Observation
import OmuxRemote
import SwiftUI
import UIKit

@main
struct OmuxApp: App {
    @State private var remote = Remote()
    @State private var lock = Lock()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Root().environment(remote).environment(lock).tint(Look.accent)
                .onChange(of: phase, initial: true) { _, now in
                    lock.phase(now)
                    remote.phase(now)
                }
        }
    }
}

private struct Root: View {
    @Environment(Remote.self) private var remote
    /// A code that was opened from outside the app: from the camera, or a link in a message.
    @State private var offered: PairingCode?
    @State private var agreed: Agreed?
    private struct Agreed: Identifiable { let id = UUID(); let code: PairingCode }

    var body: some View {
        Group { if remote.pairing == nil { PairScreen() } else { Lists() } }
            .onOpenURL { offered = PairingCode($0.absoluteString) }
            // Whoever sent the link could have their own Mac in it.
            .alert("Connect to \(offered?.name ?? "")?", isPresented: Binding(get: { offered != nil }, set: { if !$0 { offered = nil } }), presenting: offered) { code in
                Button("Connect") { agreed = .init(code: code) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Only do this with a code that your own Mac shows." + (remote.pairing.map { " It takes the place of \($0.name)." } ?? ""))
            }
            .fullScreenCover(item: $agreed) { one in PairScreen(given: one.code) { agreed = nil } }
    }
}

/// Asks for a face, a finger or the passcode: to open omux, and before something is allowed.
@MainActor @Observable
final class Lock {
    static let opening = "lockOpening", allowing = "lockAllowing"
    private(set) var isLocked: Bool
    @ObservationIgnored private var left: Date?
    @ObservationIgnored private var asks = false
    @ObservationIgnored private var cover: UIWindow?

    private static func wants(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key) }

    init() { isLocked = Self.wants(Self.opening) && Pairing.saved() != nil }

    func phase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            // Back after a moment, nobody else has the phone.
            if let left, Date().timeIntervalSince(left) > 60, Self.wants(Self.opening), Pairing.saved() != nil { isLocked = true }
            left = nil
            if isLocked { hide(); open() } else if !asks { uncover() }
        case .inactive: if !asks { hide() }
        case .background: if left == nil { left = Date() }; hide()
        @unknown default: break
        }
    }

    func open() {
        guard isLocked, !asks else { return }
        Task {
            if await ask("Open omux") { isLocked = false; uncover() }
        }
    }

    /// Before an agent is let do something.
    func allows(_ what: String) async -> Bool { Self.wants(Self.allowing) ? await ask(what) : true }

    private func ask(_ reason: String) async -> Bool {
        let context = LAContext()
        // A phone without a passcode has nothing to ask for.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return true }
        asks = true
        defer { asks = false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    /// Over everything, sheets too, so the list of open apps shows nothing of the sessions.
    private func hide() {
        // Without a Mac there is nothing to hide, and iOS asks for the camera over the screen that says why.
        guard cover == nil, Pairing.saved() != nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: Cover(lock: self))
        window.isHidden = false
        cover = window
    }

    private func uncover() {
        cover?.isHidden = true
        cover = nil
    }
}

private struct Cover: View {
    let lock: Lock
    var body: some View {
        VStack(spacing: 22) {
            Image("mark").resizable().frame(width: 84, height: 84).clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous)).accessibilityHidden(true)
            if lock.isLocked { Button("Unlock") { lock.open() }.font(.callout.weight(.semibold)).foregroundStyle(Look.accent).frame(minHeight: 44) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Look.background)
    }
}

struct SettingsScreen: View {
    @Environment(Remote.self) private var remote
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Lock.opening) private var opening = true
    @AppStorage(Lock.allowing) private var allowing = true
    @State private var leaving = false
    @State private var pairing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 13) {
                        Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(Look.accent).frame(width: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(remote.mac).font(.headline).foregroundStyle(Look.ink)
                            HStack(spacing: 6) {
                                Circle().fill(remote.isHere ? Look.done : Look.needs).frame(width: 7, height: 7)
                                Text(remote.isHere ? "Connected" : remote.line == .looking ? "Looking for it…" : "Not connected").font(.footnote).foregroundStyle(Look.muted)
                            }
                        }
                    }.padding(.vertical, 4)
                    LabeledContent("Away from home", value: remote.pairing?.ways.server.flatMap(RemoteServer.init)?.name ?? "Not yet")
                } footer: {
                    Text(remote.pairing?.ways.server == nil ? "For now this phone reaches your Mac in the same network only." : "You chose the server on your Mac, in Settings, then Phone.")
                }.listRowBackground(Look.paper)
                Section("Ask for Face ID") {
                    Toggle("When I open omux", isOn: $opening)
                    Toggle("When I allow something", isOn: $allowing)
                }.listRowBackground(Look.paper)
                Section {
                    Button("Connect another Mac") { pairing = true }.foregroundStyle(Look.ink)
                    Button("Disconnect this phone", role: .destructive) { leaving = true }
                }.listRowBackground(Look.paper)
            }
            .tint(Look.accent).scrollContentBackground(.hidden).background(Look.background)
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
            .alert("Disconnect this phone?", isPresented: $leaving) {
                Button("Disconnect", role: .destructive) { Task { await remote.leave(); dismiss() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text(remote.isHere ? "Your sessions stay on your Mac. To connect again, scan a new code." : "Your Mac can’t be told right now. Remove this phone there too, in Settings, then Phone.") }
            .fullScreenCover(isPresented: $pairing) { PairScreen { pairing = false } }
        }
    }
}
