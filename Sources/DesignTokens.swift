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
