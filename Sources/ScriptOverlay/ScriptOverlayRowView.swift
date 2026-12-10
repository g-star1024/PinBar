import Cocoa

/// 脚本弹层中的单行：左侧名称/描述/来源，右侧启停开关。
final class ScriptOverlayRowView: NSView {
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let sourceLabel = NSTextField(labelWithString: "")
    private let toggle = NSSwitch()

    /// 开关回调，参数为目标状态；仅 canToggle 为真时触发。
    var onToggle: ((Bool) -> Void)?

    private let entryID: UUID

    init(entry: ScriptOverlayEntry) {
        entryID = entry.id
        super.init(frame: .zero)
        setupSubviews()
        configure(with: entry)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupSubviews() {
        wantsLayer = true
        layer?.cornerRadius = Radius.control

        nameLabel.font = Typography.emphasized()
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1

        detailLabel.font = Typography.caption()
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1
        detailLabel.isHidden = true

        sourceLabel.font = Typography.micro()
        sourceLabel.textColor = .tertiaryLabelColor
        sourceLabel.lineBreakMode = .byTruncatingTail
        sourceLabel.maximumNumberOfLines = 1
        sourceLabel.isHidden = true

        toggle.target = self
        toggle.action = #selector(switchChanged(_:))
        toggle.controlSize = .small

        let textStack = NSStackView(views: [nameLabel, detailLabel, sourceLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        // 长脚本名/描述不得反向撑宽弹层：文本栈在水平方向拥抱可用宽度，
        // 抗压优先级低于开关，空间不足时由 label 尾部截断而非外扩。
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        [nameLabel, detailLabel, sourceLabel].forEach { label in
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [textStack, toggle])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Spacing.s
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.s),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.s),
            row.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.xs),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs),
            toggle.widthAnchor.constraint(lessThanOrEqualToConstant: 52),
            // 文本栈宽度被开关与内边距封顶，确保 fitting size 不会被长文案撑出卡片宽。
            textStack.widthAnchor.constraint(
                lessThanOrEqualTo: row.widthAnchor,
                multiplier: 1,
                constant: -(52 + Spacing.s))
        ])
    }

    private func configure(with entry: ScriptOverlayEntry) {
        nameLabel.stringValue = entry.name
        let detail = entry.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !detail.isEmpty {
            detailLabel.stringValue = detail
            detailLabel.isHidden = false
        }
        if !entry.source.isEmpty {
            sourceLabel.stringValue = entry.canToggle
                ? entry.source
                : L("script.overlay.directory_hint", entry.source)
            sourceLabel.isHidden = false
        }
        toggle.state = entry.enabled ? .on : .off
        toggle.isEnabled = entry.canToggle
        if !entry.canToggle {
            toggle.toolTip = L("script.overlay.directory_toggle_tip")
        }
    }

    @objc private func switchChanged(_ sender: NSSwitch) {
        onToggle?(sender.state == .on)
    }

    /// 重建 WebView 后用最新数据就地刷新，避免整列表重建闪烁。
    func updateState(enabled: Bool) {
        toggle.state = enabled ? .on : .off
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = .clear
    }
}
