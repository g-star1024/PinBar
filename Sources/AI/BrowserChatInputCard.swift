import AppKit

/// 输入框：Enter 发送，Shift+Enter 换行。
final class OverlayInputTextView: NSTextView {
    var onEnter: (() -> Void)?

    override func insertNewline(_ sender: Any?) {
        if let flags = NSApp.currentEvent?.modifierFlags, flags.contains(.shift) {
            super.insertNewline(sender)
        } else {
            onEnter?()
        }
    }
}

/// 覆盖层底部输入卡：多行输入框 + 占位提示 + 发送/停止按钮。
final class BrowserChatInputCard: DynamicColorView, NSTextViewDelegate {

    let sendButton = NSButton()
    let stopButton = NSButton()
    let inputTextView = OverlayInputTextView()

    var onSend: (() -> Void)?
    var onStop: (() -> Void)?
    var onTextChange: (() -> Void)?

    private let scrollView = NSScrollView()
    private let placeholderLabel = NSTextField(labelWithString: "")

    var inputText: String {
        get { inputTextView.string }
        set {
            inputTextView.string = newValue
            refreshPlaceholder()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildInterface()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateControls(hasProvider: Bool, streaming: Bool) {
        let inputIsEmpty = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.isEnabled = hasProvider && !streaming && !inputIsEmpty
        stopButton.isEnabled = streaming
    }

    private func buildInterface() {
        wantsLayer = true
        layer?.cornerRadius = Radius.card
        layer?.cornerCurve = .continuous
        dynamicBackgroundColor = .controlBackgroundColor
        dynamicBorderColor = .separatorColor
        translatesAutoresizingMaskIntoConstraints = false

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        inputTextView.isRichText = false
        inputTextView.drawsBackground = false
        inputTextView.font = .systemFont(ofSize: Typography.emphasized)
        inputTextView.textColor = .labelColor
        inputTextView.delegate = self
        inputTextView.onEnter = { [weak self] in self?.onSend?() }
        inputTextView.minSize = .zero
        inputTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                       height: CGFloat.greatestFiniteMagnitude)
        inputTextView.isVerticallyResizable = true
        inputTextView.isHorizontallyResizable = false
        inputTextView.autoresizingMask = [.width]
        inputTextView.textContainer?.widthTracksTextView = true
        inputTextView.textContainerInset = NSSize(width: 0, height: Spacing.s)
        scrollView.documentView = inputTextView

        placeholderLabel.stringValue = LT("Assistant", "assistant.chat.input_placeholder")
        placeholderLabel.font = .systemFont(ofSize: Typography.emphasized)
        placeholderLabel.textColor = .tertiaryLabelColor
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderLabel)

        sendButton.title = LT("Assistant", "assistant.chat.send")
        sendButton.bezelStyle = .rounded
        sendButton.target = self
        sendButton.action = #selector(sendClicked)
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sendButton)

        stopButton.title = LT("Assistant", "assistant.chat.stop")
        stopButton.bezelStyle = .rounded
        stopButton.target = self
        stopButton.action = #selector(stopClicked)
        stopButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stopButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.s),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.m),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.m),
            scrollView.bottomAnchor.constraint(equalTo: sendButton.topAnchor, constant: -Spacing.s),

            placeholderLabel.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 6),
            placeholderLabel.topAnchor.constraint(equalTo: scrollView.topAnchor,
                                                  constant: Spacing.s + 2),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor,
                                                       constant: -Spacing.m),

            sendButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.m),
            sendButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.s),
            sendButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            sendButton.heightAnchor.constraint(equalToConstant: 26),

            stopButton.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -Spacing.s),
            stopButton.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            stopButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
            stopButton.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    private func refreshPlaceholder() {
        placeholderLabel.isHidden = !inputTextView.string.isEmpty
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        refreshPlaceholder()
        onTextChange?()
    }

    @objc private func sendClicked() { onSend?() }
    @objc private func stopClicked() { onStop?() }
}
