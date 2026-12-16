import AppKit

/// 单条消息行：AI 使用渐变方形头像 + 直排正文；用户使用 accent 渐变不对称圆角气泡。
/// 时间戳弱化显示，文本换行宽度跟随滚动视口。
final class ChatBubbleRowView: NSView {

    private let bubble = ChatGradientBubble()
    let textLabel = NSTextField(wrappingLabelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let bodyStack = NSStackView()
    private lazy var avatarView = SettingsGradientIcon(
        size: visualStyle == .assistant ? 26 : 22,
        cornerRadius: visualStyle == .assistant ? 8 : 7)

    private let isUser: Bool
    private let visualStyle: AIChatVisualStyle
    private var bubbleWidth: NSLayoutConstraint!
    private var bubbleMaxWidth: CGFloat = 360
    private let avatarBlockWidth: CGFloat = 40

    init(message: AIMessage, visualStyle: AIChatVisualStyle = .overlay) {
        self.isUser = message.role == .user
        self.visualStyle = visualStyle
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
        if isUser {
            let fraction: CGFloat = visualStyle == .assistant ? 0.75 : 0.82
            bubbleMaxWidth = max(120, floor(width * fraction))
        } else if visualStyle == .assistant {
            bubbleMaxWidth = max(160, width - avatarBlockWidth - 10)
        } else {
            bubbleMaxWidth = max(140, floor(width * 0.86) - 30)
        }
        bubbleWidth.constant = bubbleMaxWidth
        let horizontalPadding: CGFloat = isUser
            ? (visualStyle == .assistant ? 26 : 22)
            : 0
        textLabel.preferredMaxLayoutWidth = max(80, bubbleMaxWidth - horizontalPadding)
        invalidateIntrinsicContentSize()
    }

    static func paragraphStyle(fontSize: CGFloat, list: Bool = false) -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.minimumLineHeight = ceil(fontSize * 1.65)
        paragraph.maximumLineHeight = ceil(fontSize * 1.65)
        paragraph.paragraphSpacing = list ? 3 : 8
        paragraph.paragraphSpacingBefore = 0
        if list {
            paragraph.firstLineHeadIndent = 12
            paragraph.headIndent = 12
        }
        return paragraph
    }

    /// 流式增量：直接替换文本，滚动位置由外层处理。
    func update(text rawText: String) {
        let fontSize: CGFloat = visualStyle == .assistant ? 12.5 : 11.5
        // 连续空行只表达一次段落间距，避免额外空白段落叠加 8pt。
        let text = rawText.replacingOccurrences(
            of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        let paragraph = Self.paragraphStyle(fontSize: fontSize)
        let foregroundColor: NSColor = isUser
            ? (visualStyle == .assistant
               ? AIAssistantTheme.onAccent(for: effectiveAppearance)
               : .white)
            : (visualStyle == .assistant ? AIAssistantTheme.text : .labelColor)
        let formatted = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: foregroundColor,
            .paragraphStyle: paragraph
        ])
        let nsText = text as NSString
        var location = 0
        while location < nsText.length {
            let range = nsText.lineRange(for: NSRange(location: location, length: 0))
            let line = nsText.substring(with: range)
                .trimmingCharacters(in: .newlines)
            if line.range(of: #"^\s*([-*•]|\d+[.)])\s"#, options: .regularExpression) != nil {
                formatted.addAttribute(.paragraphStyle,
                                        value: Self.paragraphStyle(fontSize: fontSize, list: true),
                                        range: range)
            }
            location = NSMaxRange(range)
        }
        textLabel.attributedStringValue = formatted
        bubble.isUserBubble = isUser
        bubble.visualStyle = visualStyle
    }

    private func buildInterface() {
        translatesAutoresizingMaskIntoConstraints = false

        avatarView.configure(title: "AI", key: "assistant", symbol: "sparkles")
        avatarView.isHidden = isUser
        addSubview(avatarView)

        let fontSize: CGFloat = visualStyle == .assistant ? 12.5 : 11.5
        let paragraph = Self.paragraphStyle(fontSize: fontSize)
        textLabel.attributedStringValue = NSAttributedString(string: textLabel.stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize),
            .paragraphStyle: paragraph
        ])
        textLabel.font = .systemFont(ofSize: fontSize)
        textLabel.lineBreakMode = .byWordWrapping
        textLabel.maximumNumberOfLines = 0
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        // 保证短消息贴合内容宽度，长消息在最大宽度处正常换行。
        textLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        textLabel.setContentHuggingPriority(.required, for: .horizontal)
        bubble.addSubview(textLabel)

        timeLabel.font = .systemFont(ofSize: Typography.micro)
        timeLabel.textColor = visualStyle == .assistant
            ? AIAssistantTheme.text3(for: timeLabel.effectiveAppearance)
            : .tertiaryLabelColor
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        bodyStack.orientation = .vertical
        bodyStack.spacing = 4
        bodyStack.alignment = isUser ? .trailing : .leading
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyStack.addArrangedSubview(bubble)
        bodyStack.addArrangedSubview(timeLabel)
        addSubview(bodyStack)

        bubbleWidth = bubble.widthAnchor.constraint(lessThanOrEqualToConstant: bubbleMaxWidth)
        let textInsets: CGFloat = isUser ? (visualStyle == .assistant ? 13 : 11) : 0
        let topInset: CGFloat = isUser ? (visualStyle == .assistant ? 9 : 8) : 1
        let bottomInset: CGFloat = isUser ? (visualStyle == .assistant ? 9 : 8) : 0

        let bodyLeading = bodyStack.leadingAnchor.constraint(
            equalTo: isUser ? leadingAnchor : avatarView.trailingAnchor,
            constant: isUser ? 48 : 8)
        let bodyTrailing = bodyStack.trailingAnchor.constraint(
            equalTo: trailingAnchor)
        let textTrailing = textLabel.trailingAnchor.constraint(
            equalTo: bubble.trailingAnchor, constant: -textInsets)
        // 文档首次布局宽度为 0 时允许这些外部间距暂时让位，避免约束风暴。
        bodyLeading.priority = .defaultHigh
        bodyTrailing.priority = .defaultHigh
        textTrailing.priority = .defaultHigh

        NSLayoutConstraint.activate([
            avatarView.leadingAnchor.constraint(equalTo: leadingAnchor),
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
    var visualStyle: AIChatVisualStyle = .overlay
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
        layer?.cornerRadius = isUserBubble ? (visualStyle == .assistant ? 11 : 14) : 0
        if isUserBubble {
            layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner]
            // 右下角收窄为 4pt，形成不对称气泡。
            let mask = CAShapeLayer()
            let path = NSBezierPath(roundedRect: bounds, xRadius: visualStyle == .assistant ? 11 : 14, yRadius: visualStyle == .assistant ? 11 : 14)
            mask.path = path.cgPath
            layer?.mask = nil
            layer?.cornerRadius = visualStyle == .assistant ? 11 : 14
            layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner]
            gradient.cornerRadius = visualStyle == .assistant ? 11 : 14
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
        if visualStyle == .assistant {
            gradient.colors = [accent.cgColor, accent.cgColor]
        } else {
            gradient.colors = [accent.cgColor,
                               accent.blended(withFraction: 0.24, of: .systemBlue)?.cgColor ?? accent.cgColor]
        }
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
