import AppKit

/// 单条消息气泡行：用户消息右侧 accent 气泡，AI 消息左侧灰色气泡（豆包/DeepSeek 式）。
/// 文本采用 NSTextField 自动换行，气泡随内容自适应，最大宽度不超过行宽 78%。
final class ChatBubbleRowView: NSView {

    private let bubble = DynamicColorView()
    private let textLabel = NSTextField(wrappingLabelWithString: "")
    private let roleLabel = NSTextField(labelWithString: "")

    private let isUser: Bool
    private var bubbleWidth: NSLayoutConstraint!
    private var bubbleMaxWidth: CGFloat = 360

    init(message: AIMessage) {
        self.isUser = message.role == .user
        super.init(frame: .zero)
        buildInterface()
        update(text: message.content)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 容器宽度变化时同步气泡最大宽度与文本换行宽度。
    func setContainerWidth(_ width: CGFloat) {
        bubbleMaxWidth = max(160, width * 0.78)
        bubbleWidth.constant = bubbleMaxWidth
        textLabel.preferredMaxLayoutWidth = bubbleMaxWidth - Spacing.m * 2
        invalidateIntrinsicContentSize()
    }

    /// 流式增量：直接替换文本，保持滚动位置由外层处理。
    func update(text: String) {
        textLabel.stringValue = text
        roleLabel.stringValue = isUser
            ? LT("Assistant", "assistant.chat.role.user")
            : LT("Assistant", "assistant.chat.role.assistant")
        roleLabel.textColor = isUser ? ThemeManager.accent : .secondaryLabelColor
        bubble.dynamicBackgroundColor = isUser ? .controlAccentColor : .controlBackgroundColor
        bubble.dynamicBorderColor = isUser ? nil : .separatorColor
        textLabel.textColor = isUser ? .white : .labelColor
    }

    private func buildInterface() {
        translatesAutoresizingMaskIntoConstraints = false

        roleLabel.font = Typography.caption(.medium)
        roleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(roleLabel)

        bubble.wantsLayer = true
        bubble.layer?.cornerRadius = Radius.card
        bubble.layer?.cornerCurve = .continuous
        bubble.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bubble)

        textLabel.font = .systemFont(ofSize: Typography.emphasized)
        textLabel.lineBreakMode = .byWordWrapping
        textLabel.maximumNumberOfLines = 0
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(textLabel)

        bubbleWidth = bubble.widthAnchor.constraint(lessThanOrEqualToConstant: bubbleMaxWidth)
        NSLayoutConstraint.activate([
            roleLabel.topAnchor.constraint(equalTo: topAnchor),
            roleLabel.leadingAnchor.constraint(equalTo: bubble.leadingAnchor),
            roleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.m),

            bubble.topAnchor.constraint(equalTo: roleLabel.bottomAnchor, constant: 4),
            bubble.bottomAnchor.constraint(equalTo: bottomAnchor),
            bubbleWidth,

            textLabel.topAnchor.constraint(equalTo: bubble.topAnchor, constant: Spacing.s),
            textLabel.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -Spacing.s),
            textLabel.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: Spacing.m),
            textLabel.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -Spacing.m)
        ])

        if isUser {
            NSLayoutConstraint.activate([
                roleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.m),
                bubble.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.m)
            ])
        } else {
            NSLayoutConstraint.activate([
                roleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.m),
                bubble.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.m)
            ])
        }
    }
}
