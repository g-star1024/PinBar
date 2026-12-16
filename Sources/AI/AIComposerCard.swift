import AppKit

/// 输入卡固定尺寸图标按钮：关闭 AppKit bezel 的 alignment inset，
/// 使实际 layer 背景与 Auto Layout 的 30×30 区域完全一致。
final class AIComposerIconButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    }
}

/// AI 对话与 Agent 共用的输入卡外观和布局。
///
/// 现有控制器仍持有 textView、send/stop 与 toolbar，并保留 target/action；
/// 这里只统一视觉，不介入发送、流式更新、技能/模型菜单或 Agent 状态机。
class AIComposerCard: DynamicColorView {
    enum Style {
        case overlay
        case assistant
        case agent
    }

    let style: Style

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false
        dynamicBackgroundColor = AIAssistantTheme.surface
        dynamicBorderColor = AIAssistantTheme.lineStrong
        layer?.borderWidth = 1
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.06
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: 3)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 安装输入区和底部操作行。调用前各控件已完成自身 target/action 配置。
    func install(inputScroll: NSScrollView,
                 placeholder: NSView,
                 send: NSButton,
                 stop: NSButton,
                 toolbar: NSView? = nil) {
        [inputScroll, placeholder, send, stop].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        if let toolbar {
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(toolbar)
        }

        styleActionButton(send)
        send.identifier = NSUserInterfaceItemIdentifier("pinbar.assistant.send")
        send.setAccessibilityIdentifier("pinbar.assistant.send")
        let actionSize: CGFloat = style == .overlay ? 27 : 30
        send.setAssistantControlHeight(actionSize)
        styleStopButton(stop)

        let sendWidth = send.widthAnchor.constraint(equalToConstant: actionSize)
        let sendHeight = send.heightAnchor.constraint(equalToConstant: actionSize)
        sendWidth.priority = .required
        sendHeight.priority = .required
        let horizontalInset: CGFloat = style == .overlay ? 11 : Spacing.m
        let topInset: CGFloat = style == .overlay ? 8 : Spacing.s + 2
        let bottomInset: CGFloat = style == .overlay ? -7 : -Spacing.s + 2
        NSLayoutConstraint.activate([
            inputScroll.topAnchor.constraint(equalTo: topAnchor, constant: topInset),
            inputScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            inputScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset),

            placeholder.leadingAnchor.constraint(equalTo: inputScroll.leadingAnchor, constant: 6),
            placeholder.topAnchor.constraint(equalTo: inputScroll.topAnchor,
                                             constant: style == .overlay ? 4 : Spacing.s + 4),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -horizontalInset),

            send.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset),
            send.bottomAnchor.constraint(equalTo: bottomAnchor, constant: bottomInset),
            sendWidth,
            sendHeight,

            stop.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -Spacing.s),
            stop.centerYAnchor.constraint(equalTo: send.centerYAnchor),
            stop.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            stop.heightAnchor.constraint(equalToConstant: 26)
        ])

        if let toolbar {
            NSLayoutConstraint.activate([
                inputScroll.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -Spacing.xs),
                toolbar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.m),
                toolbar.trailingAnchor.constraint(lessThanOrEqualTo: stop.leadingAnchor, constant: -Spacing.s),
                toolbar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.s + 2),
                toolbar.heightAnchor.constraint(equalToConstant: 24)
            ])
        } else {
            inputScroll.bottomAnchor.constraint(equalTo: send.topAnchor,
                                                constant: style == .overlay ? -4 : -Spacing.s).isActive = true
        }
    }

    private func styleActionButton(_ button: NSButton) {
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.cell?.isBordered = false
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
        button.imagePosition = .imageOnly
        button.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
        button.setContentHuggingPriority(.defaultHigh, for: .vertical)
        button.applyAssistantStyle(.primary, font: .systemFont(ofSize: Typography.body, weight: .bold))
        button.layer?.cornerRadius = 8
        button.title = ""
    }

    private func styleStopButton(_ button: NSButton) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.applyAssistantStyle(.secondary, font: .systemFont(ofSize: Typography.caption, weight: .medium))
    }
}
