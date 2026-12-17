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

/// 覆盖层底部输入卡：共享 AIComposerCard 视觉，保留原有控制器接口。
final class BrowserChatInputCard: AIComposerCard, NSTextViewDelegate {

    let sendButton = AIComposerIconButton()
    let stopButton = NSButton()
    let skillButton = NSButton()
    let modelButton = NSButton()
    let inputTextView = OverlayInputTextView()

    var onSend: (() -> Void)?
    var onStop: (() -> Void)?
    var onTextChange: (() -> Void)?
    var onSkillPickerRequested: ((NSButton) -> Void)?
    var onModelPickerRequested: ((NSButton) -> Void)?

    private let inputScroll = NSScrollView()
    private let placeholderLabel = NSTextField(labelWithString: "")

    var inputText: String {
        get { inputTextView.string }
        set {
            inputTextView.string = newValue
            refreshPlaceholder()
        }
    }

    convenience init() {
        self.init(style: .overlay)
    }

    override init(style: AIComposerCard.Style) {
        super.init(style: style)
        buildInterface()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateControls(hasProvider: Bool, streaming: Bool) {
        let inputIsEmpty = inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.isEnabled = hasProvider && !streaming && !inputIsEmpty
        stopButton.isEnabled = streaming
    }

    func updateSkill(title: String?) {
        let resolved = title ?? LT("Assistant", "assistant.chat.skill.none")
        skillButton.title = resolved
        skillButton.setAccessibilityLabel(resolved)
    }

    func updateModel(title: String?) {
        let resolved = title ?? LT("Assistant", "assistant.chat.model.none")
        modelButton.title = resolved
        modelButton.setAccessibilityLabel(resolved)
    }

    private func buildInterface() {
        inputScroll.drawsBackground = false
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.borderType = .noBorder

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
        inputScroll.documentView = inputTextView

        placeholderLabel.stringValue = LT("Assistant", "assistant.chat.input_placeholder")
        placeholderLabel.font = .systemFont(ofSize: Typography.emphasized)
        placeholderLabel.textColor = .tertiaryLabelColor
        placeholderLabel.lineBreakMode = .byTruncatingTail

        sendButton.target = self
        sendButton.action = #selector(sendClicked)
        sendButton.setAccessibilityLabel(LT("Assistant", "assistant.chat.send"))
        stopButton.title = LT("Assistant", "assistant.chat.stop")
        stopButton.target = self
        stopButton.action = #selector(stopClicked)

        configurePickerButton(
            skillButton,
            title: LT("Assistant", "assistant.chat.skill.none"),
            symbol: "sparkles",
            identifier: "pinbar.overlay.skill",
            action: #selector(skillClicked)
        )
        configurePickerButton(
            modelButton,
            title: LT("Assistant", "assistant.chat.model.none"),
            symbol: "cpu",
            identifier: "pinbar.overlay.model",
            action: #selector(modelClicked)
        )
        skillButton.widthAnchor.constraint(lessThanOrEqualToConstant: 126).isActive = true
        modelButton.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true

        let toolbar = NSStackView(views: [skillButton, modelButton])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 6
        toolbar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        install(inputScroll: inputScroll,
                placeholder: placeholderLabel,
                send: sendButton,
                stop: stopButton,
                toolbar: toolbar)
    }

    private func configurePickerButton(_ button: NSButton,
                                        title: String,
                                        symbol: String,
                                        identifier: String,
                                        action: Selector) {
        button.title = title
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.target = self
        button.action = action
        button.cell?.lineBreakMode = .byTruncatingTail
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityLabel(title)
        button.applyAssistantStyle(.ghost,
                                   font: .systemFont(ofSize: 10.5, weight: .medium))
        button.setAssistantControlHeight(22)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    private func refreshPlaceholder() {
        placeholderLabel.isHidden = !inputTextView.string.isEmpty
    }

    func textDidChange(_ notification: Notification) {
        refreshPlaceholder()
        onTextChange?()
    }

    @objc private func sendClicked() { onSend?() }
    @objc private func stopClicked() { onStop?() }
    @objc private func skillClicked() { onSkillPickerRequested?(skillButton) }
    @objc private func modelClicked() { onModelPickerRequested?(modelButton) }
}
