import Cocoa

/// 状态栏图标生成器（对标 MenubarX IconGenerator + FaviconFinder）：
/// 命中缓存用真实 favicon（圆角裁切），否则字母徽章兜底并触发后台抓取。
enum IconGenerator {

    private static let iconSize: CGFloat = 20

    static func statusIcon(for bookmark: Bookmark, badge: Int = 0) -> NSImage {
        if let data = bookmark.customIconData, let image = NSImage(data: data) {
            return applyingBadge(badge, to: roundedIcon(
                from: image, size: NSSize(width: iconSize, height: iconSize)))
        }
        return statusIcon(url: bookmark.url, title: bookmark.title, badge: badge)
    }

    static func statusIcon(url urlString: String, title: String, badge: Int = 0) -> NSImage {
        let base: NSImage
        if let favicon = FaviconCache.shared.cached(for: urlString) {
            base = roundedIcon(from: favicon, size: NSSize(width: iconSize, height: iconSize))
        } else {
            // 未命中：预热缓存，抓取完成后由 PanelManager 监听通知刷新图标
            FaviconCache.shared.warm(urlString)
            base = letterIcon(url: urlString, title: title)
        }
        return applyingBadge(badge, to: base)
    }

    private static func applyingBadge(_ count: Int, to base: NSImage) -> NSImage {
        guard count > 0 else { return base }
        let size = NSSize(width: 25, height: iconSize)
        let image = NSImage(size: size, flipped: false) { _ in
            base.draw(in: NSRect(x: 0, y: 0, width: iconSize, height: iconSize))
            let text = count > 99 ? "99+" : "\(count)"
            let badgeRect = NSRect(x: 14, y: 0, width: 11, height: 11)
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: badgeRect).fill()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: text.count > 2 ? 5.5 : 6.5, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let textSize = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: badgeRect.midX - textSize.width / 2,
                                  y: badgeRect.midY - textSize.height / 2),
                      withAttributes: attributes)
            return true
        }
        image.isTemplate = false
        return image
    }

    /// 真实 favicon → 菜单栏尺寸的圆角图标（等比居中，超出部分裁切）
    private static func roundedIcon(from favicon: NSImage, size: NSSize) -> NSImage {
        let radius = Preferences.bool(.iconRounded) ? CGFloat(5) : CGFloat(0)
        let image = NSImage(size: size, flipped: false) { rect in
            let clip = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            clip.addClip()

            let aspect = favicon.size.width / max(favicon.size.height, 1)
            var drawRect = rect
            if aspect > 1 {
                drawRect.size.height = rect.height / aspect
                drawRect.origin.y = (rect.height - drawRect.height) / 2
            } else if aspect < 1 {
                drawRect.size.width = rect.width * aspect
                drawRect.origin.x = (rect.width - drawRect.width) / 2
            }
            favicon.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        image.isTemplate = false
        return image
    }

    /// 字母徽章兜底
    private static func letterIcon(url urlString: String, title: String) -> NSImage {
        let size = NSSize(width: iconSize, height: iconSize)
        let radius = Preferences.bool(.iconRounded) ? CGFloat(5) : CGFloat(0)
        let image = NSImage(size: size, flipped: false) { rect in
            SiteMonogram.color(for: urlString).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1),
                         xRadius: radius, yRadius: radius).fill()

            let letter = SiteMonogram.letter(for: title)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraph
            ]
            let text = NSAttributedString(string: letter, attributes: attributes)
            let textSize = text.size()
            text.draw(in: NSRect(x: 0,
                                 y: (rect.height - textSize.height) / 2 - 0.5,
                                 width: rect.width,
                                 height: textSize.height))
            return true
        }
        image.isTemplate = false
        return image
    }
}
