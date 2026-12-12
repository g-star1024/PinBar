import AppKit

/// 气泡消息流：NSScrollView 内纵向气泡栈，支持整段重渲染与流式增量追加。
/// 对齐豆包/DeepSeek 的对话排版。
///
/// 滚动实现说明：documentView 采用手动 frame（老式 NSScrollView 模式）。
/// 若把栈直接作为 documentView 并用 Auto Layout 钉住 top/bottom，AppKit 会把
/// 「约束满足」解释为滚动位置锁定——clipView.bounds.origin 被拉到负值，滚轮
/// 滚动后立即被拉回，表现为「内容溢出被裁剪但无法滚动」；同时内容高度需求
/// 还会沿外部 required 链把整个助手窗口撑破屏幕。改为：wrapper 作 documentView
/// （无任何挂接约束），栈在 wrapper 内钉四边决定高度，wrapper.frame 每次布局
/// 时按 fitting 尺寸手动设置——滚动完全自由，高度随内容增长。
final class ChatMessageStreamView: NSView {

    private let scrollView = NSScrollView()
    private let clipView = NSClipView()
    private let documentView = StreamDocumentView()
    private let stackView = NSStackView()
    private var bubbleRows: [ChatBubbleRowView] = []
    private var documentWidthConstraint: NSLayoutConstraint!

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
        documentView.addSubview(stackView)
        // 栈只钉 leading/trailing/top：高度由内容（行高约束）自然决定，
        // documentView.frame 高度 = 栈高 + 顶部边距，在 syncDocumentFrame 中手动设置。
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: documentView.topAnchor, constant: Spacing.m)
        ])
        // 宽度钉成常量（随视口宽度更新），内容换行宽度由此驱动。
        documentWidthConstraint = documentView.widthAnchor.constraint(equalToConstant: 0)
        documentWidthConstraint.priority = .defaultHigh
        documentWidthConstraint.isActive = true
        // wrapper 保持 translatesAutoresizingMask = true（默认），frame 手动管理。
        clipView.documentView = documentView

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    override func layout() {
        super.layout()
        bubbleRows.forEach { $0.setContainerWidth(clipView.bounds.width) }
        syncDocumentFrame()
    }

    /// 按当前视口宽度换算内容高度并同步 wrapper frame。
    private func syncDocumentFrame() {
        let width = clipView.bounds.width
        guard width > 0 else { return }
        documentWidthConstraint.constant = width
        documentView.layoutSubtreeIfNeeded()
        let height = max(0, stackView.frame.height + Spacing.m)
        documentView.frame = NSRect(x: 0, y: 0, width: width, height: height)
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
            syncDocumentFrame()
            scrollToBottom()
            return
        }
        for message in messages {
            addBubble(message: message)
        }
        syncDocumentFrame()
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
        syncDocumentFrame()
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
        let hintWidth = hint.widthAnchor.constraint(equalTo: stackView.widthAnchor,
                                                     constant: -Spacing.xl * 2)
        // 文档初始宽度为 0 时允许临时溢出，避免启动阶段的约束冲突。
        hintWidth.priority = .defaultHigh
        hintWidth.isActive = true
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
        let bottom = max(0, documentView.frame.height - clipView.bounds.height)
        clipView.scroll(to: NSPoint(x: 0, y: bottom))
        scrollView.reflectScrolledClipView(clipView)
    }
}

/// 滚动文档视图：flipped 坐标（原点在左上），内容自顶部向下排列，
/// scroll(to:) 的 y 语义与「向下滚动」一致。
private final class StreamDocumentView: NSView {
    override var isFlipped: Bool { true }
}
