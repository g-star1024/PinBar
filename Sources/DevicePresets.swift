import Cocoa

/// 设备模拟预设（对标 MenubarX 设备矩阵）：
/// REA 提取的 UA 档位：Mac/Windows/Linux/Edge + iPhone/iPad/Android/Kindle。
/// 选中即同时套用 UA 与窗口尺寸，实现「机型 + 屏幕大小」一键切换。
struct DevicePreset {
    enum Group: String {
        case desktop, mobile, tablet
    }

    let id: String
    let title: String
    let symbol: String
    let group: Group
    let userAgent: String?
    let size: NSSize
}

enum DevicePresets {

    private static let mac =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36"
    private static let windows =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36"
    private static let linux =
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36"
    private static let edge =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36 Edg/129.0.2792.79"
    private static let iphone =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
    private static let ipad =
        "Mozilla/5.0 (iPad; CPU OS 18_1 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
    private static let android =
        "Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/129.0.6668.100 Mobile Safari/537.36"
    private static let kindle =
        "Mozilla/5.0 (X11; U; Linux armv7l like Android; en-us) AppleWebKit/534.26+ "
        + "(KHTML, like Gecko) Version/5.0 Safari/534.26+ Kindle/3.0+"

    static let all: [DevicePreset] = [
        // 桌面端浏览器
        DevicePreset(id: "desktop.safari", title: "Safari · macOS", symbol: "desktopcomputer",
                     group: .desktop, userAgent: nil, size: NSSize(width: 420, height: 560)),
        DevicePreset(id: "desktop.chrome", title: "Chrome · macOS", symbol: "desktopcomputer",
                     group: .desktop, userAgent: mac, size: NSSize(width: 1024, height: 768)),
        DevicePreset(id: "desktop.windows", title: "Chrome · Windows", symbol: "desktopcomputer",
                     group: .desktop, userAgent: windows, size: NSSize(width: 1024, height: 768)),
        DevicePreset(id: "desktop.edge", title: "Edge · macOS", symbol: "desktopcomputer",
                     group: .desktop, userAgent: edge, size: NSSize(width: 1024, height: 768)),
        DevicePreset(id: "desktop.linux", title: "Chrome · Linux", symbol: "desktopcomputer",
                     group: .desktop, userAgent: linux, size: NSSize(width: 1024, height: 768)),
        // 手机
        DevicePreset(id: "mobile.iphone", title: "iPhone 14 Pro Max", symbol: "iphone",
                     group: .mobile, userAgent: iphone, size: NSSize(width: 430, height: 932)),
        DevicePreset(id: "mobile.iphone_se", title: "iPhone SE", symbol: "iphone",
                     group: .mobile, userAgent: iphone, size: NSSize(width: 375, height: 667)),
        DevicePreset(id: "mobile.android", title: "Android · Chrome", symbol: "iphone",
                     group: .mobile, userAgent: android, size: NSSize(width: 412, height: 915)),
        // 平板 / 阅读器
        DevicePreset(id: "tablet.ipad", title: "iPad mini", symbol: "ipad",
                     group: .tablet, userAgent: ipad, size: NSSize(width: 768, height: 1024)),
        DevicePreset(id: "tablet.kindle", title: "Kindle", symbol: "book",
                     group: .tablet, userAgent: kindle, size: NSSize(width: 600, height: 800))
    ]

    /// 当前选中档位：优先按持久化 id，其次按 UA 反查
    static var current: DevicePreset? {
        if let id = Preferences.string(.devicePreset),
           let preset = all.first(where: { $0.id == id }) {
            return preset
        }
        let ua = Preferences.string(.customUserAgent)
        return all.first { $0.userAgent == ua }
    }

    static func id(forUserAgent ua: String?) -> String? {
        all.first { $0.userAgent == ua }?.id
    }
}

/// 桌面窗口尺寸档位（右键菜单「窗口尺寸›」与设置中心共用）
enum WindowSizes {
    struct Preset {
        let titleKey: String
        let width: CGFloat
        let height: CGFloat
    }

    static let all: [Preset] = [
        Preset(titleKey: "menu.size.small", width: 320, height: 400),
        Preset(titleKey: "menu.size.medium", width: 420, height: 560),
        Preset(titleKey: "menu.size.large", width: 560, height: 720),
        Preset(titleKey: "menu.size.wide", width: 720, height: 480),
        Preset(titleKey: "menu.size.phone", width: 430, height: 932),
        Preset(titleKey: "menu.size.tablet", width: 768, height: 1024),
        Preset(titleKey: "menu.size.desktop", width: 1024, height: 768)
    ]
}
