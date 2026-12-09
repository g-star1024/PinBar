import Cocoa

/// 菜单栏定位针图标：轮廓与当前 AppIcon 保持一致，圆孔使用镂空透明区域。
/// 以 template 形式渲染，自动适配深浅色菜单栏。
enum MenuBarIcon {

    /// 生成指定尺寸的定位针图标（template）
    static func statusItemImage(size: CGFloat = 19) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            // 16×16 路径按统一比例缩放；分母越小针形越大（进一步放大菜单栏可见性）。
            let scale = rect.width / 16.5
            let inset = (rect.width - 16 * scale) / 2
            let ctx = NSGraphicsContext.current
            ctx?.saveGraphicsState()
            ctx?.cgContext.translateBy(x: inset, y: inset)
            ctx?.cgContext.scaleBy(x: scale, y: scale)

            NSColor.black.setFill()

            let pin = NSBezierPath()
            pin.move(to: NSPoint(x: 8, y: 1.4))
            pin.curve(to: NSPoint(x: 2.8, y: 8.4),
                       controlPoint1: NSPoint(x: 5.2, y: 4.4),
                       controlPoint2: NSPoint(x: 2.8, y: 6.2))
            pin.curve(to: NSPoint(x: 8, y: 14.4),
                       controlPoint1: NSPoint(x: 2.8, y: 11.7),
                       controlPoint2: NSPoint(x: 5.1, y: 14.4))
            pin.curve(to: NSPoint(x: 13.2, y: 8.4),
                       controlPoint1: NSPoint(x: 10.9, y: 14.4),
                       controlPoint2: NSPoint(x: 13.2, y: 11.7))
            pin.curve(to: NSPoint(x: 8, y: 1.4),
                       controlPoint1: NSPoint(x: 13.2, y: 6.2),
                       controlPoint2: NSPoint(x: 10.8, y: 4.4))
            pin.close()
            pin.appendOval(in: NSRect(x: 5.9, y: 7.1, width: 4.2, height: 4.2))
            pin.windingRule = .evenOdd
            pin.fill()

            ctx?.restoreGraphicsState()
            return true
        }
        image.isTemplate = true
        return image
    }
}
