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

    // MARK: - 主面板菜单栏图标随浏览页面切换（对标 MenubarX）

    /// 主面板（site == nil、非临时会话）浏览真实网页时显示站点 favicon，
    /// 回到首页（空 URL）恢复默认图钉。
    func testMainSessionStatusIconSwitchesWithPageAndResetsOnHome() throws {
        let host = "pinbar-test-main-\(UUID().uuidString.prefix(8)).example"
        let pageURL = "https://\(host)/path"
        let diskURL = try faviconDiskURL(host: host)
        let favicon = makeImage(width: 64, height: 64)
        try writePNG(favicon, to: diskURL)
        defer { try? FileManager.default.removeItem(at: diskURL) }

        let controller = StatusItemController()
        controller.install()
        defer { controller.uninstallAndClose() }
        let button = try XCTUnwrap(controller.statusItemButton)

        // 初始（无页面）：默认图钉，template 图标
        let initial = try XCTUnwrap(button.image)
        XCTAssertTrue(initial.isTemplate, "主面板初始图标应为默认图钉 template")

        // 浏览网页（favicon 已在磁盘缓存）：切换为非 template 的站点 favicon
        controller.simulatePageInfo(url: pageURL, title: "Example")
        let browsing = try XCTUnwrap(button.image)
        XCTAssertFalse(browsing.isTemplate, "浏览网页时应显示 favicon 而非图钉")
        XCTAssertNotEqual(browsing.size, .zero)

        // 回首页（空 URL）：恢复默认图钉
        controller.simulatePageInfo(url: "", title: "")
        let home = try XCTUnwrap(button.image)
        XCTAssertTrue(home.isTemplate, "回首页后应恢复默认图钉 template")
    }

    /// favicon 尚未缓存时先用字母徽章兜底（非 template），后台抓取完成的通知
    /// 经 PanelManager 同款 refreshIcon(ifHost:) 命中后刷新为真实 favicon。
    func testMainSessionFallsBackToMonogramThenRefreshes() throws {
        let host = "pinbar-test-mono-\(UUID().uuidString.prefix(8)).example"
        let pageURL = "https://\(host)/"
        let diskURL = try faviconDiskURL(host: host)
        defer { try? FileManager.default.removeItem(at: diskURL) }

        let controller = StatusItemController()
        controller.install()
        defer { controller.uninstallAndClose() }
        let button = try XCTUnwrap(controller.statusItemButton)

        // 无缓存：字母徽章兜底（isTemplate == false），且触发后台 warm
        controller.simulatePageInfo(url: pageURL, title: "Acme")
        let monogram = try XCTUnwrap(button.image)
        XCTAssertFalse(monogram.isTemplate, "未命中 favicon 时应显示字母徽章而非图钉")

        // favicon 抓取落盘后，模拟 PanelManager 的 host 通知刷新
        try writePNG(makeImage(width: 64, height: 64), to: diskURL)
        controller.refreshIcon(ifHost: host)
        let refreshed = try XCTUnwrap(button.image)
        XCTAssertFalse(refreshed.isTemplate)
    }

    func testProgrammaticResizeMatchesReopenedPopoverPosition() throws {
        let previousWidth = Preferences.panelWidth
        let previousHeight = Preferences.panelHeight
        let previousPinned = Preferences.bool(.pinned)
        defer {
            Preferences.panelWidth = previousWidth
            Preferences.panelHeight = previousHeight
            Preferences.set(previousPinned, for: .pinned)
        }

        Preferences.set(true, for: .pinned)
        let controller = StatusItemController()
        controller.install()
        defer { controller.uninstallAndClose() }

        Preferences.panelWidth = 720
        Preferences.panelHeight = 600
        NSApp.activate(ignoringOtherApps: true)
        controller.toggleMainPanelFromHotKey()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.0))
        let shownWindow = try XCTUnwrap(controller.browser.view.window)

        controller.updatePanelSize(390, 600)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        let resizedFrame = shownWindow.frame

        controller.toggleMainPanelFromHotKey()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        controller.toggleMainPanelFromHotKey()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        let reopenedWindow = try XCTUnwrap(controller.browser.view.window)

        XCTAssertEqual(resizedFrame.width, reopenedWindow.frame.width, accuracy: 1)
        XCTAssertEqual(resizedFrame.origin.x, reopenedWindow.frame.origin.x, accuracy: 1,
                       "设备切换后的箭头锚点应与关闭重开一致；resized=\(resizedFrame), reopened=\(reopenedWindow.frame)")
        XCTAssertEqual(resizedFrame.origin.y, reopenedWindow.frame.origin.y, accuracy: 1)
    }

    // MARK: 测试辅助

    private func faviconDiskURL(host: String) throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true)
        let dir = base.appendingPathComponent("PinBar/favicons-v3", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = host.replacingOccurrences(
            of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        return dir.appendingPathComponent(safe + ".png")
    }

    private func writePNG(_ image: NSImage, to url: URL) throws {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "FaviconTests", code: 1)
        }
        try png.write(to: url, options: .atomic)
    }
}

private extension Array where Element == URL {
    var absoluteStrings: [String] { map(\.absoluteString) }
}

/// 测试专用入口：驱动页面信息回调，不改动生产代码可见性。
extension StatusItemController {
    func simulatePageInfo(url: String, title: String) {
        updatePageInfo(url: url, title: title)
    }
}
