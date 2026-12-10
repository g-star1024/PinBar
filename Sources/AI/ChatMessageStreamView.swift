import AppKit

/// 气泡消息流：NSScrollView 内纵向气泡栈，支持整段重渲染与流式增量追加。
/// 替代旧版纯文本 transcriptView，对齐豆包/DeepSeek 的对话排版。
final class ChatMessageStreamView: NSView {

    private let scrollView = NSScrollView()
    private let clipView = NSClipView()
    private let stackView = NSStackView()
    private var bubbleRows: [ChatBubbleRowView] = []
    private var streamWidthConstraint: NSLayoutConstraint!

    /// 流式生成中的最后一条 assistant 气泡；nil 表示当前没有进行中的气泡。
    private var streamingRow: ChatBubbleRowView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildInterface()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: 构建

    private func buildInterface() {
        translatesAutoresizingMaskIntoConstraints = false

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        clipView.drawsBackground = false
        scrollView.contentView = clipView

        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = Spacing.l
        stackView.translatesAutoresizingMaskIntoConstraints = false
        clipView.documentView = stackView

        streamWidthConstraint = stackView.widthAnchor.constraint(equalTo: clipView.widthAnchor)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stackView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: clipView.topAnchor, constant: Spacing.m),
            stackView.bottomAnchor.constraint(equalTo: clipView.bottomAnchor, constant: -Spacing.m),
            streamWidthConstraint
        ])
    }

    override func layout() {
        super.layout()
        let width = clipView.bounds.width
        bubbleRows.forEach { $0.setContainerWidth(width) }
    }

    // MARK: 渲染

    /// 整段重渲染（切换会话、流式终态落盘后调用）。
    func render(conversation: Conversation?) {
        stackView.subviews.forEach { $0.removeFromSuperview() }
        bubbleRows.removeAll()
        streamingRow = nil

        let messages = (conversation?.messages ?? [])
            .filter { $0.role == .user || $0.role == .assistant }
        guard !messages.isEmpty else {
            addEmptyHint()
            return
        }
        for message in messages {
            addBubble(message: message)
        }
        scrollToBottom()
    }

    /// 流式开始：把 started 事件里的会话（含空 assistant 占位）整体渲染并锁定最后一个气泡。
    func beginStreaming(conversation: Conversation) {
        render(conversation: conversation)
        streamingRow = bubbleRows.last
    }

    /// 流式增量：只更新最后一个气泡文本，避免整树重排。
    func appendStreamText(_ text: String) {
        guard let streamingRow else { return }
        let fullText = (streamingRowText ?? "") + text
        streamingRowText = fullText
        streamingRow.update(text: fullText)
        scrollToBottom()
    }

    /// 流式结束：解除增量状态，后续由终态事件整体重渲染。
    func endStreaming() {
        streamingRow = nil
        streamingRowText = nil
    }

    /// 无消息时的居中提示。
    private func addEmptyHint() {
        let hint = NSTextField(wrappingLabelWithString:
            LT("Assistant", "assistant.chat.transcript_empty"))
        hint.font = .systemFont(ofSize: Typography.emphasized)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        hint.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(hint)
        hint.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -Spacing.xl * 2).isActive = true
    }

    private func addBubble(message: AIMessage) {
        let row = ChatBubbleRowView(message: message)
        row.setContainerWidth(clipView.bounds.width)
        stackView.addArrangedSubview(row)
        if message.role == .user {
            // 用户气泡靠右：行宽撑满栈宽，气泡内部自身右对齐。
            row.widthAnchor.constraint(equalTo: stackView.widthAnchor).isActive = true
        }
        bubbleRows.append(row)
    }

    private var streamingRowText: String?

    private func scrollToBottom() {
        guard let documentView = scrollView.documentView else { return }
        let bottom = max(0, documentView.bounds.height - clipView.bounds.height)
        clipView.scroll(to: NSPoint(x: 0, y: bottom))
        scrollView.reflectScrolledClipView(clipView)
    }
}
