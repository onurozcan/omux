import AppKit
import AVFoundation
import ImageIO
import OmuxCore
import UniformTypeIdentifiers

/// Offline production options. A provider renderer is a separate, explicit choice.
enum LocalMedia {
    static func render(_ step: FlowStep, inputs: [URL], file: URL, searchPath: String) throws {
        let images = inputs.filter { FlowLibrary.type($0).conforms(to: .image) }
        let audio = inputs.filter { FlowLibrary.type($0).conforms(to: .audio) }
        let script = step.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        switch step.node {
        case .image: try poster(script, background: images.first, to: file)
        case .music: try score(script, seconds: step.seconds, to: file)
        case .voice:
            guard !script.isEmpty else { throw FlowProblem("Write a voiceover or connect a script to {{input}}.") }
            let text = file.deletingLastPathComponent().appendingPathComponent(".speech-\(UUID()).txt")
            try Data(script.replacingOccurrences(of: "[[", with: "[").utf8).write(to: text, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: text) }
            try execute("/usr/bin/say", ["-f", text.path, "-o", file.path])
        case .video: try movie(script, images: images, audio: audio, duration: step.seconds, file: file, searchPath: searchPath)
        default: throw FlowProblem("Choose a media task first.")
        }
    }

    static func validate(_ file: URL, kind: FlowKind) async throws {
        let bad = FlowProblem("The renderer did not produce a readable \(kind.rawValue.lowercased()) file.")
        if kind == .image {
            guard thumbnail(file, pixels: 128) != nil else { throw bad }
        } else {
            let asset = AVURLAsset(url: file)
            let tracks = try await asset.loadTracks(withMediaType: kind == .video ? .video : .audio)
            guard !tracks.isEmpty, try await asset.load(.duration).seconds > 0 else { throw bad }
        }
    }

    static func thumbnail(_ file: URL, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary)
    }

    private static func execute(_ binary: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let result = ChildProcess.run(process, timeout: 600)
        guard result.status == 0 else {
            let error = String(decoding: result.err.suffix(900), as: UTF8.self)
            throw FlowProblem(error.isEmpty ? "Renderer exited with code \(result.status)." : error)
        }
    }

    /// A 9:16 title card. The first line is the title, the next lines are a subtitle.
    private static func poster(_ text: String, background: URL?, to file: URL) throws {
        let size = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let rgb = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: 1080, height: 1920, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw FlowProblem("Could not create the poster.") }
        let start = CGPoint(x: 0, y: 0), end = CGPoint(x: 0, y: 1920)
        func gradient(_ colors: [CGColor], _ to: CGPoint) {
            if let g = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil) {
                context.drawLinearGradient(g, start: start, end: to, options: [.drawsAfterEndLocation])
            }
        }
        if let background {
            guard let image = thumbnail(background, pixels: 3000) else { throw FlowProblem("Cannot read the selected background image.") }
            let factor = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
            let w = CGFloat(image.width) * factor, h = CGFloat(image.height) * factor
            context.draw(image, in: CGRect(x: (size.width - w)/2, y: (size.height - h)/2, width: w, height: h))
        } else {
            let hue = CGFloat(text.utf8.reduce(138) { ($0 &* 31 &+ Int($1)) % 360 }) / 360
            func color(_ shift: CGFloat, _ brightness: CGFloat) -> CGColor {
                NSColor(calibratedHue: (hue + shift).truncatingRemainder(dividingBy: 1), saturation: 0.55, brightness: brightness, alpha: 1).cgColor
            }
            gradient([color(0.19, 0.2), color(0.09, 0.98), color(0, 0.32)], end)
            context.setFillColor(NSColor(calibratedWhite: 1, alpha: 0.83).cgColor)
            context.fillEllipse(in: CGRect(x: 330, y: 936, width: 510, height: 510))
            for row in 0..<11 {
                let y = CGFloat(844 - row * 44)
                context.setFillColor(color(CGFloat(row) * 0.012, 0.77 - CGFloat(row) * 0.05))
                context.move(to: start)
                for x in stride(from: 0, through: 1080, by: 9) {
                    let offset = sin(CGFloat(x) * 0.004 + CGFloat(row) * 0.38) * 110
                    context.addLine(to: CGPoint(x: CGFloat(x), y: y + offset + CGFloat(x) * 0.13))
                }
                context.addLine(to: CGPoint(x: 1080, y: 0))
                context.closePath()
                context.fillPath()
            }
        }
        if !text.isEmpty {
            gradient([NSColor.black.withAlphaComponent(0.93).cgColor, NSColor.clear.cgColor], CGPoint(x: 0, y: 1040))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            let lines = text.split(separator: "\n", maxSplits: 1)
            func draw(_ string: String, size: CGFloat, weight: NSFont.Weight, bottom: CGFloat, height: CGFloat) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byWordWrapping
                let label = NSAttributedString(string: string, attributes: [
                    .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: size, weight: weight), .paragraphStyle: paragraph])
                let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine]
                let box = label.boundingRect(with: CGSize(width: 920, height: height), options: options)
                label.draw(with: CGRect(x: 80, y: bottom, width: 920, height: min(height, ceil(box.height) + 6)), options: options)
            }
            if let title = lines.first { draw(String(title.prefix(135)), size: title.count > 44 ? 72 : 99, weight: .bold, bottom: lines.count > 1 ? 345 : 120, height: 430) }
            if lines.count > 1 { draw(String(lines[1].prefix(240)), size: 44, weight: .medium, bottom: 94, height: 221) }
        }
        guard let image = context.makeImage(), let writer = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw FlowProblem("Could not encode the poster.") }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw FlowProblem("Could not save the poster.") }
    }

    private static func movie(_ text: String, images: [URL], audio: [URL], duration: Int, file: URL, searchPath: String) throws {
        let paths = searchPath.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        guard let binary = paths.filter({ $0.hasPrefix("/") }).map({ $0 + "/ffmpeg" }).first(where: FileManager.default.isExecutableFile) else {
            throw FlowProblem("Install FFmpeg for local video or choose Agent tools.")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omux-film-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let captions = text.components(separatedBy: "\n---\n")
        let n = max(images.count, captions.count)
        guard n <= 12, audio.count <= 2 else { throw FlowProblem("Use up to 12 cards and two audio tracks per clip.") }
        let length = Double(duration) / Double(n)
        var args = ["-nostdin", "-loglevel", "error", "-n"], filters = [String]()
        for i in 0..<n {
            let still = dir.appendingPathComponent("card-\(i).png")
            let caption = captions.indices.contains(i) ? captions[i] : ""
            try autoreleasepool { try poster(caption, background: images.isEmpty ? nil : images[i % images.count], to: still) }
            args += ["-loop", "1", "-framerate", "24", "-t", String(length), "-i", still.path]
            let fadeIn = i == 0 ? "" : "fade=in:d=0.2,"
            filters.append("[\(i):v]scale=720:1280,setsar=1,\(fadeIn)fade=out:st=\(max(0, length - 0.25)):d=0.25[v\(i)]")
        }
        for url in audio { args += ["-protocol_whitelist", "file", "-i", url.path] }
        filters.append((0..<n).map { "[v\($0)]" }.joined() + "concat=n=\(n):v=1:a=0[film]")
        if audio.count == 2 { filters.append("[\(n):a][\(n+1):a]amix=inputs=2:duration=longest:weights='1 0.4'[mix]") }
        args += ["-filter_complex", filters.joined(separator: ";"), "-map", "[film]"]
        if !audio.isEmpty { args += ["-map", audio.count == 2 ? "[mix]" : "\(n):a", "-c:a", "aac"] }
        args += ["-t", String(duration), "-c:v", "libx264", "-preset", "veryfast", "-threads", "3",
                 "-pix_fmt", "yuv420p", "-movflags", "+faststart", file.path]
        try execute(binary, args)
    }

    /// A small instrumental bed with a tempo and key determined by the brief.
    private static func score(_ text: String, seconds: Int, to file: URL) throws {
        let rate = 44100.0, frames = Int(rate) * seconds
        let mood = text.lowercased()
        let minor = ["dark", "tense", "thriller", "sad", "minor"].contains(where: mood.contains)
        let bpm = ["fast", "bright", "upbeat", "dance"].contains(where: mood.contains) ? 128.0 : minor ? 88.0 : 72.0
        let root = 110.0 * pow(2, Double(text.utf8.reduce(0) { ($0 + Int($1)) % 8 }) / 12)
        let chords = minor ? [[0,3,7],[-4,0,3],[-2,2,5],[-5,-2,2]] : [[0,4,7],[7,11,14],[-3,0,4],[5,9,12]]
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
              let samples = buffer.floatChannelData?[0] else { throw FlowProblem("Could not initialize audio.") }
        let audio = try AVAudioFile(forWriting: file, settings: format.settings)
        let notes = chords.map { chord in chord.map { 2 * Double.pi * root * pow(2, Double($0)/12) } }
        for offset in stride(from: 0, to: frames, by: 4096) {
            let batch = min(4096, frames - offset)
            buffer.frameLength = AVAudioFrameCount(batch)
            for j in 0..<batch {
                let t = Double(offset + j) / rate, beat = t * bpm / 60
                let chord = notes[Int(beat / 4) % notes.count]
                let bar = beat.truncatingRemainder(dividingBy: 4)
                let pulse = beat.truncatingRemainder(dividingBy: 0.5)
                let fade = min(1, t * 4, Double(seconds) - t)
                let pad = (sin(chord[0]*t) + sin(chord[1]*t) + sin(chord[2]*t)) * sin(bar * .pi / 4)
                let bell = sin(chord[Int(beat*2) % 3] * t * 2) * exp(-pulse*8) * min(1, pulse*80)
                samples[j] = Float((0.11 * pad + 0.24 * bell) * fade)
            }
            try audio.write(from: buffer)
        }
    }
}
