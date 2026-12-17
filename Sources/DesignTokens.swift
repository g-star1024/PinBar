import Cocoa

/// 设计 Token 单一事实源（设计蓝图 v2.1 · 「精密玻璃」）
/// 铁律：界面代码禁止裸数字动画、硬编码间距/圆角，一律引用本表。

enum Motion {
    /// hover / tile / 按钮
    static let fast: TimeInterval = 0.15
    /// 工具栏 / 标签条 / 弹层
    static let base: TimeInterval = 0.18
    /// 起始页遮罩 / Detach 互转
    static let slow: TimeInterval = 0.35
    /// Toast / 钉住徽标（spring 出场）
    static let spring: TimeInterval = 0.45

    static let easeOut = CAMediaTimingFunction(name: .easeOut)
    /// Intel 稳定档将 spring 降级为 slow easeOut
    static var easeSpring: CAMediaTimingFunction {
        Perf.tier == .performance
            ? CAMediaTimingFunction(controlPoints: 0.34, 1.56, 0.64, 1)
            : easeOut
    }

    /// 系统「减弱动态效果」：开启后所有非必要动效退化为瞬时切换，仅保留布局变化。
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

extension NSView {
    /// 与按钮一致的按压缩放反馈；拖动按钮也可在 mouseDown 时调用。
    func performPressScaleFeedback(scale: CGFloat = 0.92) {
        guard !Motion.reduceMotion else {
            layer?.setAffineTransform(.identity)
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(false)
        CATransaction.setAnimationDuration(Motion.fast)
        CATransaction.setAnimationTimingFunction(Motion.easeOut)
        layer?.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()

        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.fast) { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(Motion.reduceMotion)
            CATransaction.setAnimationDuration(Motion.fast)
            CATransaction.setAnimationTimingFunction(Motion.easeOut)
            self.layer?.setAffineTransform(.identity)
            CATransaction.commit()
        }
    }
}

enum Radius {
    /// 卡片/大型浮层
    static let card: CGFloat = 14
    /// 设置中心分组卡片（预览 v2 规范：12pt）
    static let settingsCard: CGFloat = 12
    /// 设置列表数据行
    static let settingsRow: CGFloat = 10
    /// 标准 28pt 胶囊按钮的半圆角；运行时按按钮实际高度更新。
    static let settingsButton: CGFloat = 14
    /// 小控件（单元格、工具栏控件）——统一此前裸写的 5/6
    static let control: CGFloat = 6
    /// Toast/轻量弹层
    static let sheet: CGFloat = 5
    /// 胶囊徽标
    static let badge: CGFloat = 999
    /// 起始页站点 tile（圆角方形 favicon 裁切）
    static let tile: CGFloat = 12
}

/// 字体（点）：全站文字尺寸单一事实源，UI 代码禁止裸写 systemFont(ofSize:)。
/// 图标内部绘制（IconGenerator）等图形文字可例外并就近注释。
enum Typography {
    static let title: CGFloat = 20       // 页面/面板大标题
    static let settingsPageTitle: CGFloat = 22 // 设置中心固定页头标题
    static let subhead: CGFloat = 15     // 卡片/弹窗标题
    static let subheadline: CGFloat = 14 // 次级弹窗标题
    static let headline: CGFloat = 16    // 区块标题
    static let emphasized: CGFloat = 13  // 强调正文/小标题
    static let body: CGFloat = 12        // 正文
    static let caption: CGFloat = 11     // 辅助说明/标签
    static let micro: CGFloat = 10.5     // 紧凑标注
    static let mini: CGFloat = 10        // 标签页、网格角标

    static func title(_ weight: NSFont.Weight = .bold) -> NSFont { .systemFont(ofSize: title, weight: weight) }
    static func subhead(_ weight: NSFont.Weight = .semibold) -> NSFont { .systemFont(ofSize: subhead, weight: weight) }
    static func subheadline(_ weight: NSFont.Weight = .bold) -> NSFont { .systemFont(ofSize: subheadline, weight: weight) }
    static func headline(_ weight: NSFont.Weight = .semibold) -> NSFont { .systemFont(ofSize: headline, weight: weight) }
    static func emphasized(_ weight: NSFont.Weight = .semibold) -> NSFont { .systemFont(ofSize: emphasized, weight: weight) }
    static func body(_ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: body, weight: weight) }
    static func caption(_ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: caption, weight: weight) }
    static func micro(_ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: micro, weight: weight) }
    static func mini(_ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: mini, weight: weight) }
}

enum Spacing {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
}

/// 设置中心高保真预览（settings-center-redesign.html）的量化基准。
enum SettingsMetrics {
    static let windowWidth: CGFloat = 960
    static let windowHeight: CGFloat = 640
    static var designContentSize: NSSize { NSSize(width: windowWidth, height: windowHeight) }
    static let titlebarHeight: CGFloat = 42
    static let sidebarWidth: CGFloat = 204
    static let sidebarCollapsedWidth: CGFloat = 64
    static let pageHeaderHeight: CGFloat = 91
    static let contentInset: CGFloat = 28
    static let contentBottom: CGFloat = 26
    static let workspaceHeight: CGFloat = 466
    static let masterWidth: CGFloat = 236
    static let scriptMasterWidth: CGFloat = 226
    static let cardRadius: CGFloat = 10
    static let buttonHeight: CGFloat = 29
    static let buttonRadius: CGFloat = 7
    static let fieldHeight: CGFloat = 28
    static let rowMinHeight: CGFloat = 53
}

/// settings-center-redesign.html 的动态中性色与矢量图标。
enum PBPreviewAppearance {
    static func text2(for appearance: NSAppearance) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0xb5 / 255, green: 0xb5 / 255, blue: 0xc0 / 255, alpha: 1)
                : NSColor(srgbRed: 0x5d / 255, green: 0x5d / 255, blue: 0x68 / 255, alpha: 1)
        }
    }

    static func text3(for appearance: NSAppearance) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0x96 / 255, green: 0x96 / 255, blue: 0xa1 / 255, alpha: 1)
                : NSColor(srgbRed: 0x73 / 255, green: 0x73 / 255, blue: 0x7e / 255, alpha: 1)
        }
    }

    static var line: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor.white.withAlphaComponent(0.085)
                : NSColor(srgbRed: 20 / 255, green: 20 / 255, blue: 35 / 255, alpha: 0.085)
        }
    }

    static var lineStrong: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor.white.withAlphaComponent(0.14)
                : NSColor(srgbRed: 20 / 255, green: 20 / 255, blue: 35 / 255, alpha: 0.13)
        }
    }

    static var windowBackground: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0x20 / 255, green: 0x20 / 255, blue: 0x24 / 255, alpha: 1)
                : NSColor(srgbRed: 0xf6 / 255, green: 0xf6 / 255, blue: 0xf8 / 255, alpha: 1)
        }
    }

    static var sidebarBackground: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 31 / 255, green: 31 / 255, blue: 35 / 255, alpha: 0.88)
                : NSColor(srgbRed: 235 / 255, green: 235 / 255, blue: 240 / 255, alpha: 0.82)
        }
    }

    static var surface: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0x2a / 255, green: 0x2a / 255, blue: 0x30 / 255, alpha: 1)
                : .white
        }
    }

    static var surfaceSubtle: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0x25 / 255, green: 0x25 / 255, blue: 0x2a / 255, alpha: 1)
                : NSColor(srgbRed: 0xf7 / 255, green: 0xf7 / 255, blue: 0xf9 / 255, alpha: 1)
        }
    }
}

/// 与预览 HTML `<symbol>` 完全相同的 24×24 线性路径，模板渲染以跟随文字颜色。
enum PBPreviewIcon {
    private static let paths: [String: String] = [
        "search": #"<circle cx="11" cy="11" r="7" fill="none" stroke="black" stroke-width="1.8"/><path d="m16.5 16.5 4 4" fill="none" stroke="black" stroke-width="1.8" stroke-linecap="round"/>"#,
        "general": #"<circle cx="12" cy="12" r="3" fill="none" stroke="black" stroke-width="1.7"/><path d="M19.4 15a1.7 1.7 0 0 0 .34 1.88l.06.06-2.83 2.83-.06-.06A1.7 1.7 0 0 0 15 19.4a1.7 1.7 0 0 0-1 .6 1.7 1.7 0 0 0-.4 1.1V21h-4v-.09A1.7 1.7 0 0 0 8.6 19.4a1.7 1.7 0 0 0-1.88.34l-.06.06-2.83-2.83.06-.06A1.7 1.7 0 0 0 4.6 15a1.7 1.7 0 0 0-1.6-1H3v-4h.09A1.7 1.7 0 0 0 4.6 9a1.7 1.7 0 0 0-.34-1.88l-.06-.06 2.83-2.83.06.06A1.7 1.7 0 0 0 9 4.6a1.7 1.7 0 0 0 1-1.6V3h4v.09A1.7 1.7 0 0 0 15 4.6a1.7 1.7 0 0 0 1.88-.34l.06-.06 2.83 2.83-.06.06A1.7 1.7 0 0 0 19.4 9a1.7 1.7 0 0 0 1.6 1h.09v4H21a1.7 1.7 0 0 0-1.6 1Z" fill="none" stroke="black" stroke-width="1.5" stroke-linejoin="round"/>"#,
        "appearance": #"<path d="M12 3a9 9 0 1 0 0 18h1.2a1.8 1.8 0 0 0 1.3-3 1.8 1.8 0 0 1 1.3-3H18a3 3 0 0 0 3-3c0-5-4-9-9-9Z" fill="none" stroke="black" stroke-width="1.7"/><circle cx="7.5" cy="10" r="1" fill="black"/><circle cx="10" cy="6.8" r="1" fill="black"/><circle cx="14.2" cy="6.7" r="1" fill="black"/>"#,
        "privacy": #"<path d="M12 3 5 6v5c0 4.5 2.8 8.1 7 10 4.2-1.9 7-5.5 7-10V6l-7-3Z" fill="none" stroke="black" stroke-width="1.7"/><path d="m9 12 2 2 4-4" fill="none" stroke="black" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/>"#,
        "features": #"<rect x="4" y="4" width="6" height="6" rx="1.5" fill="none" stroke="black" stroke-width="1.7"/><rect x="14" y="4" width="6" height="6" rx="1.5" fill="none" stroke="black" stroke-width="1.7"/><rect x="4" y="14" width="6" height="6" rx="1.5" fill="none" stroke="black" stroke-width="1.7"/><rect x="14" y="14" width="6" height="6" rx="1.5" fill="none" stroke="black" stroke-width="1.7"/>"#,
        "script": #"<path d="m8 7-5 5 5 5m8-10 5 5-5 5m-2-13-4 16" fill="none" stroke="black" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>"#,
        "ai": #"<path d="m12 3 1.7 5.3L19 10l-5.3 1.7L12 17l-1.7-5.3L5 10l5.3-1.7L12 3Zm7 13 .8 2.2L22 19l-2.2.8L19 22l-.8-2.2L16 19l2.2-.8L19 16Z" fill="none" stroke="black" stroke-width="1.6" stroke-linejoin="round"/>"#,
        "mcp": #"<path d="m12 3 8 4.5v9L12 21l-8-4.5v-9L12 3Z" fill="none" stroke="black" stroke-width="1.7"/><path d="m4 7.5 8 4.5 8-4.5M12 12v9" fill="none" stroke="black" stroke-width="1.7"/>"#,
        "skills": #"<path d="m12 3 2.2 6.8L21 12l-6.8 2.2L12 21l-2.2-6.8L3 12l6.8-2.2L12 3Z" fill="none" stroke="black" stroke-width="1.7" stroke-linejoin="round"/>"#,
        "pro": #"<path d="m4 8 4 4 4-7 4 7 4-4-2 11H6L4 8Zm3 13h10" fill="none" stroke="black" stroke-width="1.7" stroke-linejoin="round"/>"#,
        "about": #"<circle cx="12" cy="12" r="9" fill="none" stroke="black" stroke-width="1.7"/><path d="M12 11v6m0-10v.2" fill="none" stroke="black" stroke-width="2" stroke-linecap="round"/>"#,
        "help": #"<circle cx="12" cy="12" r="9" fill="none" stroke="black" stroke-width="1.7"/><path d="M9.5 9a2.5 2.5 0 1 1 3.8 2.1c-.9.6-1.3 1-1.3 2.4m0 3v.2" fill="none" stroke="black" stroke-width="1.7" stroke-linecap="round"/>"#,
        "refresh": #"<path d="M20 7v5h-5M4 17v-5h5m10.2-3A7.5 7.5 0 0 0 6 6.5L4 9m16 6-2 2.5A7.5 7.5 0 0 1 4.8 15" fill="none" stroke="black" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/>"#,
        "plus": #"<path d="M12 5v14M5 12h14" fill="none" stroke="black" stroke-width="2" stroke-linecap="round"/>"#,
        "folder": #"<path d="M3 7a2 2 0 0 1 2-2h5l2 2h7a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7Z" fill="none" stroke="black" stroke-width="1.7"/>"#,
        "code": #"<path d="m8 7-5 5 5 5m8-10 5 5-5 5" fill="none" stroke="black" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>"#,
        "shield": #"<path d="M12 3 5 6v5c0 4.5 2.8 8.1 7 10 4.2-1.9 7-5.5 7-10V6l-7-3Z" fill="none" stroke="black" stroke-width="1.7"/>"#,
        "link": #"<path d="m10 14 4-4m-6 6-1 1a3.5 3.5 0 0 1-5-5l3-3a3.5 3.5 0 0 1 5 0m4-2 1-1a3.5 3.5 0 0 1 5 5l-3 3a3.5 3.5 0 0 1-5 0" fill="none" stroke="black" stroke-width="1.7" stroke-linecap="round"/>"#,
        "copy": #"<rect x="8" y="8" width="12" height="12" rx="2" fill="none" stroke="black" stroke-width="1.7"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2" fill="none" stroke="black" stroke-width="1.7"/>"#,
        "trash": #"<path d="M4 7h16M9 7V4h6v3m3 0-1 14H7L6 7m4 4v6m4-6v6" fill="none" stroke="black" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/>"#,
        "upload": #"<path d="M12 16V4m-4 4 4-4 4 4M5 15v4a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-4" fill="none" stroke="black" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>"#,
        "more": #"<circle cx="5" cy="12" r="1.3" fill="black"/><circle cx="12" cy="12" r="1.3" fill="black"/><circle cx="19" cy="12" r="1.3" fill="black"/>"#,
        "info": #"<circle cx="12" cy="12" r="9" fill="none" stroke="black" stroke-width="1.7"/><path d="M12 11v6m0-10v.2" fill="none" stroke="black" stroke-width="2" stroke-linecap="round"/>"#
    ]

    static func image(_ name: String, size: CGFloat = 15) -> NSImage? {
        guard let body = paths[name] else { return nil }
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">\#(body)</svg>"#
        guard let data = svg.data(using: .utf8), let image = NSImage(data: data) else { return nil }
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        return image
    }
}

enum Metrics {
    static let toolbarHeight: CGFloat = 27
    static let tabbarHeight: CGFloat = 28
    static let progressHeight: CGFloat = 2
    static let panelMinWidth: CGFloat = 320
    static let panelMinHeight: CGFloat = 400
    static let panelMaxWidth: CGFloat = 1200
    static let panelMaxHeight: CGFloat = 1200
    /// 起始页顶部胶囊搜索栏高度
    static let homeSearchHeight: CGFloat = 34
}

enum Glass {
    /// 底部工具栏
    static var toolbar: NSVisualEffectView.Material { .contentBackground }
    /// 弹层/卡片/授权卡统一材质（替代各处裸写的 .popover/.sidebar）
    static var popover: NSVisualEffectView.Material { .popover }
    static var sidebar: NSVisualEffectView.Material { .sidebar }
    /// 起始页遮罩 —— Intel 稳定档降级纯色，去掉 withinWindow 模糊
    static var homeOverlay: NSVisualEffectView.Material {
        Perf.tier == .performance ? .underWindowBackground : .windowBackground
    }
}

/// 性能档：编译期按架构切片自动分层（蓝图 §05）
enum Perf {
    enum Tier {
        case performance   // arm64 原生
        case standard      // Intel 稳定档
    }
    static let tier: Tier = {
        #if arch(arm64)
        return .performance
        #else
        return .standard
        #endif
    }()
}
