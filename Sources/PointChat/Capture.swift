import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Takes the picture of the chosen part of the screen and keeps it where Orca can read it.
enum Capture {
    struct Failed: Error {}

    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/PointChat/shots")

    /// macOS lets an app see other apps' windows only after the person allows it under
    /// Privacy & Security > Screen & System Audio Recording.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Makes macOS show its own question once and puts the app in that list. Asking the
    /// screenshot service for what is on screen is a second way in, in case the first does nothing.
    static func askForPermission() {
        CGRequestScreenCaptureAccess()
        Task.detached {
            _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
    }

    /// A picture of that part of the screen, without this app's own windows (the blue outline
    /// and the chat window may lie over it). `rect` is in top-left based screen points.
    static func shoot(_ rect: CGRect) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        sweep()
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let name = "point-\(stamp.string(from: Date()))-\(String(format: "%04x", Int.random(in: 0...0xffff)))"
        return try save(fit(try await grab(rect.integral)), as: name)
    }

    /// The picture comes from macOS's own screenshot service, inside this app. (The
    /// `screencapture` command was tried first: started from an app it often never exits.)
    private static func grab(_ rect: CGRect) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        guard let display = content.displays.first(where: { $0.frame.contains(centre) }) ?? content.displays.first else {
            throw Failed()
        }
        let part = rect.intersection(display.frame)
        guard !part.isNull, part.width >= 2, part.height >= 2 else { throw Failed() }

        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let settings = SCStreamConfiguration()
        settings.sourceRect = part.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let scale = CGFloat(filter.pointPixelScale)
        settings.width = Int(part.width * scale)
        settings.height = Int(part.height * scale)
        settings.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings)
    }

    /// A Retina screenshot of a big window is far larger than a bot can use: the long side is
    /// kept at 2000 pixels at most.
    private static func fit(_ image: CGImage) -> CGImage {
        let maxSide = 2000.0
        let longest = Double(max(image.width, image.height))
        guard longest > maxSide else { return image }
        let scale = maxSide / longest
        let width = Int((Double(image.width) * scale).rounded())
        let height = Int((Double(image.height) * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// PNG, or JPEG when the PNG is still heavy (a photo or a video frame).
    private static func save(_ image: CGImage, as name: String) throws -> URL {
        func write(_ type: UTType, _ url: URL, quality: Double? = nil) -> Bool {
            guard let out = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
            let settings = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
            CGImageDestinationAddImage(out, image, settings)
            return CGImageDestinationFinalize(out)
        }

        let png = folder.appendingPathComponent(name + ".png")
        guard write(.png, png) else { throw Failed() }
        let bytes = (try? png.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if bytes <= 3_500_000 { return png }
        let jpg = folder.appendingPathComponent(name + ".jpg")
        guard write(.jpeg, jpg, quality: 0.85) else { return png }
        try? FileManager.default.removeItem(at: png)
        return jpg
    }

    /// Pictures older than a week are removed.
    private static func sweep() {
        let files = FileManager.default
        let old = Date().addingTimeInterval(-7 * 24 * 3600)
        let list = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in list where file.lastPathComponent.hasPrefix("point-") {
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            if changed < old { try? files.removeItem(at: file) }
        }
    }
}
