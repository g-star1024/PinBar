import XCTest
import AppKit
@testable import PinBar

final class FaviconTests: XCTestCase {
    func testParsesIconAndManifestLinksWithoutDataURLs() throws {
        let base = try XCTUnwrap(URL(string: "https://example.com/home"))
        let html = """
        <link rel="apple-touch-icon" href="/touch-180.png">
        <link rel="shortcut icon" sizes="32x32" href="https://cdn.example.com/favicon.ico">
        <link rel="manifest" href="/manifest.webmanifest">
        <link rel="icon" href="data:image/png;base64,AAAA">
        """
        let icons = FaviconCache.parseIconLinks(html, base: base)
        XCTAssertEqual(icons.absoluteStrings, [
            "https://example.com/touch-180.png",
            "https://cdn.example.com/favicon.ico"
        ])
        XCTAssertEqual(FaviconCache.parseManifestLink(html, base: base)?.absoluteString,
                       "https://example.com/manifest.webmanifest")
    }

    func testParsesManifestIcons() throws {
        let base = try XCTUnwrap(URL(string: "https://example.com/manifest.webmanifest"))
        let data = Data("""
        {"icons":[{"src":"/icon-192.png","sizes":"192x192"},
                  {"src":"icon-512.png","sizes":"512x512"},
                  {"src":"javascript:alert(1)"}]}
        """.utf8)
        XCTAssertEqual(FaviconCache.parseManifestIcons(data, base: base).absoluteStrings, [
            "https://example.com/icon-192.png",
            "https://example.com/icon-512.png"
        ])
    }

    func testBestImageUsesDecodedPixels() {
        let small = makeImage(width: 16, height: 16)
        let large = makeImage(width: 180, height: 180)
        let wide = makeImage(width: 1024, height: 32)
        let best = FaviconCache.bestImage(in: [small, wide, large])
        XCTAssertTrue(best === large)
        XCTAssertEqual(FaviconCache.quality(of: small), 16)
        XCTAssertEqual(FaviconCache.quality(of: wide), 32)
    }

    private func makeImage(width: Int, height: Int) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }
}

private extension Array where Element == URL {
    var absoluteStrings: [String] { map(\.absoluteString) }
}
