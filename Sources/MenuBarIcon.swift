import Cocoa

/// 菜单栏图钉图标（v0.3.0 重设计）：纯矢量绘制的对称图钉，
/// 替换原先的 globe.desk.fill SF Symbol——更贴合「钉栏」语义、在 16–18pt 下清晰锐利。
/// 以 template 形式渲染，自动适配深浅色菜单栏；调用方可用 contentTintColor 染成主题 accent。
enum MenuBarIcon {

    /// 生成指定尺寸的图钉图标（template）
    static func statusItemImage(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            // 16×16 逻辑画布居中绘制，留 1pt 安全边距，避免菜单栏裁切
            let inset = (rect.width - 16) / 2
            let ctx = NSGraphicsContext.current
            ctx?.saveGraphicsState()
            ctx?.cgContext.translateBy(x: inset, y: inset)

            // 模板图标由系统染成白色或黑色，保证不同菜单栏背景下清晰可读
            NSColor.black.setFill()

            // 帽盖：顶部横向药丸（圆角矩形）
            let cap = NSBezierPath(roundedRect: NSRect(x: 3.5, y: 9, width: 9, height: 5),
                                   xRadius: 2.5, yRadius: 2.5)
            cap.fill()

            // 针尖：从帽盖底部向中心收窄的等腰三角形
            let needle = NSBezierPath()
            needle.move(to: NSPoint(x: 8, y: 1.5))
            needle.line(to: NSPoint(x: 10.8, y: 9.6))
            needle.line(to: NSPoint(x: 5.2, y: 9.6))
            needle.close()
            needle.fill()

            ctx?.restoreGraphicsState()
            return true
        }
        image.isTemplate = true
        return image
    }
}
