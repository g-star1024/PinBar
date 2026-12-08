import Cocoa

/// 面板边缘拖拽改尺寸（对标 MenubarX）：
/// 透明覆盖层仅在右边缘和右下角参与命中；右下角显示双向斜箭头，
/// 按住后实时修改 Popover 尺寸，其余区域的点击/滚动正常交给网页和工具栏。
final class PopoverResizeView: NSView {

    /// 拖拽回调（宽、高，未 clamp —— clamp 由调用方处理）
    var onResize: ((CGFloat, CGFloat) -> Void)?
    /// 拖拽中回调（用于显示尺寸 toast；传入 .zero 表示结束）
    var onResizing: ((CGFloat, CGFloat) -> Void)?
    /// 手势结束，用于把最终尺寸同步给 NSPopover。
    var onResizeEnded: ((CGFloat, CGFloat) -> Void)?

    /// 常驻控件不参与窗口边缘缩放，避免覆盖层截获按钮点击。
    weak var excludedView: NSView?

    /// 右下角最靠近边缘的按钮；其可见区域始终优先响应点击，不显示缩放光标。
    weak var cornerControlView: NSView?

    /// Detach 后交给 NSWindow 原生缩放，此处停用
    var isActive = true {
        didSet {
            if !isActive {
                activeEdges = []
                startMouse = nil
                startSize = nil
            }
            window?.invalidateCursorRects(for: self)
        }
    }

    private struct Edges: OptionSet {
        let rawValue: Int
        static let right = Edges(rawValue: 1 << 0)
        static let bottom = Edges(rawValue: 1 << 1)
    }

    private let band: CGFloat = 10
    private let corner: CGFloat = 20
    private var activeEdges: Edges = []
    private var startMouse: NSPoint?
    private var startSize: NSSize?
    /// Intel 稳定档拖拽节流（蓝图 §05）：每 2 帧更新一次
    private var lastDragTime: TimeInterval = 0
    /// 右下角双向斜箭头，不使用 X 形图案。
    private static let diagonalCursor: NSCursor = {
        NSCursor(image: PopoverResizeView.diagonalImage(), hotSpot: NSPoint(x: 8, y: 8))
    }()

    private static func diagonalImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16))
        image.lockFocus()
        let path = NSBezierPath()
        path.lineCapStyle = .square
        path.lineJoinStyle = .miter
        path.move(to: NSPoint(x: 3, y: 9))
        path.line(to: NSPoint(x: 3, y: 13))
        path.line(to: NSPoint(x: 7, y: 13))
        path.move(to: NSPoint(x: 3, y: 13))
        path.line(to: NSPoint(x: 13, y: 3))
        path.move(to: NSPoint(x: 9, y: 3))
        path.line(to: NSPoint(x: 13, y: 3))
        path.line(to: NSPoint(x: 13, y: 7))
        path.lineWidth = 2.4
        NSColor.white.setStroke()
        path.stroke()
        path.lineWidth = 1.2
        NSColor.black.setStroke()
        path.stroke()
        image.unlockFocus()
        return image
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func layout() {
        super.layout()
        window?.invalidateCursorRects(for: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isActive, !isHidden, superview != nil else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        let active = edges(at: local)
        guard !active.isEmpty else { return nil }
        if let excludedView {
            let excludedPoint = convert(local, to: excludedView)
            if excludedView.bounds.contains(excludedPoint) {
                if let cornerControlView {
                    let controlPoint = convert(local, to: cornerControlView)
                    if cornerControlView.bounds.contains(controlPoint) {
                        return nil
                    }
                }
                // 工具栏默认不参与缩放，只保留最右下角的斜向缩放热区。
                return active.contains([.right, .bottom]) ? self : nil
            }
        }
        return self
    }

    private func edges(at point: NSPoint) -> Edges {
        var edges: Edges = []
        if point.x >= bounds.maxX - band { edges.insert(.right) }
        if point.y <= band { edges.insert(.bottom) }
        if point.x >= bounds.maxX - corner && point.y <= corner {
            edges.formUnion([.right, .bottom])
        }
        return edges
    }

    override func resetCursorRects() {
        guard isActive, !bounds.isEmpty else { return }
        let cornerRect = NSRect(x: bounds.maxX - corner, y: 0,
                                width: corner, height: corner)
        let controlRect: NSRect
        if let cornerControlView {
            controlRect = cornerControlView.convert(cornerControlView.bounds, to: self)
        } else {
            controlRect = .null
        }
        for rect in Self.rects(cornerRect, subtracting: controlRect) {
            addCursorRect(rect, cursor: Self.diagonalCursor)
        }

        let toolbarTop: CGFloat
        if let excludedView {
            toolbarTop = excludedView.convert(excludedView.bounds, to: self).maxY
        } else {
            toolbarTop = 0
        }
        let rightStart = max(corner, toolbarTop)
        if rightStart < bounds.maxY {
            addCursorRect(NSRect(x: bounds.maxX - band, y: rightStart,
                                 width: band, height: bounds.maxY - rightStart),
                          cursor: .resizeLeftRight)
        }
        // 底部工具栏覆盖整条底边时，只开放右下角，避免在按钮区域显示上下缩放光标。
        if toolbarTop <= band {
            addCursorRect(NSRect(x: 0, y: 0,
                                 width: max(bounds.width - corner, 0), height: band),
                          cursor: .resizeUpDown)
        }
    }

    /// 从缩放热区中挖掉按钮 frame，避免在菜单按钮上显示缩放光标。
    private static func rects(_ rect: NSRect, subtracting hole: NSRect) -> [NSRect] {
        guard !hole.isEmpty, rect.intersects(hole) else { return [rect] }
        let clipped = rect.intersection(hole)
        guard !clipped.isNull, !clipped.isEmpty else { return [rect] }

        var result: [NSRect] = []
        func append(_ piece: NSRect) {
            if piece.width > 0, piece.height > 0 { result.append(piece) }
        }
        append(NSRect(x: rect.minX, y: rect.minY,
                      width: clipped.minX - rect.minX, height: rect.height))
        append(NSRect(x: clipped.maxX, y: rect.minY,
                      width: rect.maxX - clipped.maxX, height: rect.height))
        append(NSRect(x: clipped.minX, y: rect.minY,
                      width: clipped.width, height: clipped.minY - rect.minY))
        append(NSRect(x: clipped.minX, y: clipped.maxY,
                      width: clipped.width, height: rect.maxY - clipped.maxY))
        return result
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        activeEdges = edges(at: local)
        guard isActive, !activeEdges.isEmpty else { return }
        startMouse = NSEvent.mouseLocation
        startSize = bounds.size
        lastDragTime = 0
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
            onResizing?(.zero, .zero)
            var finalSize = bounds.size
            if let startMouse, let startSize {
                let now = NSEvent.mouseLocation
                var width = startSize.width
                var height = startSize.height
                if activeEdges.contains(.right) { width += now.x - startMouse.x }
                if activeEdges.contains(.bottom) { height -= now.y - startMouse.y }
                finalSize = NSSize(width: width, height: height)
            }
            onResizeEnded?(finalSize.width, finalSize.height)
        }
        activeEdges = []
        startMouse = nil
        startSize = nil
        super.mouseUp(with: event)
    }
}
