import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

private actor AssetPosters {
    static let shared = AssetPosters()
    private let cache = NSCache<NSString, CGImage>()

    private init() { cache.totalCostLimit = 16 * 1024 * 1024 }

    func image(root: String, file: String) async -> CGImage? {
        guard !Task.isCancelled, let url = try? FlowLibrary(root: root).existing(file) else { return nil }
        let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let key = (url.path + String(stamp?.timeIntervalSince1970 ?? 0)) as NSString
        if let value = cache.object(forKey: key) { return value }
        let type = FlowLibrary.type(url)
        let image: CGImage?
        if type.conforms(to: .movie) {
            let reader = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            reader.appliesPreferredTrackTransform = true
            reader.maximumSize = CGSize(width: 264, height: 264)
            // The nearest keyframe is often the black frame at the start of a fade.
            reader.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
            reader.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)
            let duration = try? await reader.asset.load(.duration)
            let position = min(0.4, (duration?.seconds ?? 1) / 2)
            image = try? await reader.image(at: CMTime(seconds: position, preferredTimescale: 600)).image
        } else if type.conforms(to: .image) { image = LocalMedia.thumbnail(url, pixels: 264) }
        else { return nil }
        if let image { cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height) }
        return image
    }
}

struct FlowThumbnail: View {
    let root: String
    let file: String
    @State private var preview: CGImage?

    var body: some View {
        let type = FlowLibrary.type(URL(fileURLWithPath: file))
        let icon = type.conforms(to: .movie) ? "film" : type.conforms(to: .audio) ? "waveform" : type.conforms(to: .image) ? "photo" : "doc.text"
        RoundedRectangle(cornerRadius: 7).fill(WorkspaceStyle.hover)
            .overlay {
                if let preview { Image(decorative: preview, scale: 1).resizable().scaledToFill() }
                else { Image(systemName: icon).foregroundStyle(type.conforms(to: .audio) ? WorkspaceStyle.violet : WorkspaceStyle.ice) }
            }.clipShape(RoundedRectangle(cornerRadius: 7))
            .task(id: root + "/" + file) {
                preview = nil
                let image = await AssetPosters.shared.image(root: root, file: file)
                if !Task.isCancelled { preview = image }
            }
    }
}

struct FlowAssetLibraryView: View {
    let root: String
    var selection: Binding<[String]>?
    var subset: [String]?
    @Environment(\.dismiss) private var dismiss
    @State private var files = [String]()
    @State private var selected: String?
    @State private var query = ""
    @State private var issue = ""
    @State private var busy = false
    @State private var filter = 0
    @State private var revision = 0

    private var filtered: [String] {
        files.filter { file in
            (query.isEmpty || file.localizedCaseInsensitiveContains(query)) &&
                (filter == 0 || file.hasPrefix((filter == 1 ? FlowLibrary.references : FlowLibrary.outputs) + "/"))
        }
    }

    var body: some View {
        let items = filtered
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.stack").foregroundStyle(WorkspaceStyle.accent)
                Text(subset == nil ? "Project assets" : "Task files").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if subset == nil {
                    Button("Import files…") { add() }.disabled(busy)
                    Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(busy).help("Refresh files")
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 10) {
                    TextField("Find a file", text: $query).textFieldStyle(.roundedBorder)
                    if subset == nil {
                        Picker("", selection: $filter) {
                            Text("All").tag(0)
                            Text("References").tag(1)
                            Text("Outputs").tag(2)
                        }.pickerStyle(.segmented).labelsHidden()
                    }
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(items, id: \.self) { file in row(file) }
                        }
                    }
                    if let selection { Text("\(selection.wrappedValue.count) attached · Check files to share with this task").font(.caption).foregroundStyle(.secondary) }
                }.padding(12).frame(width: 264)
                Divider()
                if let selected, items.contains(selected) {
                    AssetDetail(root: root, file: selected).id(selected)
                } else {
                    ContentUnavailableView("No files yet", systemImage: "photo.stack",
                        description: Text(subset == nil ? "Import references or run a creative task. Files are kept in omux-assets inside this project." : "No matching task files."))
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(WorkspaceStyle.amber).padding(10) }
        }.frame(width: 740, height: 510).background(WorkspaceStyle.background)
            .task(id: revision) {
                let lib = FlowLibrary(root: root)
                let values: [String]
                if let subset { values = subset }
                else { values = await Task.detached { lib.list() }.value }
                guard !Task.isCancelled else { return }
                var seen = Set<String>()
                files = values.filter { seen.insert($0).inserted }
                if !files.contains(selected ?? "") { selected = files.first }
            }
            .onChange(of: items) { _, items in if !items.contains(selected ?? "") { selected = items.first } }
    }

    private func row(_ file: String) -> some View {
        HStack(spacing: 7) {
            if let selection {
                Toggle("Attach", isOn: Binding(get: { selection.wrappedValue.contains(file) }, set: { on in
                    var list = selection.wrappedValue.filter { $0 != file }
                    if on { list.append(file) }
                    selection.wrappedValue = list
                })).labelsHidden().toggleStyle(.checkbox)
            }
            Button { selected = file } label: {
                HStack(spacing: 8) {
                    FlowThumbnail(root: root, file: file).frame(width: 34, height: 41)
                    VStack(alignment: .leading, spacing: 3) {
                        Text((file as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text((file as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.padding(6).background(selected == file ? WorkspaceStyle.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = "Copy to project"
        guard panel.runModal() == .OK else { return }
        let inputs = panel.urls, library = FlowLibrary(root: root)
        busy = true
        Task {
            let result = await Task.detached { () -> ([String], String) in
                var imported = [String](), errors = [String]()
                for input in inputs {
                    do { imported.append(try library.add(input)) }
                    catch { errors.append(error.localizedDescription) }
                }
                return (imported, errors.joined(separator: "\n"))
            }.value
            if let selection { selection.wrappedValue += result.0 }
            filter = 0
            query = ""
            selected = result.0.first
            issue = result.1
            busy = false
            revision += 1
        }
    }
}

private struct AssetDetail: View {
    let root: String
    let file: String
    @State private var url: URL?
    @State private var text: String?
    @State private var error: String?
    var body: some View {
        VStack(spacing: 10) {
            if let url {
                let type = FlowLibrary.type(url)
                if let text {
                    ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14) }
                } else if type.conforms(to: .audio) || type.conforms(to: .movie) { PlayerView(url: url) }
                else { QuickLookView(url: url) }
                HStack {
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            } else if let error { Text(error).foregroundStyle(.secondary) }
            else { ProgressView().controlSize(.small) }
        }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                do {
                    let library = FlowLibrary(root: root)
                    let info = try await Task.detached {
                        let value = try library.existing(file)
                        let raw = ["md", "txt"].contains(value.pathExtension.lowercased()) ? try FlowLibrary.text(value, limit: 120_000) : nil
                        return (value, raw)
                    }.value
                    url = info.0
                    text = info.1
                } catch { self.error = error.localizedDescription }
            }
    }
}
