import Foundation

/// UserDefaults 统一封装。铁律：业务代码禁止直接访问 UserDefaults。
enum Preferences {
    private static let defaults = UserDefaults.standard

    enum Key: String {
        case homeURL = "pinbar.homeURL"
        case lastURL = "pinbar.lastURL"
        case pinned = "pinbar.pinned"
        case customUserAgent = "pinbar.userAgent"
        case restoreLastSession = "pinbar.restoreLastSession"
        case webOpacity = "pinbar.webOpacity"
        case zoomLevel = "pinbar.zoomLevel"
        case adBlockEnabled = "pinbar.adBlockEnabled"
        case locationOverride = "pinbar.locationOverride"
        case panelWidth = "pinbar.panelWidth"
        case panelHeight = "pinbar.panelHeight"
        case hoverToOpen = "pinbar.hoverToOpen"
        case darkMode = "pinbar.darkMode"
        case autoClearCache = "pinbar.autoClearCache"
        case autoDestroy = "pinbar.autoDestroy"
        case hideURLBar = "pinbar.hideURLBar"
        case permissionCamera = "pinbar.permissionCamera"
        case permissionMic = "pinbar.permissionMic"
        case quickSearchEngine = "pinbar.quickSearchEngine"
        case openNewTabInBrowser = "pinbar.openNewTabInBrowser"
        case openBookmarksInNewTab = "pinbar.openBookmarksInNewTab"
        case iconRounded = "pinbar.iconRounded"
        case allowInspector = "pinbar.allowInspector"
        case devicePreset = "pinbar.devicePreset"
    }

    static func string(_ key: Key) -> String? {
        defaults.string(forKey: key.rawValue)
    }

    static func set(_ value: String?, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    static func bool(_ key: Key) -> Bool {
        defaults.bool(forKey: key.rawValue)
    }

    static func set(_ value: Bool, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    static func set(_ value: Double, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    static var homeURL: String {
        get { string(.homeURL) ?? "https://www.google.com" }
        set { set(newValue, for: .homeURL) }
    }

    /// 网页内容透明度（0.3–1.0，未设置时默认 1）
    static var webOpacity: Double {
        get {
            let value = defaults.double(forKey: Key.webOpacity.rawValue)
            return value == 0 ? 1.0 : min(max(value, 0.3), 1.0)
        }
        set { defaults.set(newValue, forKey: Key.webOpacity.rawValue) }
    }

    /// 网页缩放倍率（0.5–3.0，默认 1）
    static var zoomLevel: Double {
        get {
            let value = defaults.double(forKey: Key.zoomLevel.rawValue)
            return value == 0 ? 1.0 : min(max(value, 0.5), 3.0)
        }
        set { defaults.set(newValue, forKey: Key.zoomLevel.rawValue) }
    }

    // MARK: - 面板尺寸（PopoverResize，对标 MenubarX 自定义窗口大小）

    static var panelWidth: CGFloat {
        get {
            let value = defaults.double(forKey: Key.panelWidth.rawValue)
            return value == 0 ? 420 : min(max(value, 320), 1200)
        }
        set { defaults.set(newValue, forKey: Key.panelWidth.rawValue) }
    }

    static var panelHeight: CGFloat {
        get {
            let value = defaults.double(forKey: Key.panelHeight.rawValue)
            return value == 0 ? 560 : min(max(value, 400), 1200)
        }
        set { defaults.set(newValue, forKey: Key.panelHeight.rawValue) }
    }

    // MARK: - 快捷搜索（对标 MenubarX 快捷搜索下拉）

    static var searchURLTemplate: String {
        switch string(.quickSearchEngine) {
        case "bing": return "https://www.bing.com/search?q="
        case "duckduckgo": return "https://duckduckgo.com/?q="
        case "baidu": return "https://www.baidu.com/s?wd="
        default: return "https://www.google.com/search?q="
        }
    }
}
