import AppKit

/// 单条消息行：AI 使用渐变方形头像 + 直排正文；用户使用 accent 渐变不对称圆角气泡。
/// 时间戳弱化显示，文本换行宽度跟随滚动视口。
final class ChatBubbleRowView: NSView {

    private let bubble = ChatGradientBubble()
    private let textLabel = NSTextField(wrappingLabelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let bodyStack = NSStackView()
    private let avatarView = SettingsGradientIcon(size: 30, cornerRadius: 9)

    private let isUser: Bool
    private var bubbleWidth: NSLayoutConstraint!
    private var bubbleMaxWidth: CGFloat = 360
    private let avatarBlockWidth: CGFloat = 40

    init(message: AIMessage) {
        self.isUser = message.role == .user
        super.init(frame: .zero)
        buildInterface()
        update(text: message.content)
        timeLabel.stringValue = Self.timeFormatter.string(from: message.createdAt)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    /// 容器宽度变化时同步气泡最大宽度与文本换行宽度。
    func setContainerWidth(_ width: CGFloat) {
        let reserve = isUser ? 32 : avatarBlockWidth + 16
        bubbleMaxWidth = max(160, width * 0.78 - reserve)
        bubbleWidth.constant = bubbleMaxWidth
        let horizontalPadding: CGFloat = isUser ? 24 : 4
        textLabel.preferredMaxLayoutWidth = bubbleMaxWidth - horizontalPadding
        invalidateIntrinsicContentSize()
    }

    /// 流式增量：直接替换文本，滚动位置由外层处理。
    func update(text: String) {
        textLabel.stringValue = text
        textLabel.textColor = isUser ? .white : .labelColor
        bubble.isUserBubble = isUser
    }

    private func buildInterface() {
        translatesAutoresizingMaskIntoConstraints = false

        avatarView.configure(title: "AI", key: "assistant", symbol: "sparkles")
        avatarView.isHidden = isUser
        addSubview(avatarView)

        textLabel.font = .systemFont(ofSize: Typography.emphasized + 0.5)
        textLabel.lineBreakMode = .byWordWrapping
        textLabel.maximumNumberOfLines = 0
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        // 保证短消息贴合内容宽度，长消息在最大宽度处正常换行。
        textLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        textLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bubble.addSubview(textLabel)

        timeLabel.font = .systemFont(ofSize: Typography.micro)
        timeLabel.textColor = .tertiaryLabelColor
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        bodyStack.orientation = .vertical
        bodyStack.spacing = 4
        bodyStack.alignment = isUser ? .trailing : .leading
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyStack.addArrangedSubview(bubble)
        bodyStack.addArrangedSubview(timeLabel)
        addSubview(bodyStack)

        bubbleWidth = bubble.widthAnchor.constraint(lessThanOrEqualToConstant: bubbleMaxWidth)
        let textInsets: CGFloat = isUser ? 12 : 2
        let topInset: CGFloat = isUser ? 8 : 2
        let bottomInset: CGFloat = isUser ? 8 : 2

        let bodyLeading = bodyStack.leadingAnchor.constraint(
            equalTo: isUser ? leadingAnchor : avatarView.trailingAnchor,
            constant: isUser ? 60 : 10)
        let bodyTrailing = bodyStack.trailingAnchor.constraint(
            equalTo: trailingAnchor, constant: -Spacing.l)
        let textTrailing = textLabel.trailingAnchor.constraint(
            equalTo: bubble.trailingAnchor, constant: -textInsets)
        // 文档首次布局宽度为 0 时允许这些外部间距暂时让位，避免约束风暴。
        bodyLeading.priority = .defaultHigh
        bodyTrailing.priority = .defaultHigh
        textTrailing.priority = .defaultHigh

        NSLayoutConstraint.activate([
            avatarView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.l),
            avatarView.topAnchor.constraint(equalTo: topAnchor, constant: 2),

            bodyStack.topAnchor.constraint(equalTo: topAnchor),
            bodyStack.bottomAnchor.constraint(equalTo: bottomAnchor),
            bodyLeading,
            bodyTrailing,
            bubbleWidth,

            textLabel.topAnchor.constraint(equalTo: bubble.topAnchor, constant: topInset),
            textLabel.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -bottomInset),
            textLabel.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: textInsets),
            textTrailing
        ])
    }
}

/// 用户气泡使用 accent 渐变；AI 消息容器透明且不占额外内边距。
private final class ChatGradientBubble: NSView {
    var isUserBubble = false { didSet { updateColors() } }
    private let gradient = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        layer?.insertSublayer(gradient, at: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        gradient.frame = bounds
        layer?.cornerRadius = isUserBubble ? 14 : 0
        if isUserBubble {
            layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner]
            // 右下角收窄为 4pt，形成不对称气泡。
            let mask = CAShapeLayer()
            let path = NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14)
            mask.path = path.cgPath
            layer?.mask = nil
            layer?.cornerRadius = 14
            layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner]
            gradient.cornerRadius = 14
            gradient.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner]
        } else {
            gradient.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor]
        }
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        guard isUserBubble else {
            gradient.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor]
            return
        }
        let accent = ThemeManager.accent
        gradient.colors = [accent.cgColor,
                           accent.blended(withFraction: 0.24, of: .systemBlue)?.cgColor ?? accent.cgColor]
    }
}

private extension NSBezierPath {
    var cgPath: CGPath {
        let path = CGMutablePath()
        var points = [CGPoint](repeating: .zero, count: 3)
        for index in 0..<elementCount {
            let type = element(at: index, associatedPoints: &points)
            switch type {
            case .moveTo: path.move(to: points[0])
            case .lineTo: path.addLine(to: points[0])
            case .curveTo: path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .closePath: path.closeSubpath()
            @unknown default: break
            }
        }
        return path
    }
}
