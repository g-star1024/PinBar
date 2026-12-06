import Cocoa

/// 面板边缘拖拽改尺寸（对标 MenubarX PopoverResize）：
/// 覆盖整个面板的透明视图，仅在右边缘、右下角和可见缩放手柄内参与命中，
/// 悬浮显示缩放光标、拖动实时改 Popover 尺寸；其余区域的点击/滚动正常穿透到网页。
final class PopoverResizeView: NSView {

    /// 拖拽回调（宽、高，未 clamp —— clamp 由调用方处理）
    var onResize: ((CGFloat, CGFloat) -> Void)?
    /// 拖拽中回调（用于显示尺寸 toast；传入 .zero 表示结束）
    var onResizing: ((CGFloat, CGFloat) -> Void)?

    /// 常驻控件不参与窗口边缘缩放，避免覆盖层截获按钮点击。
    weak var excludedView: NSView?
    /// 可见的右下角手柄；即使它不在边缘窄条内，也必须接收拖拽。
    weak var gripView: NSView?

    /// Detach 后交给 NSWindow 原生缩放，此处停用
    var isActive = true {
        didSet {
            if !isActive { activeEdges = [] }
            window?.invalidateCursorRects(for: self)
        }
    }

    private struct Edges: OptionSet {
        let rawValue: Int
        static let right = Edges(rawValue: 1 << 0)
        static let bottom = Edges(rawValue: 1 << 1)
    }

    private let band: CGFloat = 10        // v0.3.0：5 → 10pt，边缘更容易命中
    private let corner: CGFloat = 20
    private var activeEdges: Edges = []
    private var startMouse: NSPoint?
    private var startSize: NSSize?
    /// Intel 稳定档拖拽节流（蓝图 §05）：每 2 帧更新一次
    private var lastDragTime: TimeInterval = 0
    /// 角落专用对角光标（替代十字 crosshair，语义更清晰）
    private static let diagonalCursor: NSCursor = {
        NSCursor(image: PopoverResizeView.diagonalImage(), hotSpot: NSPoint(x: 8, y: 8))
    }()

    private static func diagonalImage() -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 16))
        img.lockFocus()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 3, y: 3));   p.line(to: NSPoint(x: 13, y: 13))
        p.move(to: NSPoint(x: 13, y: 3));  p.line(to: NSPoint(x: 3, y: 13))
        p.lineWidth = 1.6
        NSColor.white.setStroke()
        p.stroke()
        p.lineWidth = 0.8
        NSColor.black.setStroke()
        p.stroke()
        img.unlockFocus()
        return img
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isActive, !isHidden, let superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        let active = edges(at: local)
        if let excludedView {
            let excludedPoint = excludedView.convert(point, from: superview)
            if excludedView.bounds.contains(excludedPoint) {
                // 工具栏默认不参与缩放，但最右下角保留完整的对角缩放热区。
                return active == [.right, .bottom] ? self : nil
            }
        }
        return active.isEmpty ? nil : self
    }

    /// 手柄的可命中区域：向左、右、上放宽，但不向下侵入工具栏按钮。
    private var gripRect: NSRect? {
        guard let gripView, !gripView.isHidden, !gripView.bounds.isEmpty else { return nil }
        let base = gripView.convert(gripView.bounds, to: self)
        guard !base.isEmpty else { return nil }
        return NSRect(x: base.minX - 6,
                      y: base.minY,
                      width: base.width + 12,
                      height: base.height + 6)
    }

    private func edges(at point: NSPoint) -> Edges {
        var edges: Edges = []
        if let gripRect, gripRect.contains(point) {
            return [.right, .bottom]
        }
        if point.x >= bounds.maxX - band { edges.insert(.right) }
        if point.y <= band { edges.insert(.bottom) }
        // 右下角放大热区，方便命中
        if point.x >= bounds.maxX - corner && point.y <= corner {
            edges.formUnion([.right, .bottom])
        }
        return edges
    }

    override func resetCursorRects() {
        guard isActive else { return }
        // 右下角用对角箭头光标（用户反馈：不要十字按钮/十字光标）
        addCursorRect(NSRect(x: bounds.maxX - corner, y: 0,
                             width: corner, height: corner),
                      cursor: Self.diagonalCursor)
        addCursorRect(NSRect(x: bounds.maxX - band, y: corner,
                             width: band, height: max(bounds.height - corner, 0)),
                      cursor: .resizeLeftRight)
        addCursorRect(NSRect(x: 0, y: 0,
                             width: max(bounds.width - corner, 0), height: band),
                      cursor: .resizeUpDown)
        if let gripRect {
            addCursorRect(gripRect, cursor: Self.diagonalCursor)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        activeEdges = edges(at: local)
        guard isActive, !activeEdges.isEmpty else { return }
        startMouse = NSEvent.mouseLocation
        startSize = bounds.size
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startMouse, let startSize, !activeEdges.isEmpty else { return }
        if Perf.tier == .standard {
            let now = CACurrentMediaTime()
            guard now - lastDragTime >= 0.032 else { return }
            lastDragTime = now
        }
        let now = NSEvent.mouseLocation
        var width = startSize.width
        var height = startSize.height
        if activeEdges.contains(.right) { width += now.x - startMouse.x }
        // 屏幕坐标系 y 向上：向下拖 = 高度增加
        if activeEdges.contains(.bottom) { height -= now.y - startMouse.y }
        onResize?(width, height)
        onResizing?(width, height)
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if !activeEdges.isEmpty {
            onResizing?(.zero, .zero)   // 通知隐藏 toast
        }
        activeEdges = []
        startMouse = nil
        startSize = nil
        super.mouseUp(with: event)
    }
}
