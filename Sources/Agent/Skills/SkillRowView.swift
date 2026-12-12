import Cocoa

/// 技能列表行：来源徽标（内置/已导入）+ 名称 + 描述 + 启用开关。
/// 内置技能与用户技能视觉同源，仅靠徽标区分；开关对两类技能都可用。
final class SkillRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("SkillRowView")

    private let rowBackground = SettingsRowBackground()
    private let iconView = SettingsGradientIcon(size: 28, cornerRadius: 8)
    private let sourceBadge = SettingsBadge(text: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let descriptionLabel = NSTextField(labelWithString: "")
    private let toggle = NSSwitch()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID

        nameLabel.font = Typography.body(.semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        descriptionLabel.font = Typography.caption()
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.lineBreakMode = .byTruncatingTail
        descriptionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.controlSize = .small

        let titleRow = NSStackView(views: [nameLabel, sourceBadge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        let textStack = NSStackView(views: [titleRow, descriptionLabel])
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
            rowBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            rowBackground.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            rowBackground.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            rowBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            iconView.leadingAnchor.constraint(equalTo: rowBackground.leadingAnchor, constant: 9),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -8),
            titleRow.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            titleRow.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),
            descriptionLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            descriptionLabel.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),

            toggle.trailingAnchor.constraint(equalTo: rowBackground.trailingAnchor, constant: -9),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(skill: Skill,
                   row: Int,
                   selected: Bool,
                   target: AnyObject,
                   action: Selector) {
        identifier = Self.reuseID
        sourceBadge.stringValue = skill.isBundled
            ? L("skills.source.bundled") : L("skills.source.user")
        sourceBadge.apply(tone: skill.isBundled ? .neutral : .accent)
        nameLabel.stringValue = skill.name
        descriptionLabel.stringValue = skill.description
        iconView.configure(title: skill.name, key: skill.id,
                           symbol: Self.symbol(for: skill.name))
        rowBackground.isRowSelected = selected
        toggle.tag = row
        toggle.state = skill.isEnabled ? .on : .off
        toggle.target = target
        toggle.action = action
    }

    func setRowSelected(_ selected: Bool) {
        rowBackground.isRowSelected = selected
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        rowBackground.isRowSelected = false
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
