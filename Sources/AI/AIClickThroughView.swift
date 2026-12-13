import AppKit

/// 空态覆盖层：空白区域不拦截下层滚动，按钮等交互子视图仍可点击。
final class AIClickThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.01 else { return nil }
        // NSView.hitTest 的 point 是接收者 superview 坐标系中的点。
        // 先转为自身 bounds 坐标，再由每个子视图完成自己的坐标转换。
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for subview in subviews.reversed() {
            guard !subview.isHidden, subview.frame.contains(local) else { continue }
            if let hit = subview.hitTest(local) {
                var current: NSView? = hit
                while let view = current {
                    if view is NSButton { return hit }
                    if view === subview { break }
                    current = view.superview
                }
            }
        }
        return nil
    }
}
