import AppKit
import WebKit

struct AIPageSnapshot {
    let image: NSImage
    let pngData: Data
    let capturedAt: Date
}

enum PageSnapshotCapture {
    @MainActor
    static func capture(webView: WKWebView) async throws -> AIPageSnapshot {
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        let image = try await webView.takeSnapshot(configuration: configuration)
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw AIBrowserBridgeError.executionFailed("snapshot encoding failed")
        }
        return AIPageSnapshot(image: image, pngData: png, capturedAt: Date())
    }

    @MainActor
    static func capture(for provider: BrowserAIReadProviding) async throws -> AIPageSnapshot {
        guard let browser = provider as? BrowserViewController else {
            throw AIBrowserBridgeError.unavailable
        }
        return try await capture(webView: browser.webView)
    }
}
