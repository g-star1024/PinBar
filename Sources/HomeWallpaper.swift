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

    /// Popover 箭头代表色：取线性渐变顶部色 primary（箭头正位于面板顶端）。
    var arrowColor: NSColor { primary }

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
        let directory = SpaceContext.dataDirectory
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 弹出系统选图面板，复制到当前空间的数据目录并返回绝对路径；用户取消返回 nil。
    static func chooseAndImportImage() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try? importImage(from: url)
    }

    /// 唯一文件名避免重复选图覆盖仍被其他偏好/备份引用的图片。
    /// 成功导入后才返回路径；调用方随后原子更新背景偏好。
    static func importImage(from source: URL,
                            directory: URL? = nil,
                            fileManager: FileManager = .default) throws -> String {
        let folder = try directory ?? self.directory()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = source.pathExtension
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        let pathExtension = ext.isEmpty ? "png" : ext
        let destination = folder.appendingPathComponent(
            "HomeBackground-\(UUID().uuidString).\(pathExtension)"
        )
        try fileManager.copyItem(at: source, to: destination)
        guard let image = NSImage(contentsOf: destination), image.size.width > 0,
              image.size.height > 0 else {
            try? fileManager.removeItem(at: destination)
            throw HomeBackgroundStoreError.invalidImage
        }
        return destination.path
    }

    /// 只解除偏好引用；不删除文件。旧实现会在切换/清除背景时立即删除图片，
    /// 导致仍被其他空间、备份或撤销状态引用的路径失效。
    static func discardImportedImage(at path: String?) {
        _ = path
    }
}

enum HomeBackgroundStoreError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        L("home.background.import_failed")
    }
}

// MARK: - 图片顶部平均色（用于同步 Popover 箭头颜色）

extension NSImage {

    /// 取图片顶部窄条的平均色。先压到小位图再采样，避免对全分辨率逐像素遍历。
    var topAverageColor: NSColor? {
        let sampleWidth = 24
        let sampleHeight = 8
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: sampleWidth,
            pixelsHigh: sampleHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: sampleWidth * 4,
            bitsPerPixel: 32
        ) else { return nil }

        rep.size = NSSize(width: sampleWidth, height: sampleHeight)
        NSGraphicsContext.saveGraphicsState()
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = context
        context.cgContext.setFillColor(NSColor.black.cgColor)
        context.cgContext.fill(CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight))
        // 小位图原点在左下，先翻转再按整幅绘制，使采样行对应图片顶部。
        context.cgContext.translateBy(x: 0, y: CGFloat(sampleHeight))
        context.cgContext.scaleBy(x: 1, y: -1)
        draw(in: CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        for x in 0..<sampleWidth {
            // y 取最顶两行，对应图片最上端（箭头所处位置）。
            for y in (sampleHeight - 2)..<sampleHeight {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                r += c.redComponent
                g += c.greenComponent
                b += c.blueComponent
            }
        }
        let count = CGFloat(sampleWidth * 2)
        guard count > 0 else { return nil }
        return NSColor(srgbRed: r / count, green: g / count, blue: b / count, alpha: 1)
    }
}

