import CoreImage.CIFilterBuiltins
import OmuxRemote
import SwiftUI

/// Settings, Phone: the code that lets one in, the ones that are, and how they reach this Mac.
struct PhoneSettings: View {
    @ObservedObject private var server = PhoneServer.shared
    @AppStorage(Prefs.phoneKeepsAwake) private var awake = true
    @State private var removing: PairedPhone?
    @State private var address = ""
    @State private var copied = false

    var body: some View {
        Form {
            Section("Connect a phone") {
                if let problem = server.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(WorkspaceStyle.amber).fixedSize(horizontal: false, vertical: true)
                }
                if let shown = server.shown { code(shown.code) } else {
                    HStack {
                        Text(server.phones.isEmpty ? "A code lets your iPhone in." : "Connect another phone")
                        Spacer()
                        Button("Show a code") { server.showCode() }.controlSize(.small)
                    }
                }
            }
            if !server.phones.isEmpty {
                Section("Connected") { ForEach(server.phones) { phone($0) } }
            }
            Section("Server") { way }
            Section("While an agent works") {
                Toggle("Keep this Mac awake", isOn: $awake)
                SettingNote("Asleep, it can’t be reached. An hour after an agent asked you something, it may sleep again.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            address = server.way.address
            // The first time there is nothing else to do here.
            if server.phones.isEmpty, server.shown == nil { server.showCode() }
        }
        // Nobody reads a code off a page that is closed.
        .onDisappear { server.hideCode() }
        .alert("Remove \(removing?.name ?? "this phone")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { phone in
            Button("Remove", role: .destructive) { server.remove(phone) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("It can’t see or answer your sessions any more. To use it again, scan a new code.") }
    }

    private func code(_ code: PairingCode) -> some View {
        HStack(spacing: 20) {
            QRCode(text: code.link).frame(width: 148, height: 148)
                .padding(9).background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel("The code to scan")
            VStack(alignment: .leading, spacing: 8) {
                Text("Scan this with the omux app on your iPhone.")
                SettingNote("It works once, for 10 minutes. Only this Mac and that phone can read what they send each other.")
                HStack(spacing: 8) {
                    Button("New code") { server.showCode() }
                    Button(copied ? "Copied" : "Copy as a link") { copy(code.link) }
                        .help("To paste it in the app instead of scanning it")
                }.controlSize(.small).padding(.top, 2)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 5)
    }

    private func copy(_ link: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(link, forType: .string)
        // It lets a phone in, so the apps that keep what was copied leave it alone.
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        copied = true
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }

    private func phone(_ phone: PairedPhone) -> some View {
        HStack(spacing: 11) {
            Image(systemName: "iphone").font(.system(size: 17)).foregroundStyle(WorkspaceStyle.accent).frame(width: 20)
            Text(phone.name.isEmpty ? "iPhone" : phone.name)
            Spacer()
            if server.here.contains(phone.key) {
                state("Now", Palette.done)
            } else { Text("Last here \(phone.seen.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary) }
            Button("Remove") { removing = phone }.controlSize(.small)
        }
    }

    private func state(_ text: String, _ colour: Color) -> some View {
        HStack(spacing: 6) { Circle().fill(colour).frame(width: 7, height: 7); Text(text).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var way: some View {
        Picker("Connect through", selection: Binding(get: { server.way.own }, set: { server.go(.init(own: $0, address: server.way.address)) })) {
            Text("omux’s server").tag(false)
            Text("My own server").tag(true)
        }.pickerStyle(.segmented)
        if server.way.own {
            HStack(spacing: 10) {
                TextField("Address", text: $address, prompt: Text("relay.example.com")).autocorrectionDisabled().onSubmit(check)
                Button("Check") { check() }.controlSize(.small).disabled(RemoteServer(address) == nil)
            }
            HStack(spacing: 6) {
                if address != server.way.address, !address.isEmpty, RemoteServer(address) == nil { state("That isn’t an address of a server.", WorkspaceStyle.amber) }
                else if server.way.server != nil {
                    switch server.line {
                    case .connected: state("Connected", Palette.done)
                    case .connecting: state("Connecting…", WorkspaceStyle.muted)
                    case .failed: state("No omux server answers there. Trying again…", WorkspaceStyle.amber)
                    case nil: state("Used as soon as a phone is connected", WorkspaceStyle.muted)
                    }
                }
                Spacer()
                Link("How to set one up", destination: URL(string: "https://github.com/onurozcan/omux/blob/main/docs/phone-server.md")!)
            }
            SettingNote("Away from home, your phone reaches this Mac only through your server. At home it connects directly.")
        } else {
            SettingNote("omux’s server isn’t running yet. Until it is, your phone reaches this Mac in your own network, with nothing in between.")
        }
    }

    private func check() {
        guard let found = RemoteServer(address) else { return }
        address = found.address
        server.go(.init(own: true, address: found.address))
    }
}

/// A code for cameras, as coarse as its text allows.
struct QRCode: View {
    let text: String
    var body: some View {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        // It is on a screen, where nothing smudges it.
        filter.correctionLevel = "L"
        let image = filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
        return Group { if let image { Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit() } }
    }
}
