import Cocoa

/// 技能设置页：左侧表格（内置 + 用户技能，带来源徽标与启用开关），右侧只读详情。
///
/// 内置技能来自 Bundle 只读资源，禁用删除；用户技能来自 Application Support，
/// 支持导入/删除。两者都经 SkillCoordinator 统一路由。
final class SkillsSettingsViewController: NSViewController {
    /// 左侧技能列表固定宽度，详情面板从该列右侧开始布局。
    static let listWidth: CGFloat = 300

    private let coordinator: SkillCoordinator
    var skills: [Skill] = []
    private var selectedSkill: Skill?
    private var detailWorkItem: DispatchWorkItem?
    private var statusWorkItem: DispatchWorkItem?

    /// 详情面板的布局参考：leading 位于 300pt 列表右侧，top 与列表顶边对齐，
    /// 避免详情卡片与表格横向压盖。
    let detailPaneGuide = NSLayoutGuide()

    let pageHeader = SettingsPageHeader(icon: "sparkles", title: "", subtitle: "")
    let importButton = NSButton(title: L("skills.import"), target: nil, action: nil)
    let rescanButton = NSButton(title: L("skills.rescan"), target: nil, action: nil)
    let statusLabel = NSTextField(labelWithString: "")
    let invalidLabel = NSTextField(wrappingLabelWithString: "")
    let tableView = NSTableView()
    let emptyLabel = NSTextField(wrappingLabelWithString: L("skills.list.empty"))
    /// 详情卡片：标题/元信息/提示/正文都在卡内
    let detailCard = SettingsCard()
    private let detailTitleLabel = NSTextField(labelWithString: L("skills.detail.empty.title"))
    private let detailMetaLabel = NSTextField(labelWithString: "")
    private let noteLabel = NSTextField(wrappingLabelWithString: L("skills.detail.untrusted_note"))
    private let detailCodeBox = DynamicColorView()
    private let detailTextView = NSTextView()
    private let deleteButton = NSButton(title: L("skills.delete"), target: nil, action: nil)

    init(coordinator: SkillCoordinator = .shared) {
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        // flipped 根视图：settings 内容宿主是 flipped 文档视图，普通视图会上下镜像
        view = FlippedPaneView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        view.autoresizingMask = [.width, .height]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        rescan()
    }

    private func buildInterface() {
        pageHeader.setAndRender(icon: "sparkles",
                                title: L("skills.title"),
                                subtitle: L("skills.subtitle"))
        pageHeader.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageHeader)

        importButton.target = self
        importButton.action = #selector(importClicked)
        importButton.applyPrimaryStyle()
        importButton.translatesAutoresizingMaskIntoConstraints = false

        rescanButton.target = self
        rescanButton.action = #selector(rescanClicked)
        rescanButton.applySubtleStyle()
        rescanButton.translatesAutoresizingMaskIntoConstraints = false
        let headerButtons = NSStackView(views: [rescanButton, importButton])
        headerButtons.orientation = .horizontal
        headerButtons.spacing = Spacing.s
        headerButtons.translatesAutoresizingMaskIntoConstraints = false
        pageHeader.addTrailingView(headerButtons)

        statusLabel.font = .systemFont(ofSize: Typography.caption)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        invalidLabel.font = .systemFont(ofSize: Typography.caption)
        invalidLabel.textColor = .systemOrange
        invalidLabel.isHidden = true
        invalidLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(invalidLabel)

        let listScroll = makeTableScrollView()
        let listCard = SettingsCard(insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))
        listCard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(listCard)
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listCard.addSubview(listScroll)
        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: listCard.topAnchor, constant: 6),
            listScroll.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 6),
            listScroll.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -6),
            listScroll.bottomAnchor.constraint(equalTo: listCard.bottomAnchor, constant: -6)
        ])
        activateTableConstraints(listScroll, listCard: listCard)

        emptyLabel.font = .systemFont(ofSize: Typography.emphasized)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center

        buildDetailPane()
    }

    private func buildDetailPane() {
        // 先挂视图树再激活跨视图约束（detailCard 锚 detailPaneGuide）
        detailCard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detailCard)

        detailTitleLabel.font = Typography.subhead(.bold)
        detailTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        detailCard.addSubview(detailTitleLabel)

        detailMetaLabel.font = .systemFont(ofSize: Typography.caption)
        detailMetaLabel.textColor = .secondaryLabelColor
        detailMetaLabel.lineBreakMode = .byTruncatingMiddle
        detailMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        detailCard.addSubview(detailMetaLabel)

        noteLabel.font = .systemFont(ofSize: Typography.caption)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.isHidden = true
        detailCard.addSubview(noteLabel)

        detailCodeBox.wantsLayer = true
        detailCodeBox.layer?.cornerRadius = Radius.settingsRow
        detailCodeBox.layer?.cornerCurve = .continuous
        detailCodeBox.dynamicBackgroundColor = NSColor.labelColor.withDynamicAlphaComponent(0.045)
        detailCodeBox.translatesAutoresizingMaskIntoConstraints = false
        detailCard.addSubview(detailCodeBox)

        let detailScroll = NSScrollView()
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.hasVerticalScroller = true
        detailScroll.borderType = .noBorder
        detailScroll.drawsBackground = false

        detailTextView.isEditable = false
        detailTextView.isSelectable = true
        detailTextView.drawsBackground = false
        detailTextView.font = .monospacedSystemFont(ofSize: Typography.emphasized, weight: .regular)
        detailTextView.autoresizingMask = [.width]
        detailTextView.minSize = .zero
        detailTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        detailTextView.isVerticallyResizable = true
        detailTextView.textContainer?.widthTracksTextView = true
        detailScroll.documentView = detailTextView
        detailCard.addSubview(detailScroll)

        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.applyDangerStyle()
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        detailCard.addSubview(deleteButton)

        let inset = detailCard.insets
        NSLayoutConstraint.activate([
            // 详情区从列表右侧开始，避免与 300pt 宽的表格横向压盖。
            detailCard.leadingAnchor.constraint(equalTo: detailPaneGuide.leadingAnchor),
            detailCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.l),
            detailCard.topAnchor.constraint(equalTo: detailPaneGuide.topAnchor),
            detailCard.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Spacing.l),

            detailTitleLabel.leadingAnchor.constraint(equalTo: detailCard.leadingAnchor, constant: inset.left),
            detailTitleLabel.topAnchor.constraint(equalTo: detailCard.topAnchor, constant: inset.top),
            detailTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: detailCard.trailingAnchor, constant: -inset.right),
            detailMetaLabel.leadingAnchor.constraint(equalTo: detailTitleLabel.leadingAnchor),
            detailMetaLabel.trailingAnchor.constraint(equalTo: detailCard.trailingAnchor, constant: -inset.right),
            detailMetaLabel.topAnchor.constraint(equalTo: detailTitleLabel.bottomAnchor,
                                                  constant: Spacing.xs),
            noteLabel.leadingAnchor.constraint(equalTo: detailTitleLabel.leadingAnchor),
            noteLabel.trailingAnchor.constraint(equalTo: detailCard.trailingAnchor, constant: -inset.right),
            noteLabel.topAnchor.constraint(equalTo: detailMetaLabel.bottomAnchor,
                                           constant: Spacing.xs),
            detailCodeBox.leadingAnchor.constraint(equalTo: detailCard.leadingAnchor, constant: inset.left),
            detailCodeBox.trailingAnchor.constraint(equalTo: detailCard.trailingAnchor, constant: -inset.right),
            detailCodeBox.topAnchor.constraint(equalTo: noteLabel.bottomAnchor, constant: Spacing.s),
            detailCodeBox.bottomAnchor.constraint(equalTo: deleteButton.topAnchor, constant: -Spacing.m),

            detailScroll.leadingAnchor.constraint(equalTo: detailCodeBox.leadingAnchor, constant: Spacing.m),
            detailScroll.trailingAnchor.constraint(equalTo: detailCodeBox.trailingAnchor, constant: -Spacing.m),
            detailScroll.topAnchor.constraint(equalTo: detailCodeBox.topAnchor, constant: Spacing.m),
            detailScroll.bottomAnchor.constraint(equalTo: detailCodeBox.bottomAnchor, constant: -Spacing.m),
            deleteButton.trailingAnchor.constraint(equalTo: detailCard.trailingAnchor, constant: -inset.right),
            deleteButton.bottomAnchor.constraint(equalTo: detailCard.bottomAnchor, constant: -inset.bottom)
        ])
    }

    // MARK: - 数据与动作

    @objc private func rescan() {
        do {
            skills = try coordinator.scan()
            if !coordinator.invalidSkills.isEmpty {
                invalidLabel.stringValue = L("skills.invalid.header") + " "
                    + coordinator.invalidSkills.keys.sorted().joined(separator: ", ")
                invalidLabel.isHidden = false
            } else {
                invalidLabel.isHidden = true
            }
            emptyLabel.isHidden = !skills.isEmpty
            tableView.reloadData()
            if let selectedID = selectedSkill?.id,
               let match = skills.first(where: { $0.id == selectedID }) {
                showDetail(match)
            } else {
                selectedSkill = nil
                showEmptyDetail()
            }
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    @objc private func importClicked() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = L("skills.import.panel_message")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let imported = try coordinator.importSkill(from: url)
            rescan()
            showStatus(String(format: L("skills.status.imported"), imported.name))
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    @objc private func deleteClicked() {
        guard let skill = selectedSkill, !skill.isBundled else { return }
        let alert = NSAlert()
        alert.messageText = L("skills.confirm.delete_title")
        alert.informativeText = String(format: L("skills.confirm.delete_message"), skill.name)
        alert.addButton(withTitle: L("skills.confirm.delete_confirm"))
        alert.addButton(withTitle: L("skills.confirm.delete_cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try coordinator.remove(skill)
            selectedSkill = nil
            rescan()
            showStatus(String(format: L("skills.status.deleted"), skill.name))
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    @objc private func rescanClicked() {
        rescan()
        showStatus(String(format: L("skills.status.rescanned"), skills.count))
    }

    @objc func toggleChanged(_ toggle: NSSwitch) {
        guard toggle.tag < skills.count else { return }
        let skill = skills[toggle.tag]
        do {
            try coordinator.setEnabled(toggle.state == .on, for: skill)
            rescan()
            if let refreshed = skills.first(where: { $0.id == skill.id }) {
                showDetail(refreshed)
            }
        } catch {
            showStatus(error.localizedDescription)
            rescan()
        }
    }

    // MARK: - 详情

    private func showEmptyDetail() {
        detailTitleLabel.stringValue = L("skills.detail.empty.title")
        detailMetaLabel.stringValue = ""
        noteLabel.isHidden = true
        detailTextView.string = L("skills.detail.empty.body")
        deleteButton.isHidden = true
    }

    func showDetail(_ skill: Skill) {
        selectedSkill = skill
        detailTitleLabel.stringValue = skill.name
        detailMetaLabel.stringValue = String(format: L("skills.dir.format"), skill.directoryURL.path)
        deleteButton.isHidden = skill.isBundled
        noteLabel.isHidden = skill.isBundled
        detailWorkItem?.cancel()
        if !skill.isEnabled {
            detailTextView.string = L("skills.detail.disabled.body")
            return
        }
        detailTextView.string = L("skills.detail.loading")
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            do {
                self.detailTextView.string = try self.coordinator.activate(skill.id)
            } catch {
                self.detailTextView.string = error.localizedDescription
            }
        }
        detailWorkItem = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    private func showStatus(_ text: String) {
        statusLabel.stringValue = text
        statusWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in self?.statusLabel.stringValue = "" }
        statusWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: workItem)
    }
}
