import Foundation
import UniformTypeIdentifiers

struct FlowLibrary {
    let root: String
    static let folder = "omux-assets"
    static let outputs = "Outputs"
    static let references = "References"

    var directory: URL {
        URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath()
            .appendingPathComponent(Self.folder, isDirectory: true)
    }

    /// File references stored in Workflows.json always have two components.
    /// Never follow a symlink inserted into an imported project or a generated output.
    private func subfolder(_ name: String, create: Bool) throws -> URL {
        guard [Self.outputs, Self.references].contains(name), root.hasPrefix("/"),
              (try? directory.deletingLastPathComponent().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        else { throw FlowProblem("The project’s asset folder is unavailable.") }
        let target = directory.appendingPathComponent(name, isDirectory: true)
        for dir in [directory, target] {
            if create && !FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            }
            let attrs = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attrs.isDirectory == true && attrs.isSymbolicLink != true else { throw FlowProblem("Use a project asset folder without symbolic links.") }
        }
        return target
    }

    static func outputName(_ url: URL) -> String { outputs + "/" + url.lastPathComponent }

    func existing(_ reference: String) throws -> URL {
        let parts = reference.components(separatedBy: "/")
        guard parts.count == 2, !parts[1].isEmpty, !parts[1].hasPrefix("."), !reference.utf8.contains(0)
        else { throw FlowProblem("Invalid asset reference.") }
        let url = try subfolder(parts[0], create: false).appendingPathComponent(parts[1])
        guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true, (attrs.fileSize ?? 0) > 0 else {
            throw FlowProblem("Missing or empty asset “\(parts[1])”. Check the project files or run the source task again.")
        }
        return url
    }

    func destination(for step: FlowStep, item: Int) throws -> URL {
        let safe = step.name.split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
        let name = String((safe.isEmpty ? step.node.rawValue : safe).prefix(42))
        let suffix = step.node == .voice && step.useAgentTools == true ? "wav" : step.node.suffix
        return try subfolder(Self.outputs, create: true)
            .appendingPathComponent("\(name)-\(String(format: "%03d", item))-\(UUID().uuidString.prefix(8)).\(suffix)")
    }

    func add(_ source: URL) throws -> String {
        let attrs = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, (attrs.fileSize ?? 0) > 0,
              !source.lastPathComponent.hasPrefix(".") else { throw FlowProblem("Select a nonempty reference file.") }
        let folder = try subfolder(Self.references, create: true)
        var target = folder.appendingPathComponent(source.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(source.lastPathComponent)")
        }
        try FileManager.default.copyItem(at: source, to: target)
        return Self.references + "/" + target.lastPathComponent
    }

    func list() -> [String] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        var entries: [(String, Date)] = []
        for name in [Self.references, Self.outputs] {
            guard let folder = try? subfolder(name, create: false),
                  let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { continue }
            for url in files {
                guard let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                entries.append((name + "/" + url.lastPathComponent, info.contentModificationDate ?? .distantPast))
            }
        }
        return entries.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func text(_ file: URL, limit: Int) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return String(decoding: try handle.read(upToCount: limit) ?? Data(), as: UTF8.self)
    }

    static func type(_ file: URL) -> UTType { UTType(filenameExtension: file.pathExtension) ?? .data }
}
