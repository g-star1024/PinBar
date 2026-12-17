import AppKit
import WebKit

struct AIPageSnapshot {
    let image: NSImage
    let pngData: Data
    let capturedAt: Date
    var mediaType: String = "image/png"
}

enum PageSnapshotCapture {
    @MainActor
    static func capture(webView: WKWebView) async throws -> AIPageSnapshot {
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        let image = try await webView.takeSnapshot(configuration: configuration)
        let resized = Self.resize(image, maxPixel: 1_600)
        guard let tiff = resized.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg,
                                                properties: [.compressionFactor: 0.78]) else {
            throw AIBrowserBridgeError.executionFailed("snapshot encoding failed")
        }
        return AIPageSnapshot(image: resized, pngData: jpeg, capturedAt: Date(),
                              mediaType: "image/jpeg")
    }

    @MainActor
    static func capture(for provider: BrowserAIReadProviding) async throws -> AIPageSnapshot {
        guard let browser = provider as? BrowserViewController else {
            throw AIBrowserBridgeError.unavailable
        }
        return try await capture(webView: browser.webView)
    }

    static func resize(_ image: NSImage, maxPixel: CGFloat) -> NSImage {
        let width = image.size.width
        let height = image.size.height
        guard max(width, height) > maxPixel, width > 0, height > 0 else { return image }
        let scale = maxPixel / max(width, height)
        let target = NSSize(width: floor(width * scale), height: floor(height * scale))
        let output = NSImage(size: target)
        output.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: target),
                   from: NSRect(origin: .zero, size: image.size),
                   operation: .copy, fraction: 1)
        output.unlockFocus()
        return output
    }
}
