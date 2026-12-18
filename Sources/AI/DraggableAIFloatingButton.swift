import AppKit

/// 悬浮 AI 入口的安全区域与归一化位置换算。
enum FloatingButtonPlacement {
    static let size: CGFloat = 36
    static let margin: CGFloat = 12

    /// 内容区避开顶部标签栏和底部工具栏；坐标与宿主 bounds 一致。
    static func safeBounds(in bounds: NSRect, flipped: Bool) -> NSRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        var safe = bounds
        if flipped {
            safe.origin.y += Metrics.tabbarHeight
            safe.size.height -= Metrics.tabbarHeight + Metrics.toolbarHeight
        } else {
            safe.origin.y += Metrics.toolbarHeight
            safe.size.height -= Metrics.tabbarHeight + Metrics.toolbarHeight
        }
        return safe.insetBy(dx: margin, dy: margin)
    }

    static func clampedOrigin(for proposed: NSPoint,
                              in bounds: NSRect,
                              flipped: Bool) -> NSPoint {
        let safe = safeBounds(in: bounds, flipped: flipped)
        guard safe.width >= size, safe.height >= size else {
            return NSPoint(x: bounds.midX - size / 2, y: bounds.midY - size / 2)
        }
        return NSPoint(
            x: min(max(proposed.x, safe.minX), safe.maxX - size),
            y: min(max(proposed.y, safe.minY), safe.maxY - size)
        )
    }

    static func defaultOrigin(in bounds: NSRect, flipped: Bool) -> NSPoint {
        let safe = safeBounds(in: bounds, flipped: flipped)
        return clampedOrigin(
            for: NSPoint(x: safe.maxX - size,
                         y: flipped ? safe.maxY - size : safe.minY),
            in: bounds,
            flipped: flipped)
    }

    static func normalizedCenter(for origin: NSPoint, in bounds: NSRect) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        return CGPoint(x: (origin.x + size / 2) / bounds.width,
                       y: (origin.y + size / 2) / bounds.height)
    }

    static func origin(for normalized: CGPoint, in bounds: NSRect, flipped: Bool) -> NSPoint {
        let center = NSPoint(x: normalized.x * bounds.width, y: normalized.y * bounds.height)
        return clampedOrigin(for: NSPoint(x: center.x - size / 2,
                                          y: center.y - size / 2),
                             in: bounds,
                             flipped: flipped)
    }
}

/// 图标只负责绘制，鼠标事件统一交给悬浮按钮父视图和手势识别器。
private final class FloatingButtonImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 悬浮 AI 入口：单击打开，拖动改变位置。
/// click 必须等待 pan 失败，因此拖动结束不会误触发打开。
final class DraggableAIFloatingButton: NSView {
    private let button = FloatingButtonImageView()
    let panRecognizer = NSPanGestureRecognizer()
    private let clickRecognizer = NSClickGestureRecognizer()
    private var isPressed = false

    var onOpen: (() -> Void)?
    var onPan: ((NSPanGestureRecognizer) -> Void)?

    var accessibilityLabel: String? {
        didSet {
            button.setAccessibilityLabel(accessibilityLabel)
            setAccessibilityLabel(accessibilityLabel)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = FloatingButtonPlacement.size / 2
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false

        button.isEditable = false
        button.imageScaling = .scaleProportionallyDown
        button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold))
        button.contentTintColor = .white
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)

        clickRecognizer.target = self
        clickRecognizer.action = #selector(handleClick(_:))
        clickRecognizer.delegate = self
        addGestureRecognizer(clickRecognizer)

        panRecognizer.target = self
        panRecognizer.action = #selector(handlePan(_:))
        panRecognizer.delegate = self
        addGestureRecognizer(panRecognizer)

        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        layer?.backgroundColor = ThemeManager.accent.resolvedCGColor(for: effectiveAppearance)
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.20
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layout()
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        beginPressFeedback()
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        let insideBounds = bounds.contains(location)
        if !insideBounds || panRecognizer.state == .began || panRecognizer.state == .changed {
            endPressFeedback()
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        endPressFeedback()
        super.mouseUp(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 {
            beginPressFeedback()
            endPressFeedback()
            onOpen?()
        } else {
            super.keyDown(with: event)
        }
    }

    private func beginPressFeedback() {
        isPressed = true
        let scale: CGFloat = Motion.reduceMotion ? 0.92 : 0.96
        CATransaction.begin()
        CATransaction.setDisableActions(false)
        CATransaction.setAnimationDuration(Motion.reduceMotion ? 0 : 0.08)
        CATransaction.setAnimationTimingFunction(Motion.easeOut)
        layer?.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
    }

    private func endPressFeedback() {
        guard isPressed else { return }
        isPressed = false
        CATransaction.begin()
        CATransaction.setDisableActions(false)
        CATransaction.setAnimationDuration(Motion.reduceMotion ? 0 : Motion.fast)
        CATransaction.setAnimationTimingFunction(Motion.easeOut)
        layer?.setAffineTransform(.identity)
        CATransaction.commit()
    }

    @objc private func handleClick(_ recognizer: NSClickGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        window?.makeFirstResponder(self)
        onOpen?()
    }

    @objc private func handlePan(_ recognizer: NSPanGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            endPressFeedback()
        case .ended, .cancelled, .failed:
            endPressFeedback()
        default:
            break
        }
        onPan?(recognizer)
    }
}

extension DraggableAIFloatingButton: NSGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        gestureRecognizer === clickRecognizer && otherGestureRecognizer === panRecognizer
    }
}
