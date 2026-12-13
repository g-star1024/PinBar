import AppKit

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
        layer?.cornerRadius = Radius.settingsCard
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false
        dynamicBackgroundColor = .textBackgroundColor
        dynamicBorderColor = NSColor.separatorColor.withDynamicAlphaComponent(0.5)
        layer?.borderWidth = 0.5
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.07
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -2)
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
        styleStopButton(stop)

        NSLayoutConstraint.activate([
            inputScroll.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.s + 2),
            inputScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.m),
            inputScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.m),

            placeholder.leadingAnchor.constraint(equalTo: inputScroll.leadingAnchor, constant: 6),
            placeholder.topAnchor.constraint(equalTo: inputScroll.topAnchor, constant: Spacing.s + 4),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.m),

            send.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.m),
            send.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.s + 2),
            send.widthAnchor.constraint(equalToConstant: 30),
            send.heightAnchor.constraint(equalToConstant: 30),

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
            inputScroll.bottomAnchor.constraint(equalTo: send.topAnchor, constant: -Spacing.s).isActive = true
        }
    }

    private func styleActionButton(_ button: NSButton) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
        button.imagePosition = .imageOnly
        button.applyPrimaryStyle(font: .systemFont(ofSize: Typography.body, weight: .bold))
        button.layer?.cornerRadius = 15
        button.title = ""
    }

    private func styleStopButton(_ button: NSButton) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.applySubtleStyle(font: .systemFont(ofSize: Typography.caption, weight: .medium))
    }
}
