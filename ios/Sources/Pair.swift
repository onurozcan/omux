@preconcurrency import AVFoundation
import OmuxRemote
import SwiftUI

/// Connects a Mac: with the code on its screen, or with the same as a link.
struct PairScreen: View {
    /// One that was opened from elsewhere, and was agreed to.
    var given: PairingCode?
    var close: (() -> Void)?
    @Environment(Remote.self) private var remote
    @State private var camera = Camera()
    @State private var trying: String?
    @State private var problem: String?
    /// The code that led nowhere. The camera still sees it, and would try it over and over.
    @State private var missed: PairingCode?

    var body: some View {
        VStack(spacing: 0) {
            Image("mark").resizable().frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).padding(.top, 30).accessibilityHidden(true)
            Text("Connect your Mac").font(.title.weight(.bold)).tracking(-0.4).foregroundStyle(Look.ink).padding(.top, 16)
            Text("On your Mac, open omux and go to\nSettings, then Phone. Scan the code there.").font(.callout).lineSpacing(3).multilineTextAlignment(.center).foregroundStyle(Look.muted).padding(.top, 8)
            finder.padding(.horizontal, 22).padding(.top, 24)
            if let problem = problem ?? (trying == nil ? remote.removed : nil) { Trouble(text: problem).padding(.horizontal, 26).padding(.top, 14) }
            if let missed, trying == nil { Button("Try again") { connect(missed) }.font(.callout.weight(.semibold)).foregroundStyle(Look.accent).frame(minHeight: 44) }
            Spacer(minLength: 12)
            HStack(spacing: 12) {
                Text("Copied it as a link on your Mac?").font(.subheadline).foregroundStyle(Look.muted)
                // iOS's own: with any other it would ask whether omux may read the clipboard.
                PasteButton(payloadType: String.self) { paste($0) }.labelStyle(.titleOnly).buttonBorderShape(.capsule).tint(Look.hover).disabled(trying != nil)
            }
            Text("Only this phone and your Mac can read\nwhat they send each other.").font(.footnote).multilineTextAlignment(.center).foregroundStyle(Look.muted).padding(.top, 12).padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Look.background)
        .overlay(alignment: .topTrailing) {
            if let close {
                Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).font(.callout.weight(.semibold)).foregroundStyle(Look.ink).frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: .circle).padding(12)
            }
        }
        .task {
            camera.found = { text in if let code = PairingCode(text), code.secret != missed?.secret { connect(code) } }
            if let given { connect(given) } else { await camera.start() }
        }
        .onDisappear { camera.stop() }
    }

    private var finder: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        return ZStack {
            shape.fill(Color.black)
            if trying == nil {
                if camera.runs { CameraView(camera: camera).clipShape(shape) }
                if camera.isDenied {
                    VStack(spacing: 12) {
                        Text("omux may not use the camera.").font(.subheadline)
                        Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }.font(.subheadline.weight(.semibold))
                    }.foregroundStyle(.white)
                }
                Corners().stroke(Color(UIColor(hex: 0x68ebc6)), style: StrokeStyle(lineWidth: 5, lineCap: .round)).frame(width: 220, height: 220)
            } else {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large).tint(.white)
                    Text("Connecting to \(trying ?? "")…").font(.subheadline)
                    Text("If iOS asks for your local network, allow it.").font(.footnote).opacity(0.7)
                }.foregroundStyle(.white).multilineTextAlignment(.center).padding(20)
            }
        }.frame(maxHeight: 340)
    }

    private func paste(_ texts: [String]) {
        if let code = texts.lazy.compactMap({ PairingCode($0) }).first { return connect(code) }
        (problem, missed) = ("That isn’t a link from omux. On your Mac, press “Copy as a link” under the code.", nil)
    }

    private func connect(_ code: PairingCode) {
        guard trying == nil else { return }
        trying = code.name.isEmpty ? "your Mac" : code.name
        (problem, missed) = (nil, nil)
        camera.stop()
        Task {
            problem = await remote.pair(code)
            if problem != nil { missed = code }
            trying = nil
            if problem == nil { close?() } else { await camera.start() }
        }
    }
}

struct Corners: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let arm: CGFloat = 30, round: CGFloat = 24
        for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0), (r.maxX, r.maxY, -1.0, -1.0), (r.minX, r.maxY, 1.0, -1.0)] {
            p.move(to: CGPoint(x: x, y: y + dy * (round + arm)))
            p.addLine(to: CGPoint(x: x, y: y + dy * round))
            p.addQuadCurve(to: CGPoint(x: x + dx * round, y: y), control: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + dx * (round + arm), y: y))
        }
        return p
    }
}

/// Looks for a code. Nothing it sees is kept.
@MainActor @Observable
final class Camera: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    private(set) var runs = false
    private(set) var isDenied = false
    @ObservationIgnored var found: (String) -> Void = { _ in }
    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let queue = DispatchQueue(label: "omux.camera")
    @ObservationIgnored private var ready = false

    func start() async {
        guard AVCaptureDevice.default(for: .video) != nil else { return }
        guard await AVCaptureDevice.requestAccess(for: .video) else { isDenied = true; return }
        isDenied = false
        if !ready {
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            guard output.availableMetadataObjectTypes.contains(.qr) else { return }
            output.metadataObjectTypes = [.qr]
            ready = true
        }
        runs = true
        queue.async { [session] in if !session.isRunning { session.startRunning() } }
    }

    func stop() {
        runs = false
        queue.async { [session] in if session.isRunning { session.stopRunning() } }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        let text = objects.lazy.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }.first
        MainActor.assumeIsolated { if let text, runs { found(text) } }
    }
}

private struct CameraView: UIViewRepresentable {
    let camera: Camera
    final class Preview: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }
    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        if let layer = view.layer as? AVCaptureVideoPreviewLayer { layer.session = camera.session; layer.videoGravity = .resizeAspectFill }
        return view
    }
    func updateUIView(_ view: Preview, context: Context) {}
}
