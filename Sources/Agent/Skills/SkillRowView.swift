import Cocoa

/// 技能列表行：渐变 SF Symbol + 名称 + 来源/描述 + mini 启用开关。
/// 开关通过 identifier 携带带来源前缀的技能 ID，过滤后不依赖表格行号。
final class SkillRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("SkillRowView")

    private let rowBackground = SettingsRowBackground()
    private let iconView = SettingsGradientIcon(size: 29, cornerRadius: 7)
    private let sourceBadge = SettingsBadge(text: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let descriptionLabel = NSTextField(labelWithString: "")
    private let toggle = NSSwitch()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID

        nameLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        descriptionLabel.font = .systemFont(ofSize: 9.5)
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.lineBreakMode = .byTruncatingTail
        descriptionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        descriptionLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        sourceBadge.font = .systemFont(ofSize: 8.5, weight: .semibold)
        sourceBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.controlSize = .small

        let detailRow = NSStackView(views: [sourceBadge, descriptionLabel])
        detailRow.orientation = .horizontal
        detailRow.alignment = .centerY
        detailRow.spacing = 5
        detailRow.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [nameLabel, detailRow])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false

        rowBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowBackground)
        addSubview(iconView)
        addSubview(textStack)
        addSubview(toggle)

        NSLayoutConstraint.activate([
            rowBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            rowBackground.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            rowBackground.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            rowBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            iconView.leadingAnchor.constraint(equalTo: rowBackground.leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -7),
            nameLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),
            detailRow.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            detailRow.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),

            toggle.trailingAnchor.constraint(equalTo: rowBackground.trailingAnchor, constant: -7),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(skill: Skill,
                   selected: Bool,
                   target: AnyObject,
                   action: Selector) {
        identifier = Self.reuseID
        let maturity = skill.maturity == "experimental"
            ? " · " + L("skills.maturity.experimental") : ""
        sourceBadge.stringValue = (skill.isBundled
            ? L("skills.source.bundled") : L("skills.source.user")) + maturity
        sourceBadge.apply(tone: skill.maturity == "experimental" ? .warning : (skill.isBundled ? .neutral : .accent))
        nameLabel.stringValue = skill.name
        nameLabel.toolTip = skill.name
        let dependencyNote = skill.requires.isEmpty ? "" : " · " + String(
            format: L("skills.requires"), skill.requires.joined(separator: ", "))
        descriptionLabel.stringValue = skill.description + dependencyNote
        descriptionLabel.toolTip = descriptionLabel.stringValue
        iconView.configure(title: skill.name, key: skill.id,
                           symbol: Self.symbol(for: skill.name))
        rowBackground.isRowSelected = selected
        toggle.identifier = NSUserInterfaceItemIdentifier(skill.settingsSelectionKey)
        toggle.state = skill.isEnabled ? .on : .off
        toggle.target = target
        toggle.action = action
        toggle.setAccessibilityLabel(skill.name)
        toggle.setAccessibilityValue(skill.isEnabled
            ? L("skills.accessibility.enabled")
            : L("skills.accessibility.disabled"))
    }

    func setRowSelected(_ selected: Bool) {
        rowBackground.isRowSelected = selected
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        rowBackground.isRowSelected = false
        toggle.identifier = nil
        toggle.target = nil
        toggle.action = nil
    }

    private static func symbol(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("pdf") { return "doc.richtext" }
        if lower.contains("xlsx") || lower.contains("sheet") { return "tablecells" }
        if lower.contains("pptx") || lower.contains("slide") { return "rectangle.on.rectangle" }
        if lower.contains("docx") || lower.contains("doc") { return "doc.text" }
        return "sparkles"
    }
}
