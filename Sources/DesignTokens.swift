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
}

enum Radius {
    static let window: CGFloat = 10
    static let panel: CGFloat = 12
    static let card: CGFloat = 14
    static let control: CGFloat = 7
    static let badge: CGFloat = 999
}

enum Spacing {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
}

enum Metrics {
    static let toolbarHeight: CGFloat = 38
    static let tabbarHeight: CGFloat = 28
    static let progressHeight: CGFloat = 2
    static let panelMinWidth: CGFloat = 320
    static let panelMinHeight: CGFloat = 400
    static let panelMaxWidth: CGFloat = 1200
    static let panelMaxHeight: CGFloat = 1200
}

enum Glass {
    /// 底部工具栏
    static var toolbar: NSVisualEffectView.Material { .contentBackground }
    /// 悬浮弹层（透明度滑块等）
    static var hud: NSVisualEffectView.Material { .hudWindow }
    /// 起始页遮罩 —— Intel 稳定档降级纯色，去掉 withinWindow 模糊
    static var overlay: NSVisualEffectView.Material {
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
