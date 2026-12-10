import AppKit

/// 会话消息 → 富文本渲染：角色标题头 + 消息正文，并自动滚动到底部。
/// 供访问窗沉浸覆盖层与独立 AI 窗口共用同一套排版。
enum ChatTranscriptRenderer {

    static func render(_ conversation: Conversation?, into textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        let messages = (conversation?.messages ?? [])
            .filter { $0.role == .user || $0.role == .assistant }
        let result = NSMutableAttributedString()
        if messages.isEmpty {
            result.append(NSAttributedString(
                string: LT("Assistant", "assistant.chat.transcript_empty"),
                attributes: [.font: NSFont.systemFont(ofSize: Typography.emphasized),
                             .foregroundColor: NSColor.secondaryLabelColor]))
        } else {
            for (index, message) in messages.enumerated() {
                let isUser = message.role == .user
                let headerText = isUser
                    ? LT("Assistant", "assistant.chat.role.user")
                    : LT("Assistant", "assistant.chat.role.assistant")
                let headerColor = isUser ? ThemeManager.accent : NSColor.secondaryLabelColor
                result.append(NSAttributedString(
                    string: headerText + "\n",
                    attributes: headerAttributes(color: headerColor,
                                                 spacingBefore: index == 0 ? 0 : 14)))
                result.append(NSAttributedString(string: message.content,
                                                 attributes: contentAttributes()))
            }
        }
        storage.beginEditing()
        storage.setAttributedString(result)
        storage.endEditing()
        scrollToBottom(textView)
    }

    static func append(_ text: String, into textView: NSTextView) {
        guard let storage = textView.textStorage, !text.isEmpty else { return }
        storage.append(NSAttributedString(string: text, attributes: contentAttributes()))
        scrollToBottom(textView)
    }

    static func makeTranscriptView() -> NSTextView {
        let textView = NSTextView(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 0, height: Spacing.m)
        textView.font = .systemFont(ofSize: Typography.emphasized)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        return textView
    }

    private static func headerAttributes(color: NSColor, spacingBefore: CGFloat)
        -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = 5
        return [.font: NSFont.boldSystemFont(ofSize: Typography.body),
                .foregroundColor: color,
                .paragraphStyle: style]
    }

    private static func contentAttributes() -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: Typography.emphasized),
         .foregroundColor: NSColor.labelColor]
    }

    private static func scrollToBottom(_ textView: NSTextView) {
        let length = (textView.string as NSString).length
        guard length > 0 else { return }
        textView.scrollRangeToVisible(NSRange(location: length, length: 0))
    }
}
