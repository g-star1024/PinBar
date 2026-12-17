import XCTest
@testable import PinBar

/// v0.7.0 起始页重设计的纯逻辑测试：搜索引擎映射、背景偏好 clamp/缺省、壁纸枚举完整性。
final class HomeRedesignTests: XCTestCase {
    private var savedDomain: [String: Any]?

    override func setUp() {
        super.setUp()
        // 保存并恢复完整偏好域，禁止单元测试清除用户真实壁纸。
        if let bundleID = Bundle.main.bundleIdentifier {
            savedDomain = UserDefaults.standard.persistentDomain(forName: bundleID)
        }
        let defaults = UserDefaults.standard
        for key in [Preferences.Key.quickSearchEngine,
                    .homeBackgroundOpacity,
                    .homeBackgroundBlur,
                    .homeWallpaperID,
                    .homeBackgroundMode,
                    .homeBackgroundImagePath] {
            defaults.removeObject(forKey: key.rawValue)
        }
    }

    override func tearDown() {
        if let bundleID = Bundle.main.bundleIdentifier {
            if let savedDomain {
                UserDefaults.standard.setPersistentDomain(savedDomain, forName: bundleID)
            } else {
                UserDefaults.standard.removePersistentDomain(forName: bundleID)
            }
            UserDefaults.standard.synchronize()
        }
        savedDomain = nil
        super.tearDown()
    }

    func testSearchEngineTemplateMapping() {
        XCTAssertEqual(SearchEngine.google.template, "https://www.google.com/search?q=")
        XCTAssertEqual(SearchEngine.bing.template, "https://www.bing.com/search?q=")
        XCTAssertEqual(SearchEngine.duckduckgo.template, "https://duckduckgo.com/?q=")
        XCTAssertEqual(SearchEngine.baidu.template, "https://www.baidu.com/s?wd=")
    }

    func testSearchEngineCurrentFallsBackToGoogle() {
        // 未设置与非法值都回退 Google，与历史 default 分支一致
        XCTAssertEqual(SearchEngine.current, .google)
        Preferences.set("unknown-engine", for: .quickSearchEngine)
        XCTAssertEqual(SearchEngine.current, .google)
    }

    func testSearchEngineCurrentReadsPreference() {
        Preferences.set(SearchEngine.baidu.rawValue, for: .quickSearchEngine)
        XCTAssertEqual(SearchEngine.current, .baidu)
        XCTAssertEqual(Preferences.searchURLTemplate, SearchEngine.baidu.template)
    }

    func testAllEnginesHaveMonogramAndBrandColor() {
        XCTAssertEqual(SearchEngine.allCases.count, 4)
        for engine in SearchEngine.allCases {
            XCTAssertFalse(engine.monogram.isEmpty, "\(engine.rawValue) 缺少徽章字母")
            XCTAssertFalse(engine.displayName.isEmpty, "\(engine.rawValue) 缺少显示名")
        }
    }

    func testHomeBackgroundOpacityDefaultsAndClamp() {
        XCTAssertEqual(Preferences.homeBackgroundOpacity, 1.0, accuracy: 0.001)
        Preferences.homeBackgroundOpacity = 0.1
        XCTAssertEqual(Preferences.homeBackgroundOpacity, 0.3, accuracy: 0.001)
        Preferences.homeBackgroundOpacity = 2.0
        XCTAssertEqual(Preferences.homeBackgroundOpacity, 1.0, accuracy: 0.001)
        Preferences.homeBackgroundOpacity = 0.55
        XCTAssertEqual(Preferences.homeBackgroundOpacity, 0.55, accuracy: 0.001)
    }

    func testHomeBackgroundBlurDefaultsAndClamp() {
        XCTAssertEqual(Preferences.homeBackgroundBlur, 0, accuracy: 0.001)
        Preferences.homeBackgroundBlur = -8
        XCTAssertEqual(Preferences.homeBackgroundBlur, 0, accuracy: 0.001)
        Preferences.homeBackgroundBlur = 99
        XCTAssertEqual(Preferences.homeBackgroundBlur, 30, accuracy: 0.001)
        Preferences.homeBackgroundBlur = 12
        XCTAssertEqual(Preferences.homeBackgroundBlur, 12, accuracy: 0.001)
    }

    func testImportedBackgroundImagesRemainAvailableWhenReplacingSelection() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarBackgroundTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let source = directory.appendingPathComponent("source.png")
        let image = NSImage(size: NSSize(width: 24, height: 16))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 24, height: 16).fill()
        image.unlockFocus()
        let rep = try XCTUnwrap(image.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: rep))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: source)

        let first = try HomeBackgroundStore.importImage(from: source, directory: directory)
        let second = try HomeBackgroundStore.importImage(from: source, directory: directory)
        XCTAssertNotEqual(first, second, "重复选图不能覆盖旧文件")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second))

        HomeBackgroundStore.discardImportedImage(at: first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first),
                      "清除引用不能删除可能仍被备份/其他空间引用的图片")

        Preferences.homeBackgroundImagePath = second
        Preferences.homeBackgroundMode = "image"
        UserDefaults.standard.synchronize()
        let reloaded = UserDefaults.standard.string(
            forKey: Preferences.Key.homeBackgroundImagePath.rawValue
        )
        XCTAssertEqual(reloaded, second)
        XCTAssertEqual(Preferences.homeBackgroundMode, "image")
        XCTAssertNotNil(NSImage(contentsOfFile: reloaded ?? ""))
    }

    func testWallpaperSelectionAndOpacitySurviveDefaultsReload() {
        Preferences.homeWallpaperID = HomeWallpaper.aurora.rawValue
        Preferences.homeBackgroundMode = "wallpaper"
        Preferences.homeBackgroundOpacity = 0.64
        Preferences.homeBackgroundBlur = 8
        UserDefaults.standard.synchronize()

        let defaults = UserDefaults.standard
        XCTAssertEqual(defaults.string(forKey: Preferences.Key.homeWallpaperID.rawValue),
                        HomeWallpaper.aurora.rawValue)
        XCTAssertEqual(defaults.string(forKey: Preferences.Key.homeBackgroundMode.rawValue),
                        "wallpaper")
        XCTAssertEqual(Preferences.homeBackgroundOpacity, 0.64, accuracy: 0.001)
        XCTAssertEqual(Preferences.homeBackgroundBlur, 8)
    }

    func testWallpaperRenderProducesImageAndCaches() {
        let size = NSSize(width: 112, height: 80)
        for wallpaper in HomeWallpaper.allCases {
            let image = wallpaper.render(size: size)
            XCTAssertEqual(image.size, size, "\(wallpaper.rawValue) 渲染尺寸不符")
        }
        XCTAssertEqual(HomeWallpaper.allCases.count, 6, "应内置六张代码生成壁纸")
        // 同 id 同尺寸二次渲染命中缓存（同一对象）
        let first = HomeWallpaper.aurora.render(size: size)
        let second = HomeWallpaper.aurora.render(size: size)
        XCTAssertTrue(first === second, "壁纸渲染应走 NSCache 复用")
    }

    func testHomeSiteCatalogMarksSameWebsiteFromBookmarks() throws {
        let current = try XCTUnwrap(URL(string: "https://www.favorite-test.invalid/some/article?q=1#fragment"))
        let bookmark = Bookmark(title: "Test", url: "https://favorite-test.invalid/")
        XCTAssertTrue(HomeSiteCatalog.contains(current, bookmarks: [bookmark]))
        XCTAssertFalse(HomeSiteCatalog.contains(current, bookmarks: []))

        let other = try XCTUnwrap(URL(string: "https://other.invalid/"))
        XCTAssertFalse(HomeSiteCatalog.contains(other, bookmarks: [bookmark]))
    }

    func testHomeSiteCatalogMarksDeepPagesFromBuiltinCategories() throws {
        let site = try XCTUnwrap(SiteNav.categories.first?.sites.first)
        let siteURL = try XCTUnwrap(URL(string: site.url))
        let components = try XCTUnwrap(URLComponents(url: siteURL, resolvingAgainstBaseURL: false))
        let deepURL = try XCTUnwrap(components.url?.appendingPathComponent("nested/page"))
        XCTAssertTrue(HomeSiteCatalog.contains(deepURL, bookmarks: []))
    }
}
