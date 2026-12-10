import Cocoa

// MARK: - 输入框：Enter 发送，Shift+Enter 换行

/// 助手窗口与 Agent 页共用的输入框：回车触发 onEnter，Shift+回车插入换行。
final class AssistantInputTextView: NSTextView {
    var onEnter: (() -> Void)?

    override func insertNewline(_ sender: Any?) {
        if let flags = NSApp.currentEvent?.modifierFlags, flags.contains(.shift) {
            super.insertNewline(sender)
        } else {
            onEnter?()
        }
    }

    /// Shift+Return 走 insertLineBreak:，固定换行
    override func insertLineBreak(_ sender: Any?) {
        super.insertLineBreak(sender)
    }
}
