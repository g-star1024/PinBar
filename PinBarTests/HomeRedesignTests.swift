import XCTest
@testable import PinBar

/// v0.7.0 起始页重设计的纯逻辑测试：搜索引擎映射、背景偏好 clamp/缺省、壁纸枚举完整性。
final class HomeRedesignTests: XCTestCase {

    override func setUp() {
        super.setUp()
        // 每个用例前清掉相关键，保证缺省值断言不受其他用例污染
        let defaults = UserDefaults.standard
        for key in [Preferences.Key.quickSearchEngine,
                    .homeBackgroundOpacity,
                    .homeBackgroundBlur,
                    .homeWallpaperID] {
            defaults.removeObject(forKey: key.rawValue)
        }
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
}
