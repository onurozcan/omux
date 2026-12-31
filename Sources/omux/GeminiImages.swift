import AppKit
import ImageIO
import OmuxCore
import UniformTypeIdentifiers

/// The images named in a prompt, as Gemini takes them: their contents, next to the text. A path
/// alone reaches the model as words, and the CLI may not read files outside the project.
struct GeminiImages: Sendable {
    struct Picture: Equatable, Sendable {
        let type: String
        let data: Data
        var block: [String: Any] { ["type": "image", "mimeType": type, "data": data.base64EncodedString()] }
    }

    var pictures: [Picture] = []
    /// Images that couldn't be read or didn't fit; the prompt still names their paths.
    var leftOut = 0

    /// The most one prompt carries. The API takes 20 MB a request, base64 and conversation included.
    static let limit = 12 * 1024 * 1024
    /// Larger files, and types the API doesn't take, go as a JPEG at most this many pixels long.
    static let longestSide = 3072
    private static let small = 1536 * 1024
    private static let accepted: Set<String> = ["image/png", "image/jpeg", "image/webp", "image/heic", "image/heif"]

    /// Reads and converts files, so not for the main thread.
    static func read(from text: String, limit: Int = limit) -> GeminiImages {
        var found = GeminiImages(), room = limit
        for path in TranscriptParser.imageFiles(in: text) {
            guard let picture = picture(at: path), picture.data.count <= room else { found.leftOut += 1; continue }
            room -= picture.data.count
            found.pictures.append(picture)
        }
        return found
    }

    static func picture(at path: String) -> Picture? {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let size = values.fileSize, size <= 200 * 1024 * 1024,
              // The file's contents decide what it is, not its name.
              let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let kind = CGImageSourceGetType(source) as String? else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let side = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? .max, properties?[kCGImagePropertyPixelHeight] as? Int ?? .max)
        if let type = UTType(kind)?.preferredMIMEType, accepted.contains(type), size <= small, side <= longestSide,
           let data = try? Data(contentsOf: url) {
            return Picture(type: type, data: data)
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: longestSide,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              // JPEG has no transparency; without a white ground a clear one turns black.
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(frame)
        context.draw(image, in: frame)
        guard let flat = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: flat).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return nil }
        return Picture(type: "image/jpeg", data: data)
    }
}
