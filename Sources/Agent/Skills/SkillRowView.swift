import Cocoa

/// 技能列表行：来源徽标（内置/已导入）+ 名称 + 描述 + 启用开关。
/// 内置技能与用户技能视觉同源，仅靠徽标区分；开关对两类技能都可用。
final class SkillRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("SkillRowView")

    private let sourceBadge = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let descriptionLabel = NSTextField(labelWithString: "")
    private let toggle = NSSwitch()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        sourceBadge.font = .systemFont(ofSize: Typography.mini, weight: .medium)
        sourceBadge.alignment = .center
        sourceBadge.wantsLayer = true
        sourceBadge.layer?.cornerRadius = Radius.control
        sourceBadge.layer?.cornerCurve = .continuous
        sourceBadge.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = Typography.emphasized(.bold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        descriptionLabel.font = .systemFont(ofSize: Typography.caption)
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.lineBreakMode = .byTruncatingTail
        descriptionLabel.translatesAutoresizingMaskIntoConstraints = false

        toggle.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sourceBadge)
        addSubview(nameLabel)
        addSubview(descriptionLabel)
        addSubview(toggle)

        NSLayoutConstraint.activate([
            sourceBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.s),
            sourceBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            sourceBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
            sourceBadge.heightAnchor.constraint(equalToConstant: 18),

            nameLabel.leadingAnchor.constraint(equalTo: sourceBadge.trailingAnchor, constant: Spacing.s),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.s),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -Spacing.s),

            descriptionLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            descriptionLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            descriptionLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            descriptionLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.s),

            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.s),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(skill: Skill,
                   row: Int,
                   target: AnyObject,
                   action: Selector) {
        identifier = Self.reuseID
        if skill.isBundled {
            sourceBadge.stringValue = L("skills.source.bundled")
            sourceBadge.textColor = .white
            sourceBadge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        } else {
            sourceBadge.stringValue = L("skills.source.user")
            sourceBadge.textColor = .secondaryLabelColor
            sourceBadge.layer?.backgroundColor = NSColor.separatorColor.cgColor
        }
        nameLabel.stringValue = skill.name
        descriptionLabel.stringValue = skill.description
        toggle.tag = row
        toggle.state = skill.isEnabled ? .on : .off
        toggle.target = target
        toggle.action = action
    }
}
