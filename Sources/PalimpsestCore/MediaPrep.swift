// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(UIKit)
import UIKit
import ImageIO
import UniformTypeIdentifiers
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif

/// In-memory image preparation (decode, EXIF orientation, scale, crop, strip metadata).
/// Plaintext bytes never touch disk outside the encrypted container.
public enum ImagePrep {
    public static let maxSide = 2048
    public static let thumbSide = 360
    public static let maxInput = 40 * 1024 * 1024

    public struct Prepared: Equatable, Sendable {
        public let jpeg: [UInt8]
        public let thumbnail: [UInt8]
        public let width: Int
        public let height: Int

        public init(jpeg: [UInt8], thumbnail: [UInt8], width: Int, height: Int) {
            self.jpeg = jpeg
            self.thumbnail = thumbnail
            self.width = width
            self.height = height
        }
    }

    #if canImport(UIKit)
    /// Decodes, applies EXIF orientation plus `extraRotation`, scales down, re-encodes as JPEG.
    /// Re-encoding drops every EXIF tag including GPS location.
    public static func prepare(source: [UInt8], extraRotation: Int = 0) throws -> Prepared {
        let img = try load(source: source, extraRotation: extraRotation)
        return try finish(image: img, cropNormalized: nil)
    }

    /// Decodes, turns upright and scales down for the crop screen.
    public static func load(source: [UInt8], extraRotation: Int = 0) throws -> UIImage {
        guard let cgSource = CGImageSourceCreateWithData(Data(source) as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(cgSource, 0, nil) else {
            throw CoreError.invalid("not an image")
        }
        let orientation = exifOrientation(cgSource)
        let rotated = applyOrientation(cgImage, orientation: orientation, extraRotation: extraRotation)
        return fit(UIImage(cgImage: rotated), maxDimension: maxSide)
    }

    /// Turns `image` clockwise by `quarterTurns` * 90 degrees.
    public static func turned(_ image: UIImage, quarterTurns: Int) -> UIImage {
        let normalized = ((quarterTurns % 4) + 4) % 4
        if normalized == 0 { return image }
        let radians = CGFloat(normalized) * (.pi / 2.0)
        let newSize = normalized % 2 == 1
            ? CGSize(width: image.size.height, height: image.size.width)
            : image.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: newSize.width / 2.0, y: newSize.height / 2.0)
            cg.rotate(by: radians)
            image.draw(in: CGRect(
                x: -image.size.width / 2.0,
                y: -image.size.height / 2.0,
                width: image.size.width,
                height: image.size.height
            ))
        }
    }

    /// Crops `image` to normalized rect `crop` (fractions 0..1 of width/height) and encodes JPEG + thumbnail.
    public static func finish(image: UIImage, cropNormalized: CGRect?) throws -> Prepared {
        let out: UIImage
        if let crop = cropNormalized, crop.width > 0, crop.height > 0 {
            let w = image.size.width
            let h = image.size.height
            let x = min(max(Int((crop.minX * w).rounded()), 0), max(0, Int(w) - 1))
            let y = min(max(Int((crop.minY * h).rounded()), 0), max(0, Int(h) - 1))
            let cw = min(max(Int((crop.width * w).rounded()), 1), max(1, Int(w) - x))
            let ch = min(max(Int((crop.height * h).rounded()), 1), max(1, Int(h) - y))
            let rect = CGRect(x: x, y: y, width: cw, height: ch)
            if let cg = image.cgImage?.cropping(to: rect) {
                out = UIImage(cgImage: cg, scale: 1.0, orientation: .up)
            } else {
                out = image
            }
        } else {
            out = image
        }
        let thumbImg = fit(out, maxDimension: thumbSide)
        guard let mainJpeg = encodeJpeg(out, quality: 0.85),
              let thumbJpeg = encodeJpeg(thumbImg, quality: 0.75) else {
            throw CoreError.invalid("cannot encode image")
        }
        return Prepared(
            jpeg: Array(mainJpeg),
            thumbnail: Array(thumbJpeg),
            width: Int(out.size.width.rounded()),
            height: Int(out.size.height.rounded())
        )
    }

    public static func decode(_ bytes: [UInt8]) -> UIImage? {
        guard let cgSource = CGImageSourceCreateWithData(Data(bytes) as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(cgSource, 0, nil) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    public static func decode(_ bytes: [UInt8], maxSide: Int) -> UIImage? {
        guard let cgSource = CGImageSourceCreateWithData(Data(bytes) as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(cgSource, 0, opts as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        return decode(bytes)
    }

    public static func thumbnail(image: UIImage) -> [UInt8] {
        let t = fit(image, maxDimension: thumbSide)
        return Array(encodeJpeg(t, quality: 0.75) ?? Data())
    }

    private static func exifOrientation(_ source: CGImageSource) -> Int {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (props?[kCGImagePropertyOrientation] as? Int) ?? 1
    }

    private static func applyOrientation(_ cgImage: CGImage, orientation: Int, extraRotation: Int) -> CGImage {
        // Normalize EXIF orientation values 1..8 to clockwise degrees (0, 90, 180, 270).
        let exifDegrees: Int
        switch orientation {
        case 3, 4: exifDegrees = 180
        case 6, 5: exifDegrees = 90
        case 8, 7: exifDegrees = 270
        default: exifDegrees = 0
        }
        let total = ((exifDegrees + extraRotation) % 360 + 360) % 360
        if total == 0 { return cgImage }
        let img = UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
        let quarterTurns = total / 90
        guard let rotated = turned(img, quarterTurns: quarterTurns).cgImage else { return cgImage }
        return rotated
    }

    private static func fit(_ image: UIImage, maxDimension: Int) -> UIImage {
        let w = image.size.width
        let h = image.size.height
        let longest = max(w, h)
        if longest <= CGFloat(maxDimension) { return image }
        let scale = CGFloat(maxDimension) / longest
        let newSize = CGSize(
            width: max(1, Int((w * scale).rounded())),
            height: max(1, Int((h * scale).rounded()))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    private static func encodeJpeg(_ image: UIImage, quality: CGFloat) -> Data? {
        image.jpegData(compressionQuality: quality)
    }
    #endif
}

/// File picking and media probing with 8 MiB attachment cap (largest chaff burst, spec §9).
public enum FilePrep {
    public static let maxBytes = 8 * 1024 * 1024
    public static let maxMB = maxBytes / (1024 * 1024)

    public struct Picked: Equatable, Sendable {
        public let bytes: [UInt8]
        public let mime: String
        public let name: String

        public init(bytes: [UInt8], mime: String, name: String) {
            self.bytes = bytes
            self.mime = mime
            self.name = name
        }
    }

    public struct Probe: Equatable, Sendable {
        public let durationMs: Int64
        public let width: Int
        public let height: Int
        public let thumbnail: [UInt8]?

        public init(durationMs: Int64, width: Int, height: Int, thumbnail: [UInt8]?) {
            self.durationMs = durationMs
            self.width = width
            self.height = height
            self.thumbnail = thumbnail
        }
    }

    /// Reads picked URL data without exceeding `maxBytes`.
    public static func read(url: URL) throws -> Picked {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .nameKey, .contentTypeKey])
        if let size = values.fileSize, size > maxBytes {
            throw CoreError.tooLarge(UInt64(size))
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.count > maxBytes {
            throw CoreError.tooLarge(UInt64(data.count))
        }
        let name = url.lastPathComponent
        let mime = values.contentType?.preferredMIMEType ?? mimeForExtension(url.pathExtension)
        return Picked(bytes: Array(data), mime: mime, name: name)
    }

    public static func mimeForExtension(_ ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "m4a": return "audio/mp4"
        case "aac": return "audio/aac"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "pdf": return "application/pdf"
        case "txt", "md": return "text/plain"
        default: return "application/octet-stream"
        }
    }

    /// Probes metadata for video/audio data.
    public static func probe(bytes: [UInt8], video: Bool, tempDir: URL? = nil) -> Probe? {
        #if canImport(AVFoundation)
        // Write to a temporary file only for AVAsset probing? We avoid disk writes for vault data.
        // AVAsset requires URL; for in-memory audio/video we attempt AVURLAsset only if a temp URL is explicitly provided.
        guard let dir = tempDir else { return Probe(durationMs: 0, width: 0, height: 0, thumbnail: nil) }
        let tmpURL = dir.appendingPathComponent("probe-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        do {
            try Data(bytes).write(to: tmpURL)
            let asset = AVURLAsset(url: tmpURL)
            let durationSec = CMTimeGetSeconds(asset.duration)
            let durationMs = durationSec.isFinite && durationSec > 0 ? Int64(durationSec * 1000.0) : 0
            if !video {
                return Probe(durationMs: durationMs, width: 0, height: 0, thumbnail: nil)
            }
            var w = 0
            var h = 0
            if let track = asset.tracks(withMediaType: .video).first {
                let size = track.naturalSize.applying(track.preferredTransform)
                w = Int(abs(size.width).rounded())
                h = Int(abs(size.height).rounded())
            }
            var thumb: [UInt8]? = nil
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) {
                thumb = ImagePrep.thumbnail(image: UIImage(cgImage: cg))
            }
            return Probe(durationMs: durationMs, width: w, height: h, thumbnail: thumb)
        } catch {
            return nil
        }
        #else
        return Probe(durationMs: 0, width: 0, height: 0, thumbnail: nil)
        #endif
    }
}

/// Injectable clipboard interface so unit tests never touch UIPasteboard.
public protocol ClipboardProviding {
    var currentLabel: String? { get }
    func setSensitiveText(_ text: String, label: String)
    func clear(label: String, onlyIfOurs: Bool)
}

public final class SystemClipboardProvider: ClipboardProviding {
    public init() {}
    public var currentLabel: String? { "palimpsest" }
    public func setSensitiveText(_ text: String, label: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }
    public func clear(label: String, onlyIfOurs: Bool) {
        #if canImport(UIKit)
        if onlyIfOurs && currentLabel != label { return }
        UIPasteboard.general.items = []
        #endif
    }
}

/// Clipboard guard: copies text, schedules auto-clear after 60s, clears on lock (ported from ClipboardGuard.kt).
public final class ClipboardGuard {
    public static let clearAfterMs: UInt64 = 60_000
    public static let label = "palimpsest"

    private let clipboard: ClipboardProviding
    private let settings: AppSettings
    private let scheduler: (TimeInterval, @escaping () -> Void) -> Void
    private let canceler: () -> Void
    private var clearGeneration: Int = 0
    private var isForegroundProvider: () -> Bool
    private let lock = NSLock()

    public init(
        clipboard: ClipboardProviding = SystemClipboardProvider(),
        settings: AppSettings,
        isForeground: @escaping () -> Bool = { true },
        scheduler: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, block in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
        },
        canceler: @escaping () -> Void = {}
    ) {
        self.clipboard = clipboard
        self.settings = settings
        self.isForegroundProvider = isForeground
        self.scheduler = scheduler
        self.canceler = canceler
    }

    public func copy(_ text: String, currentSettings: AppSettings.Values? = nil) {
        let values = currentSettings ?? settings.current
        lock.lock()
        clearGeneration += 1
        let gen = clearGeneration
        lock.unlock()

        clipboard.setSensitiveText(text, label: Self.label)
        if values.clearClipboard {
            let fg = isForegroundProvider
            scheduler(Double(Self.clearAfterMs) / 1000.0) { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let current = self.clearGeneration
                self.lock.unlock()
                if current == gen {
                    self.clipboard.clear(label: Self.label, onlyIfOurs: fg())
                }
            }
        }
    }

    public func clearOnLock() {
        lock.lock()
        clearGeneration += 1
        lock.unlock()
        if isForegroundProvider() {
            clipboard.clear(label: Self.label, onlyIfOurs: true)
        }
    }
}

/// Private crash report storage without vault contents or device identifiers (ported from CrashLog.kt).
public final class CrashLog {
    private static let fileName = "crash.txt"
    private static let maxCauses = 8
    private static let maxFrames = 60
    private static let maxMessage = 200

    private let fileURL: URL

    public init(directory: URL) {
        self.fileURL = directory.appendingPathComponent(Self.fileName)
    }

    public func writeReport(version: String, threadName: String, error: Error, frames: [String] = []) {
        let nsError = error as NSError
        var out = "Palimpsest \(version)\n"
        out += "Thread: \(threadName)\n"
        let msg = String((nsError.localizedDescription).prefix(Self.maxMessage))
        out += "\(String(describing: type(of: error))): \(msg)\n"
        for frame in frames.prefix(Self.maxFrames) {
            out += "    at \(frame)\n"
        }
        if frames.count > Self.maxFrames {
            out += "    … \(frames.count - Self.maxFrames) more\n"
        }
        try? out.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    public func read() -> String? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return try? String(contentsOf: fileURL, encoding: .utf8)
    }

    public func delete() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Optional key file helper (digest only, never retained; ported from Keyfile.kt).
public struct Keyfile: Equatable, Sendable {
    public let name: String
    public let digest: [UInt8]

    public init(name: String, digest: [UInt8]) {
        self.name = name
        self.digest = digest
    }
}

public enum Keyfiles {
    public static let headBytes = 1024 * 1024
    public static let newSize = 64

    public static func read(url: URL) throws -> Keyfile {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: headBytes) ?? Data()
        let bytes = Array(head)
        guard !bytes.isEmpty else { throw CoreError.invalid("empty key file") }
        let digest = try keyfileDigest(fileHead: bytes)
        return Keyfile(name: url.lastPathComponent, digest: digest)
    }

    public static func create(url: URL) throws -> Keyfile {
        let bytes = RandomBytes.bytes(newSize)
        try Data(bytes).write(to: url, options: .atomic)
        let digest = try keyfileDigest(fileHead: bytes)
        return Keyfile(name: url.lastPathComponent, digest: digest)
    }

    public static func makeRandomDeterministic() throws -> (bytes: [UInt8], keyfile: Keyfile) {
        let bytes = RandomBytes.bytes(newSize)
        let digest = try keyfileDigest(fileHead: bytes)
        return (bytes, Keyfile(name: "keyfile", digest: digest))
    }
}
