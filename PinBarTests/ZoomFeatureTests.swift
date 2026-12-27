import XCTest
import AppKit
@testable import PinBar

/// v0.17.17 Chrome/Edge 风格页面缩放：档位算法、按站点记忆、⌘0 归一、
/// 齿轮菜单缩放行与重建/切标签时的缩放重放。
@MainActor
final class ZoomFeatureTests: XCTestCase {

    private let host = "zoom-host.test"

    override func setUp() {
        super.setUp()
        SpaceContext.defaults.removeObject(forKey: "pinbar.zoomLevel")
        SpaceContext.defaults.removeObject(forKey: "pinbar.siteOverrides")
    }

    override func tearDown() {
        SpaceContext.defaults.removeObject(forKey: "pinbar.zoomLevel")
        SpaceContext.defaults.removeObject(forKey: "pinbar.siteOverrides")
        super.tearDown()
    }

    // MARK: - 档位算法（纯函数）

    func testZoomStepsFollowChromeLadder() {
        XCTAssertEqual(ZoomSteps.all.first, 0.25)
        XCTAssertEqual(ZoomSteps.all.last, 5.0)
        XCTAssertTrue(ZoomSteps.all.contains(1.0))
        // 放大：100 → 110 → 125
        XCTAssertEqual(ZoomSteps.next(after: 1.0, direction: 1), 1.1, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.next(after: 1.1, direction: 1), 1.25, accuracy: 0.001)
        // 缩小：100 → 90 → 80
        XCTAssertEqual(ZoomSteps.next(after: 1.0, direction: -1), 0.9, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.next(after: 0.9, direction: -1), 0.8, accuracy: 0.001)
        // 非档位值取方向上最近档位（Chrome 行为）
        XCTAssertEqual(ZoomSteps.next(after: 1.07, direction: 1), 1.1, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.next(after: 1.07, direction: -1), 1.0, accuracy: 0.001)
        // 边界钳制
        XCTAssertEqual(ZoomSteps.next(after: 0.25, direction: -1), 0.25, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.next(after: 0.26, direction: -1), 0.25, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.next(after: 5.0, direction: 1), 5.0, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.next(after: 5.5, direction: 1), 5.0, accuracy: 0.001)
        XCTAssertFalse(ZoomSteps.canStep(from: 5.0, direction: 1))
        XCTAssertFalse(ZoomSteps.canStep(from: 0.25, direction: -1))
        XCTAssertTrue(ZoomSteps.canStep(from: 1.0, direction: 1))
    }

    func testGlobalZoomClampMatchesChromeLadder() {
        Preferences.set(5.0, for: .zoomLevel)
        XCTAssertEqual(Preferences.zoomLevel, 5.0, accuracy: 0.001)
        Preferences.set(0.1, for: .zoomLevel)
        XCTAssertEqual(Preferences.zoomLevel, 0.25, accuracy: 0.001)
    }

    func testPinchSnapAndClamp() {
        // 捏合结束吸附最近档位
        XCTAssertEqual(ZoomSteps.snap(1.07), 1.1, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.snap(1.04), 1.0, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.snap(1.2), 1.25, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.snap(2.6), 2.5, accuracy: 0.001)
        // 边界钳制
        XCTAssertEqual(ZoomSteps.snap(0.2), 0.25, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.snap(5.4), 5.0, accuracy: 0.001)
        // 捏合连续值 = base × magnification，钳制到档位边界
        XCTAssertEqual(ZoomSteps.pinchValue(base: 1.0, magnification: 1.25), 1.25, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.pinchValue(base: 1.5, magnification: 0.8), 1.2, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.pinchValue(base: 5.0, magnification: 2.0), 5.0, accuracy: 0.001)
        XCTAssertEqual(ZoomSteps.pinchValue(base: 0.25, magnification: 0.5), 0.25, accuracy: 0.001)
    }

    func testApplyZoomSnappedValuePersistsPerSite() throws {
        // 捏合结束路径的核心：snap 后的档位值按站点语义落盘
        let browser = makeBrowser()
        browser.applyZoom(ZoomSteps.snap(1.07))
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.1, accuracy: 0.001)
        let stored = try XCTUnwrap(SiteOverrides.override(forHost: host)?.zoom)
        XCTAssertEqual(stored, 1.1, accuracy: 0.001)
    }

    // MARK: - 有效缩放解析

    func testEffectiveZoomPrefersSiteOverrideOverGlobal() {
        Preferences.set(1.25, for: .zoomLevel)
        SiteOverrides.setZoom(1.5, host: host)
        XCTAssertEqual(BrowserViewController.effectiveZoom(forHost: host), 1.5, accuracy: 0.001)
        XCTAssertEqual(BrowserViewController.effectiveZoom(forHost: "other.example.com"),
                       1.25, accuracy: 0.001)
        XCTAssertEqual(BrowserViewController.effectiveZoom(forHost: nil), 1.25, accuracy: 0.001)
    }

    func testApplySiteZoomReplaysOverride() {
        let browser = makeBrowser()
        SiteOverrides.setZoom(1.5, host: host)
        browser.webView.pageZoom = 1.0
        browser.applySiteZoom(forHost: host)
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.5, accuracy: 0.001)
        // 无覆盖的 host 回全局默认
        browser.applySiteZoom(forHost: "other.example.com")
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.0, accuracy: 0.001)
    }

    // MARK: - 菜单动作：按站点记忆 + ⌘0 归一

    func testMenuZoomInWritesSiteOverrideAndResetRestoresHundred() throws {
        let browser = makeBrowser()
        XCTAssertEqual(browser.currentSiteHost, host)

        browser.perform(#selector(BrowserViewController.menuZoomIn))
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.1, accuracy: 0.001)
        let stored = try XCTUnwrap(SiteOverrides.override(forHost: host)?.zoom)
        XCTAssertEqual(stored, 1.1, accuracy: 0.001)

        browser.perform(#selector(BrowserViewController.menuZoomIn))
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.25, accuracy: 0.001)

        browser.perform(#selector(BrowserViewController.menuZoomOut))
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.1, accuracy: 0.001)

        // Chrome 语义：⌘0 = 本站回 100%（清覆盖），而不是回全局档位
        Preferences.set(1.25, for: .zoomLevel)
        browser.perform(#selector(BrowserViewController.menuZoomReset))
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.0, accuracy: 0.001)
        XCTAssertNil(SiteOverrides.override(forHost: host)?.zoom)
    }

    func testZoomOnHostlessPageWritesGlobalPreference() {
        let browser = makeBrowser()
        browser.showHomeGrid()
        XCTAssertNil(browser.currentSiteHost)

        browser.perform(#selector(BrowserViewController.menuZoomIn))
        XCTAssertEqual(Preferences.zoomLevel, 1.1, accuracy: 0.001)
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.1, accuracy: 0.001)

        browser.perform(#selector(BrowserViewController.menuZoomReset))
        XCTAssertEqual(Preferences.zoomLevel, 1.0, accuracy: 0.001)
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.0, accuracy: 0.001)
    }

    // MARK: - WebView 重建与齿轮菜单

    func testRebuiltWebViewHonorsSiteOverride() {
        SiteOverrides.setZoom(1.5, host: host)
        let browser = makeBrowser()
        XCTAssertEqual(Double(browser.webView.pageZoom), 1.5, accuracy: 0.001)
    }

    func testChromeMenuContainsZoomRow() {
        let browser = makeBrowser()
        SiteOverrides.setZoom(1.25, host: host)
        browser.webView.pageZoom = 1.25
        // deviceMenu 只能挂在一个菜单上，直接验证 setupToolbar 已装配的齿轮菜单
        let menu = try? XCTUnwrap(browser.toolbar.menu)
        XCTAssertTrue((menu?.items ?? []).contains { $0.view is ZoomRowView },
                      "齿轮菜单必须包含缩放行")
    }

    // MARK: - helpers

    private func makeBrowser() -> BrowserViewController {
        let browser = BrowserViewController()
        browser.initialURL = "https://\(host)/page"
        _ = browser.view
        return browser
    }
}
