import Cocoa

/// 主题系统（PinBar 自有）：多套内置主题色，accent 贯穿进度线 / 标签选中 / 工具栏高亮 / 设置分栏。
/// 铁律：界面一律走 ThemeManager.accent，禁止直接引用 .controlAccentColor，以便运行时换肤。

extension Notification.Name {
    /// 主题切换（object = theme id），各 UI 组件监听后刷新已解析的 layer 颜色
    static let pinbarThemeChanged = Notification.Name("pinbar.themeChanged")
}

struct PinBarTheme {
    let id: String
    /// 名称本地化 key（走 L()）
    let nameKey: String
    /// 浅色外观下的 accent
    let light: NSColor
    /// 深色外观下的 accent
    let dark: NSColor

    /// 动态 accent：自动跟随当前外观（浅/深）切换
    var accent: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? self.dark : self.light
        }
    }
}

enum ThemeManager {

    static let themes: [PinBarTheme] = [
        PinBarTheme(id: "indigo",   nameKey: "theme.indigo",
                    light: NSColor(srgbRed: 0.36, green: 0.32, blue: 0.88, alpha: 1),
                    dark:  NSColor(srgbRed: 0.56, green: 0.50, blue: 1.00, alpha: 1)),
        PinBarTheme(id: "blue",     nameKey: "theme.blue",
                    light: NSColor(srgbRed: 0.18, green: 0.49, blue: 0.96, alpha: 1),
                    dark:  NSColor(srgbRed: 0.40, green: 0.67, blue: 1.00, alpha: 1)),
        PinBarTheme(id: "violet",   nameKey: "theme.violet",
                    light: NSColor(srgbRed: 0.55, green: 0.36, blue: 0.96, alpha: 1),
                    dark:  NSColor(srgbRed: 0.70, green: 0.55, blue: 1.00, alpha: 1)),
        PinBarTheme(id: "teal",     nameKey: "theme.teal",
                    light: NSColor(srgbRed: 0.08, green: 0.72, blue: 0.65, alpha: 1),
                    dark:  NSColor(srgbRed: 0.18, green: 0.83, blue: 0.75, alpha: 1)),
        PinBarTheme(id: "green",    nameKey: "theme.green",
                    light: NSColor(srgbRed: 0.13, green: 0.77, blue: 0.37, alpha: 1),
                    dark:  NSColor(srgbRed: 0.29, green: 0.87, blue: 0.50, alpha: 1)),
        PinBarTheme(id: "amber",    nameKey: "theme.amber",
                    light: NSColor(srgbRed: 0.96, green: 0.62, blue: 0.04, alpha: 1),
                    dark:  NSColor(srgbRed: 0.98, green: 0.75, blue: 0.20, alpha: 1)),
        PinBarTheme(id: "rose",     nameKey: "theme.rose",
                    light: NSColor(srgbRed: 0.96, green: 0.25, blue: 0.37, alpha: 1),
                    dark:  NSColor(srgbRed: 0.98, green: 0.44, blue: 0.55, alpha: 1)),
        PinBarTheme(id: "graphite", nameKey: "theme.graphite",
                    light: NSColor(srgbRed: 0.42, green: 0.45, blue: 0.50, alpha: 1),
                    dark:  NSColor(srgbRed: 0.62, green: 0.64, blue: 0.68, alpha: 1))
    ]

    static var current: PinBarTheme {
        let id = Preferences.string(.themeID) ?? "indigo"
        return themes.first { $0.id == id } ?? themes[0]
    }

    /// 当前动态 accent（视图取色请用此值；layer cgColor 需在主题变更通知后手动重设）
    static var accent: NSColor { current.accent }

    static func set(_ id: String) {
        guard themes.contains(where: { $0.id == id }) else { return }
        Preferences.set(id, for: .themeID)
        NotificationCenter.default.post(name: .pinbarThemeChanged, object: id)
    }
}

extension NSColor {
    /// 保留动态系统色的外观 provider；直接 withAlphaComponent 会按当前外观固化。
    func withDynamicAlphaComponent(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var resolved = self
            appearance.performAsCurrentDrawingAppearance {
                resolved = self.withAlphaComponent(alpha)
            }
            return resolved
        }
    }

    /// CGColor 不会跟随 NSColor 的动态 provider，需按视图当前外观解析后再交给 CALayer。
    func resolvedCGColor(for appearance: NSAppearance) -> CGColor {
        var result: CGColor?
        appearance.performAsCurrentDrawingAppearance {
            result = self.cgColor
        }
        return result ?? cgColor
    }
}

extension CGColor {
    /// 返回 alpha 置 1 的同色副本，用于自定义背景下把 popover chrome 半透明层整染为不透明，
    /// 避免半透明箭头叠系统白色材质后尖端发黑。
    func opaqueCopy() -> CGColor {
        guard let color = copy(alpha: 1.0) else { return self }
        return color
    }
}
