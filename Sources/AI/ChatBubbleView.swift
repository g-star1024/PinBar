import AppKit

/// 单条消息行（豆包式排版）：AI 消息左侧圆形头像 + 无气泡正文（直排文本），
/// 用户消息右侧 accent 气泡（蓝底白字、无头像）。身份由头像/对齐方向表达，
/// 不再使用「你/AI」文字标签。文本 NSTextField 自动换行，最大宽度不超过行宽 78%。
final class ChatBubbleRowView: NSView {

    private let bubble = DynamicColorView()
    private let textLabel = NSTextField(wrappingLabelWithString: "")
    private let avatarBox = DynamicColorView()
    private let avatarIcon = NSImageView()

    private let isUser: Bool
    private var bubbleWidth: NSLayoutConstraint!
    private var bubbleMaxWidth: CGFloat = 360
    /// AI 行头像块占位（头像 28 + 间距 8），气泡上界需为其留位。
    private let avatarBlockWidth: CGFloat = 36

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
        let reserve = isUser ? 0 : avatarBlockWidth
        bubbleMaxWidth = max(160, width * 0.78 - reserve)
        bubbleWidth.constant = bubbleMaxWidth
        textLabel.preferredMaxLayoutWidth = bubbleMaxWidth - Spacing.m * 2
        invalidateIntrinsicContentSize()
    }

    /// 流式增量：直接替换文本，滚动位置由外层处理。
    func update(text: String) {
        textLabel.stringValue = text
        bubble.dynamicBackgroundColor = isUser ? .controlAccentColor : .clear
        bubble.dynamicBorderColor = nil
        textLabel.textColor = isUser ? .white : .labelColor
    }

    private func buildInterface() {
        translatesAutoresizingMaskIntoConstraints = false

        // AI 头像：28pt 圆形容器 + sparkles 图标；用户行隐藏。
        avatarBox.wantsLayer = true
        avatarBox.layer?.cornerRadius = 14
        avatarBox.layer?.cornerCurve = .continuous
        avatarBox.dynamicBackgroundColor = .controlBackgroundColor
        avatarBox.dynamicBorderColor = .separatorColor
        avatarBox.translatesAutoresizingMaskIntoConstraints = false
        avatarIcon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        avatarIcon.contentTintColor = .secondaryLabelColor
        avatarIcon.translatesAutoresizingMaskIntoConstraints = false
        avatarBox.addSubview(avatarIcon)
        avatarBox.isHidden = isUser
        addSubview(avatarBox)

        bubble.wantsLayer = true
        bubble.layer?.cornerRadius = Radius.card
        bubble.layer?.cornerCurve = .continuous
        bubble.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bubble)

        textLabel.font = .systemFont(ofSize: Typography.emphasized)
        textLabel.lineBreakMode = .byWordWrapping
        textLabel.maximumNumberOfLines = 0
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        // wrappingLabel 的水平抗压优先级默认仅 250（被设计成可压缩换行）。用户气泡行被钉满
        // 整行宽、bubble 仅固定 trailing 且宽度只有上界约束，低抗压会让文字被压到极小、气泡
        // 坍缩成圆点。提到 750 保证短文本贴合内容宽度；bubble 宽度上界是 required(1000)，
        // 长文本撞上 maxWidth 时仍优先于 750，可正常换行，不产生约束冲突。
        textLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        bubble.addSubview(textLabel)

        bubbleWidth = bubble.widthAnchor.constraint(lessThanOrEqualToConstant: bubbleMaxWidth)
        NSLayoutConstraint.activate([
            avatarBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.m),
            avatarBox.topAnchor.constraint(equalTo: topAnchor),
            avatarBox.widthAnchor.constraint(equalToConstant: 28),
            avatarBox.heightAnchor.constraint(equalToConstant: 28),
            avatarIcon.centerXAnchor.constraint(equalTo: avatarBox.centerXAnchor),
            avatarIcon.centerYAnchor.constraint(equalTo: avatarBox.centerYAnchor),

            bubble.topAnchor.constraint(equalTo: topAnchor),
            bubble.bottomAnchor.constraint(equalTo: bottomAnchor),
            bubbleWidth,

            textLabel.topAnchor.constraint(equalTo: bubble.topAnchor, constant: Spacing.s),
            textLabel.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -Spacing.s),
            textLabel.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: Spacing.m),
            textLabel.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -Spacing.m)
        ])

        if isUser {
            NSLayoutConstraint.activate([
                bubble.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.m)
            ])
        } else {
            NSLayoutConstraint.activate([
                bubble.leadingAnchor.constraint(
                    equalTo: avatarBox.trailingAnchor, constant: Spacing.s)
            ])
        }
    }
}
