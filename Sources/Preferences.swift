import Foundation

/// UserDefaults 统一封装。铁律：业务代码禁止直接访问 UserDefaults。
enum Preferences {
    private static let defaults = SpaceContext.defaults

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
        case clearCacheOnQuit = "pinbar.clearCacheOnQuit"
        case periodicCacheCleanupDays = "pinbar.periodicCacheCleanupDays"
        case autoDestroy = "pinbar.autoDestroy"
        case hideURLBar = "pinbar.hideURLBar"
        case permissionCamera = "pinbar.permissionCamera"
        case permissionMic = "pinbar.permissionMic"
        case quickSearchEngine = "pinbar.quickSearchEngine"
        case openNewTabInPanel = "pinbar.openNewTabInPanel"
        // 旧键 on 表示“交给默认浏览器”，与新键语义相反，仅在新键缺失时兼容读取。
        case legacyOpenNewTabInBrowser = "pinbar.openNewTabInBrowser"
        case openBookmarksInNewTab = "pinbar.openBookmarksInNewTab"
        case iconRounded = "pinbar.iconRounded"
        case allowInspector = "pinbar.allowInspector"
        case passwordAutofillEnabled = "pinbar.passwordAutofillEnabled"
        case passwordAutoSaveEnabled = "pinbar.passwordAutoSaveEnabled"
        case devicePreset = "pinbar.devicePreset"
        // v0.3.0 新增
        case themeID = "pinbar.themeID"
        case collapsedNavCategories = "pinbar.collapsedNavCategories"
        case expandedNavCategories = "pinbar.expandedNavCategories"
        case homeBackgroundMode = "pinbar.homeBackgroundMode"
        case homeBackgroundColor = "pinbar.homeBackgroundColor"
        case homeBackgroundImagePath = "pinbar.homeBackgroundImagePath"
        // v0.7.0 起始页重设计：壁纸、背景透明度与模糊
        case homeBackgroundOpacity = "pinbar.homeBackgroundOpacity"
        case homeBackgroundBlur = "pinbar.homeBackgroundBlur"
        case homeWallpaperID = "pinbar.homeWallpaperID"
        case privacyProtection = "pinbar.privacyProtection"
        case antiTracking = "pinbar.antiTracking"
        case mobileOptimize = "pinbar.mobileOptimize"
        case proxyEnabled = "pinbar.proxyEnabled"
        case proxyType = "pinbar.proxyType"
        case proxyHost = "pinbar.proxyHost"
        case proxyPort = "pinbar.proxyPort"
        case proxyUser = "pinbar.proxyUser"
        case proxyPassword = "pinbar.proxyPassword"
        // v0.8.0 访问窗 AI 悬浮入口
        case aiFloatingButton = "pinbar.aiFloatingButton"
        // v0.9.0 底部工具栏脚本管理入口
        case scriptToolbarButton = "pinbar.scriptToolbarButton"
        // v0.9.7 悬浮 AI 聊天会话记忆：跨打开周期保留上次会话
        case aiOverlayConversation = "pinbar.aiOverlayConversation"
        // 可拖动 AI 入口：归一化宿主坐标（0...1），避免不同面板尺寸下写死右下角。
        case aiFloatingPositionX = "pinbar.aiFloatingPosition.x"
        case aiFloatingPositionY = "pinbar.aiFloatingPosition.y"
        case aiKnowledgeHistoryEnabled = "pinbar.aiKnowledgeHistoryEnabled"
        case aiKnowledgeExcludedHosts = "pinbar.aiKnowledgeExcludedHosts"
        case aiKnowledgeIncludeConversations = "pinbar.aiKnowledgeIncludeConversations"
        case aiModelRouting = "pinbar.aiModelRouting.v1"
        case aiTaskBudget = "pinbar.aiTaskBudget.v1"
        case aiModelPricing = "pinbar.aiModelPricing.v1"
    }

    // 设置测试可注入独立 suite；生产调用始终使用 SpaceContext.defaults。
    static func string(_ key: Key, in store: UserDefaults? = nil) -> String? {
        (store ?? defaults).string(forKey: key.rawValue)
    }

    static func set(_ value: String?, for key: Key, in store: UserDefaults? = nil) {
        (store ?? defaults).set(value, forKey: key.rawValue)
    }

    static func bool(_ key: Key, in store: UserDefaults? = nil) -> Bool {
        (store ?? defaults).bool(forKey: key.rawValue)
    }

    static func set(_ value: Bool, for key: Key, in store: UserDefaults? = nil) {
        (store ?? defaults).set(value, forKey: key.rawValue)
    }

    static func stringArray(_ key: Key, in store: UserDefaults? = nil) -> [String]? {
        (store ?? defaults).stringArray(forKey: key.rawValue)
    }

    static func dictionary(_ key: Key, in store: UserDefaults? = nil) -> [String: Any]? {
        (store ?? defaults).dictionary(forKey: key.rawValue)
    }

    static func set(_ value: [String], for key: Key, in store: UserDefaults? = nil) {
        (store ?? defaults).set(value, forKey: key.rawValue)
    }

    static func set(_ value: [String: String], for key: Key, in store: UserDefaults? = nil) {
        (store ?? defaults).set(value, forKey: key.rawValue)
    }

    static func set(_ value: Double, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    static func integer(_ key: Key) -> Int {
        defaults.integer(forKey: key.rawValue)
    }

    static func set(_ value: Int, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    /// 空字符串表示内置导航页；非空值完全尊重用户设置。
    static var homeURL: String {
        get { string(.homeURL) ?? "" }
        set { set(newValue, for: .homeURL) }
    }

    /// 网页新窗口默认交给独立菜单栏面板；旧版 on 表示外部浏览器，因此反向兼容。
    static var openNewTabInPanel: Bool {
        get {
            if defaults.object(forKey: Key.openNewTabInPanel.rawValue) != nil {
                return bool(.openNewTabInPanel)
            }
            if defaults.object(forKey: Key.legacyOpenNewTabInBrowser.rawValue) != nil {
                return !bool(.legacyOpenNewTabInBrowser)
            }
            return true
        }
        set { set(newValue, for: .openNewTabInPanel) }
    }

    /// 网页内容透明度（0.3–1.0，未设置时默认 1）
    static var webOpacity: Double {
        get {
            let value = defaults.double(forKey: Key.webOpacity.rawValue)
            return value == 0 ? 1.0 : min(max(value, 0.3), 1.0)
        }
        set { defaults.set(newValue, forKey: Key.webOpacity.rawValue) }
    }

    /// 网页缩放倍率（v0.17.17 对齐 Chrome 档位 0.25–5.0，默认 1）
    static var zoomLevel: Double {
        get {
            let value = defaults.double(forKey: Key.zoomLevel.rawValue)
            return value == 0 ? 1.0 : min(max(value, 0.25), 5.0)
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

    // MARK: - 代理设置（HTTP / SOCKS5，仅作用于 PinBar）

    static var proxyPort: Int {
        get { Int(defaults.double(forKey: Key.proxyPort.rawValue)) }
        set { defaults.set(Double(newValue), forKey: Key.proxyPort.rawValue) }
    }

    static var proxyType: String {
        get { string(.proxyType) ?? "http" }
        set { set(newValue, for: .proxyType) }
    }

    /// 移动端显示优化：窄面板下自动注入 viewport / 禁横向滚动（默认开）
    static var mobileOptimizeEnabled: Bool {
        get {
            guard defaults.object(forKey: Key.mobileOptimize.rawValue) != nil else { return true }
            return bool(.mobileOptimize)
        }
        set { defaults.set(newValue, forKey: Key.mobileOptimize.rawValue) }
    }

    /// 访问窗 AI 助手悬浮按钮（默认开，位置可拖动）
    static var aiFloatingButtonEnabled: Bool {
        get {
            guard defaults.object(forKey: Key.aiFloatingButton.rawValue) != nil else { return true }
            return bool(.aiFloatingButton)
        }
        set { set(newValue, for: .aiFloatingButton) }
    }

    static var aiKnowledgeHistoryEnabled: Bool {
        get { bool(.aiKnowledgeHistoryEnabled) }
        set { set(newValue, for: .aiKnowledgeHistoryEnabled) }
    }

    static var aiKnowledgeExcludedHosts: [String] {
        get {
            (defaults.stringArray(forKey: Key.aiKnowledgeExcludedHosts.rawValue) ?? [])
                .map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        set { set(newValue, for: .aiKnowledgeExcludedHosts) }
    }

    /// 会话默认不进入知识索引；用户可显式开启。
    static var aiKnowledgeIncludeConversations: Bool {
        get { bool(.aiKnowledgeIncludeConversations) }
        set { set(newValue, for: .aiKnowledgeIncludeConversations) }
    }

    /// 底部工具栏脚本管理按钮（默认开）
    static var scriptToolbarButtonEnabled: Bool {
        get {
            guard defaults.object(forKey: Key.scriptToolbarButton.rawValue) != nil else { return true }
            return bool(.scriptToolbarButton)
        }
        set { set(newValue, for: .scriptToolbarButton) }
    }

    /// 悬浮入口中心在宿主 bounds 中的归一化位置；nil 表示历史默认右下角。
    static var aiFloatingButtonPosition: CGPoint? {
        get {
            guard defaults.object(forKey: Key.aiFloatingPositionX.rawValue) != nil,
                  defaults.object(forKey: Key.aiFloatingPositionY.rawValue) != nil else { return nil }
            return CGPoint(x: defaults.double(forKey: Key.aiFloatingPositionX.rawValue),
                           y: defaults.double(forKey: Key.aiFloatingPositionY.rawValue))
        }
        set {
            defaults.set(newValue?.x, forKey: Key.aiFloatingPositionX.rawValue)
            defaults.set(newValue?.y, forKey: Key.aiFloatingPositionY.rawValue)
        }
    }

    /// 悬浮 AI 聊天上次会话 ID：跨打开周期缓存历史；nil 表示下次打开为全新对话。
    static var aiOverlayConversationID: UUID? {
        get {
            guard let raw = string(.aiOverlayConversation) else { return nil }
            return UUID(uuidString: raw)
        }
        set { set(newValue?.uuidString, for: .aiOverlayConversation) }
    }

    static var collapsedNavCategories: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.collapsedNavCategories.rawValue) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: Key.collapsedNavCategories.rawValue) }
    }

    /// 新的分类语义：未展开时仍显示前两行；旧的整组折叠状态不再参与布局。
    static var expandedNavCategories: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.expandedNavCategories.rawValue) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: Key.expandedNavCategories.rawValue) }
    }

    static var homeBackgroundMode: String {
        get { defaults.string(forKey: Key.homeBackgroundMode.rawValue) ?? "system" }
        set { defaults.set(newValue, forKey: Key.homeBackgroundMode.rawValue) }
    }

    static var homeBackgroundColorHex: String {
        get { defaults.string(forKey: Key.homeBackgroundColor.rawValue) ?? "#F5F5F7" }
        set { defaults.set(newValue, forKey: Key.homeBackgroundColor.rawValue) }
    }

    static var homeBackgroundImagePath: String? {
        get { defaults.string(forKey: Key.homeBackgroundImagePath.rawValue) }
        set { defaults.set(newValue, forKey: Key.homeBackgroundImagePath.rawValue) }
    }

    /// 起始页背景不透明度（0.3–1.0，未设置时默认 1.0；仅作用背景层，网格不受影响）
    static var homeBackgroundOpacity: Double {
        get {
            guard defaults.object(forKey: Key.homeBackgroundOpacity.rawValue) != nil else { return 1.0 }
            return min(max(defaults.double(forKey: Key.homeBackgroundOpacity.rawValue), 0.3), 1.0)
        }
        set { defaults.set(newValue, forKey: Key.homeBackgroundOpacity.rawValue) }
    }

    /// 起始页背景高斯模糊半径（0–30，未设置时默认 0；Intel 档运行时再压到 20）
    static var homeBackgroundBlur: Double {
        get {
            guard defaults.object(forKey: Key.homeBackgroundBlur.rawValue) != nil else { return 0 }
            return min(max(defaults.double(forKey: Key.homeBackgroundBlur.rawValue), 0), 30)
        }
        set { defaults.set(newValue, forKey: Key.homeBackgroundBlur.rawValue) }
    }

    /// 内置代码生成壁纸 ID（HomeWallpaper 枚举 rawValue）；仅 wallpaper 模式生效
    static var homeWallpaperID: String? {
        get { defaults.string(forKey: Key.homeWallpaperID.rawValue) }
        set { defaults.set(newValue, forKey: Key.homeWallpaperID.rawValue) }
    }

    /// 指纹防护 + 跟踪参数清洗。
    /// 默认关闭：开启后 canvas/WebGL 加噪会破坏点选/滑块验证码的设备可信证据链，
    /// 导致服务端风控复核失败、无法登录。仅在用户显式开启时生效。
    static var privacyProtectionEnabled: Bool {
        get {
            guard defaults.object(forKey: Key.privacyProtection.rawValue) != nil else { return false }
            return bool(.privacyProtection)
        }
        set { set(newValue, for: .privacyProtection) }
    }

    /// 防跟踪（拦截已知跟踪器域名）。
    /// 默认关闭：部分统计/上报域名同时承担验证码风控与设备凭证上报，
    /// 拦截会使验证码服务端拿不到行为证据而判定失败。验证码相关域名另有白名单永不拦截。
    static var antiTrackingEnabled: Bool {
        get {
            guard defaults.object(forKey: Key.antiTracking.rawValue) != nil else { return false }
            return bool(.antiTracking)
        }
        set { set(newValue, for: .antiTracking) }
    }

    // MARK: - 快捷搜索（对标 MenubarX 快捷搜索下拉）

    static var searchURLTemplate: String {
        SearchEngine.current.template
    }
}
