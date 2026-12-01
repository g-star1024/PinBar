import Cocoa

/// 站点切换组件集：
/// - SiteMonogram：徽章工厂（真实 favicon 优先，字母徽章兜底 · 蓝图 W4）
/// - HomeGridView：首页站点网格（对标 MenubarX 主页图标墙）

// MARK: - 字母徽章

enum SiteMonogram {

    /// 品牌识别色板：属于内容数据（站点识别色），非主题色，不随深浅色变化（铁律 5.2 例外：数据色）
    static let palette: [NSColor] = [
        NSColor(srgbRed: 0.36, green: 0.30, blue: 0.92, alpha: 1),  // indigo
        NSColor(srgbRed: 0.06, green: 0.72, blue: 0.89, alpha: 1),  // cyan
        NSColor(srgbRed: 0.95, green: 0.45, blue: 0.30, alpha: 1),  // coral
        NSColor(srgbRed: 0.16, green: 0.66, blue: 0.42, alpha: 1),  // green
        NSColor(srgbRed: 0.90, green: 0.30, blue: 0.42, alpha: 1),  // rose
        NSColor(srgbRed: 0.55, green: 0.45, blue: 0.88, alpha: 1),  // violet
        NSColor(srgbRed: 0.95, green: 0.68, blue: 0.20, alpha: 1),  // amber
        NSColor(srgbRed: 0.22, green: 0.55, blue: 0.85, alpha: 1),  // blue
        NSColor(srgbRed: 0.42, green: 0.72, blue: 0.40, alpha: 1),  // sage
        NSColor(srgbRed: 0.62, green: 0.36, blue: 0.80, alpha: 1)   // purple
    ]

    static func color(for key: String) -> NSColor {
        var hash = 5381
        for byte in key.utf8 {
            hash = (hash &* 33 &+ Int(byte)) & 0x7FFFFFFF
        }
        return palette[hash % palette.count]
    }

    static func letter(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? "?"
    }

    /// 生成圆形徽章：字母徽章打底，真实 favicon 加载后淡入覆盖（蓝图 W4）
    static func badge(title: String, key: String,
                      diameter: CGFloat, fontSize: CGFloat) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = color(for: key).withAlphaComponent(0.92).cgColor
        container.layer?.cornerRadius = diameter / 2
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: letter(for: title))
        label.font = .systemFont(ofSize: fontSize, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)

        let faviconView = NSImageView()
        faviconView.imageScaling = .scaleProportionallyUpOrDown
        faviconView.isHidden = true
        faviconView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(faviconView)

        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: diameter),
            container.heightAnchor.constraint(equalToConstant: diameter),
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            faviconView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            faviconView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            faviconView.topAnchor.constraint(equalTo: container.topAnchor),
            faviconView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        FaviconCache.shared.load(for: key) { [weak container, weak faviconView] image in
            guard let image, container != nil, let faviconView else { return }
            faviconView.image = image
            faviconView.isHidden = false
            faviconView.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.fast
                context.timingFunction = Motion.easeOut
                faviconView.animator().alphaValue = 1
            }
        }
        return container
    }
}

// MARK: - 点击闭包控件（hover 淡入 / press 缩放 · 蓝图 T6）
// 非约束：TabCell 继承并覆盖鼠标事件，因此类不能 final

class ClosureControl: NSControl {

    var onTap: (() -> Void)?
    /// hover 状态回调（用于徽章放大等联动动画）
    var onHoverChange: ((Bool) -> Void)?
    /// 是否绘制 hover 圆角底
    var hoverBackground = true
    /// 按压缩放比例
    var pressScale: CGFloat = 0.97

    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if hoverBackground {
            animateLayer { [weak self] in
                self?.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            }
        }
        onHoverChange?(true)
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if hoverBackground {
            animateLayer { [weak self] in
                self?.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
        onHoverChange?(false)
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let scale = pressScale
        animateLayer { [weak self] in
            self?.layer?.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.fast) { [weak self] in
            self?.animateLayer { [weak self] in
                self?.layer?.setAffineTransform(.identity)
            }
        }
        super.mouseDown(with: event)
    }

    /// 点击在 mouseUp 触发（标准体验），子类可在拖拽时抑制
    override func mouseUp(with event: NSEvent) {
        onTap?()
        super.mouseUp(with: event)
    }

    private func animateLayer(_ change: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.fast)
        CATransaction.setAnimationTimingFunction(Motion.easeOut)
        change()
        CATransaction.commit()
    }
}

// MARK: - 首页站点网格

final class HomeGridView: NSVisualEffectView {

    var onSelect: ((Bookmark) -> Void)?
    /// tile 右键菜单提供者（如：删除书签）
    var tileMenuProvider: ((Bookmark) -> NSMenu?)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Intel 稳定档降级纯色，去除 withinWindow 模糊（蓝图 §05）
        material = Perf.tier == .performance ? .underWindowBackground : .windowBackground
        blendingMode = .withinWindow
        state = .active
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ bookmarks: [Bookmark]) {
        subviews.forEach { $0.removeFromSuperview() }

        var rows: [[NSView]] = []
        let columns = 4
        let tiles = bookmarks.map { tile(for: $0) }
        stride(from: 0, to: tiles.count, by: columns).forEach { offset in
            let end = min(offset + columns, tiles.count)
            rows.append(Array(tiles[offset..<end]))
        }

        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.xPlacement = .fill
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.centerYAnchor.constraint(equalTo: centerYAnchor),
            grid.centerXAnchor.constraint(equalTo: centerXAnchor),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24)
        ])
    }

    private func tile(for bookmark: Bookmark) -> NSControl {
        let cell = ClosureControl()
        cell.toolTip = bookmark.url

        let badge = SiteMonogram.badge(title: bookmark.title, key: bookmark.url,
                                       diameter: 40, fontSize: 16)
        let label = NSTextField(labelWithString: bookmark.title)
        label.font = .systemFont(ofSize: 10.5)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1

        let column = NSStackView(views: [badge, label])
        column.orientation = .vertical
        column.spacing = 5
        column.alignment = .centerX
        column.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(column)

        NSLayoutConstraint.activate([
            cell.widthAnchor.constraint(greaterThanOrEqualToConstant: 78),
            cell.heightAnchor.constraint(equalToConstant: 74),
            column.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            column.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            column.leadingAnchor.constraint(greaterThanOrEqualTo: cell.leadingAnchor),
            column.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor)
        ])

        cell.onTap = { [weak self] in self?.onSelect?(bookmark) }
        // 起始页微交互（蓝图 T6）：hover 徽章放大上浮，按压 0.97
        cell.onHoverChange = { hovered in
            CATransaction.begin()
            CATransaction.setAnimationDuration(Motion.fast)
            CATransaction.setAnimationTimingFunction(Motion.easeOut)
            badge.layer?.setAffineTransform(hovered
                ? CGAffineTransform(scaleX: 1.06, y: 1.06).translatedBy(x: 0, y: -1)
                : .identity)
            CATransaction.commit()
        }
        cell.menu = tileMenuProvider?(bookmark)
        return cell
    }
}
