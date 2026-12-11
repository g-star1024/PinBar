import Cocoa

// MARK: - 代码生成壁纸（零资源体积、无版权，渐变 + 径向光斑 + 确定性噪点）

/// 六张内置渐变壁纸。rawValue 持久化于 `pinbar.homeWallpaperID`，不可改名。
enum HomeWallpaper: String, CaseIterable {
    case aurora
    case sunset
    case ocean
    case forest
    case violet
    case graphite

    /// 线性渐变起点色（sRGB 分量 0–1）
    fileprivate var primary: NSColor {
        switch self {
        case .aurora: return NSColor(srgbRed: 0.05, green: 0.09, blue: 0.20, alpha: 1)
        case .sunset: return NSColor(srgbRed: 0.20, green: 0.10, blue: 0.28, alpha: 1)
        case .ocean: return NSColor(srgbRed: 0.03, green: 0.13, blue: 0.30, alpha: 1)
        case .forest: return NSColor(srgbRed: 0.06, green: 0.17, blue: 0.13, alpha: 1)
        case .violet: return NSColor(srgbRed: 0.15, green: 0.10, blue: 0.30, alpha: 1)
        case .graphite: return NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1)
        }
    }

    /// 线性渐变终点色
    fileprivate var secondary: NSColor {
        switch self {
        case .aurora: return NSColor(srgbRed: 0.10, green: 0.42, blue: 0.38, alpha: 1)
        case .sunset: return NSColor(srgbRed: 0.85, green: 0.42, blue: 0.28, alpha: 1)
        case .ocean: return NSColor(srgbRed: 0.08, green: 0.45, blue: 0.62, alpha: 1)
        case .forest: return NSColor(srgbRed: 0.28, green: 0.45, blue: 0.30, alpha: 1)
        case .violet: return NSColor(srgbRed: 0.45, green: 0.25, blue: 0.62, alpha: 1)
        case .graphite: return NSColor(srgbRed: 0.32, green: 0.34, blue: 0.40, alpha: 1)
        }
    }

    /// 径向光斑颜色
    fileprivate var accent: NSColor {
        switch self {
        case .aurora: return NSColor(srgbRed: 0.30, green: 0.85, blue: 0.75, alpha: 1)
        case .sunset: return NSColor(srgbRed: 1.00, green: 0.62, blue: 0.45, alpha: 1)
        case .ocean: return NSColor(srgbRed: 0.40, green: 0.78, blue: 0.98, alpha: 1)
        case .forest: return NSColor(srgbRed: 0.62, green: 0.85, blue: 0.45, alpha: 1)
        case .violet: return NSColor(srgbRed: 0.78, green: 0.50, blue: 0.98, alpha: 1)
        case .graphite: return NSColor(srgbRed: 0.55, green: 0.62, blue: 0.75, alpha: 1)
        }
    }

    /// 线性渐变角度（度，0 = 水平向右，90 = 竖直向上）
    fileprivate var angle: CGFloat {
        switch self {
        case .aurora: return 78
        case .sunset: return 82
        case .ocean: return 70
        case .forest: return 75
        case .violet: return 80
        case .graphite: return 68
        }
    }

    /// 光斑中心在画布中的归一化位置（0–1）
    fileprivate var highlightCenter: NSPoint {
        switch self {
        case .aurora: return NSPoint(x: 0.78, y: 0.82)
        case .sunset: return NSPoint(x: 0.28, y: 0.80)
        case .ocean: return NSPoint(x: 0.72, y: 0.75)
        case .forest: return NSPoint(x: 0.25, y: 0.78)
        case .violet: return NSPoint(x: 0.75, y: 0.80)
        case .graphite: return NSPoint(x: 0.70, y: 0.72)
        }
    }

    /// 光斑半径相对画布宽度的比例
    fileprivate var highlightRadiusRatio: CGFloat { 0.55 }

    /// 噪点密度（每千像素的点数），极低值仅提供质感
    fileprivate var noiseDensity: CGFloat { 0.12 }

    /// 进程内缓存：缩略图与全尺寸同源渲染，按 id+尺寸复用
    private static let cache = NSCache<NSString, NSImage>()

    /// 按给定尺寸渲染壁纸；同 id 同尺寸直接取缓存
    func render(size: NSSize) -> NSImage {
        let key = "\(rawValue)-\(Int(size.width))x\(Int(size.height))" as NSString
        if let cached = Self.cache.object(forKey: key) { return cached }

        let image = NSImage(size: size)
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: size)

        // 1. 线性渐变打底
        NSGradient(colors: [primary, secondary])?.draw(in: rect, angle: angle)

        // 2. 径向高光（accent 向外透明消散）
        let center = NSPoint(x: size.width * highlightCenter.x,
                             y: size.height * highlightCenter.y)
        let radius = size.width * highlightRadiusRatio
        let glow = NSGradient(colors: [accent.withAlphaComponent(0.38),
                                       accent.withAlphaComponent(0.0)])
        glow?.draw(fromCenter: center, radius: 0,
                   toCenter: center, radius: radius,
                   options: .drawsBeforeStartingLocation)

        // 3. 确定性噪点：种子固定，同一壁纸每次渲染纹理一致
        var seed: UInt64 = rawValue.utf8.reduce(5381) { ($0 &* 33) &+ UInt64($1) }
        func nextRandom() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(seed >> 33) / CGFloat(1 << 31)
        }
        let pointCount = max(40, Int(size.width * size.height * noiseDensity / 1000))
        for _ in 0..<pointCount {
            let x = nextRandom() * size.width
            let y = nextRandom() * size.height
            let light = nextRandom() > 0.5
            (light ? NSColor.white : NSColor.black)
                .withAlphaComponent(0.02).set()
            NSRect(x: x, y: y, width: 1, height: 1).fill()
        }

        image.unlockFocus()
        Self.cache.setObject(image, forKey: key)
        return image
    }
}

// MARK: - 首页背景自定义图片导入（设置窗与首页卡片共用）

enum HomeBackgroundStore {

    /// Application Support/PinBar 目录（不存在则创建）
    static func directory() throws -> URL {
        let manager = FileManager.default
        let directory = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                        appropriateFor: nil, create: true)
            .appendingPathComponent("PinBar", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 弹出系统选图面板，复制到 Application Support/PinBar 并返回绝对路径；用户取消返回 nil。
    static func chooseAndImportImage() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let manager = FileManager.default
            let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
            let destination = try directory().appendingPathComponent("HomeBackground.\(ext)")
            if manager.fileExists(atPath: destination.path) {
                try manager.removeItem(at: destination)
            }
            try manager.copyItem(at: url, to: destination)
            return destination.path
        } catch {
            return nil
        }
    }
}

