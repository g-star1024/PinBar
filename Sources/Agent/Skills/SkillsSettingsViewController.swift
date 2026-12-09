import AppKit

/// Skills 设置页：SkillManager 在设置窗口中的 UI 接入点。
///
/// - 列表展示 manager.scan() 结果（名称、描述、enabled 开关、目录名）；
///   invalidSkills 中的拒绝原因集中展示在底部；
/// - 导入按钮（NSOpenPanel 选择包含 SKILL.md 的目录，导入是复制管理）；
/// - 删除有确认弹窗；详情区只读展示 SKILL.md 正文（启用中的技能才可读取）；
/// - 线程约定：scan / import / remove / setEnabled / activate 都是文件 IO，
///   统一放到 `workQueue` 后台队列执行，UI 只在主线程刷新；
/// - 文案一律 LT("Skills", ...)。
final class SkillsSettingsViewController: NSViewController,
                                           NSTableViewDataSource,
                                           NSTableViewDelegate {

    /// 配置发生变化（导入/删除/启停）后通知宿主。
    var onConfigChanged: (() -> Void)?

    private let manager: SkillManager
    private let workQueue = DispatchQueue(label: "com.pinbar.settings.skills", qos: .userInitiated)

    private var skills: [Skill] = []
    private var invalidSkills: [String: SkillError] = [:]
    private var selectedSkillID: String?
    private var isUpdatingSelection = false
    private var isBusy = false

    // MARK: - 视图

    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let tableView = NSTableView()
    private let importButton = NSButton(title: "", target: nil, action: nil)
    private let deleteButton = NSButton(title: "", target: nil, action: nil)
    private let rescanButton = NSButton(title: "", target: nil, action: nil)
    private let listEmptyLabel = NSTextField(wrappingLabelWithString: "")

    private let detailTitleLabel = NSTextField(labelWithString: "")
    private let detailDirLabel = NSTextField(labelWithString: "")
    private let detailDescLabel = NSTextField(wrappingLabelWithString: "")
    private let detailNoteLabel = NSTextField(wrappingLabelWithString: "")
    private let detailScroll = NSScrollView()
    private let detailTextView = NSTextView(frame: .zero)

    private let invalidLabel = NSTextField(wrappingLabelWithString: "")

    // MARK: - 生命周期

    init(manager: SkillManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }

    convenience init() {
        self.init(manager: .shared)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 540))
        preferredContentSize = NSSize(width: 720, height: 540)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        refreshSkills(selecting: nil)
    }

    // MARK: - 界面构建

    private func buildInterface() {
        titleLabel.stringValue = LT("Skills", "skills.title")
        titleLabel.font = .boldSystemFont(ofSize: 20)

        subtitleLabel.stringValue = LT("Skills", "skills.subtitle")
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerStack = NSStackView(views: [titleLabel, subtitleLabel])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 4
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerStack)

        // 左侧：技能列表与操作
        let listPane = NSView()
        listPane.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(listPane)

        tableView.style = .inset
        tableView.headerView = nil
        tableView.rowHeight = 52
        tableView.allowsEmptySelection = true
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("skill"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let listScroll = NSScrollView()
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.documentView = tableView
        listPane.addSubview(listScroll)

        importButton.bezelStyle = .texturedRounded
        importButton.title = LT("Skills", "skills.import")
        importButton.target = self
        importButton.action = #selector(importClicked)
        importButton.translatesAutoresizingMaskIntoConstraints = false
        listPane.addSubview(importButton)

        deleteButton.bezelStyle = .texturedRounded
        deleteButton.title = LT("Skills", "skills.delete")
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        listPane.addSubview(deleteButton)

        rescanButton.bezelStyle = .texturedRounded
        rescanButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        rescanButton.imagePosition = .imageOnly
        rescanButton.toolTip = LT("Skills", "skills.rescan")
        rescanButton.target = self
        rescanButton.action = #selector(rescanClicked)
        rescanButton.translatesAutoresizingMaskIntoConstraints = false
        listPane.addSubview(rescanButton)

        listEmptyLabel.stringValue = LT("Skills", "skills.list.empty")
        listEmptyLabel.font = .systemFont(ofSize: 12)
        listEmptyLabel.textColor = .secondaryLabelColor
        listEmptyLabel.alignment = .center
        listEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        listPane.addSubview(listEmptyLabel)

        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: listPane.topAnchor),
            listScroll.leadingAnchor.constraint(equalTo: listPane.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: listPane.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: importButton.topAnchor, constant: -Spacing.s),
            importButton.leadingAnchor.constraint(equalTo: listPane.leadingAnchor),
            importButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
            deleteButton.leadingAnchor.constraint(equalTo: importButton.trailingAnchor, constant: Spacing.s),
            rescanButton.leadingAnchor.constraint(equalTo: deleteButton.trailingAnchor, constant: Spacing.s),
            rescanButton.trailingAnchor.constraint(equalTo: listPane.trailingAnchor),
            rescanButton.centerYAnchor.constraint(equalTo: importButton.centerYAnchor),
            rescanButton.widthAnchor.constraint(equalToConstant: 32),
            rescanButton.heightAnchor.constraint(equalToConstant: 24),
            deleteButton.centerYAnchor.constraint(equalTo: importButton.centerYAnchor),
            deleteButton.bottomAnchor.constraint(equalTo: listPane.bottomAnchor),
            listEmptyLabel.centerXAnchor.constraint(equalTo: listPane.centerXAnchor),
            listEmptyLabel.topAnchor.constraint(equalTo: listPane.topAnchor, constant: Spacing.xl),
            listEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: listPane.leadingAnchor, constant: Spacing.l),
            listEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: listPane.trailingAnchor, constant: -Spacing.l)
        ])

        // 右侧：详情
        let detailPane = NSView()
        detailPane.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detailPane)

        detailTitleLabel.font = .boldSystemFont(ofSize: 15)
        detailTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        detailPane.addSubview(detailTitleLabel)

        detailDirLabel.font = .systemFont(ofSize: 10)
        detailDirLabel.textColor = .tertiaryLabelColor
        detailDirLabel.lineBreakMode = .byTruncatingMiddle
        detailDirLabel.translatesAutoresizingMaskIntoConstraints = false
        detailPane.addSubview(detailDirLabel)

        detailDescLabel.font = .systemFont(ofSize: 12)
        detailDescLabel.textColor = .secondaryLabelColor
        detailDescLabel.translatesAutoresizingMaskIntoConstraints = false
        detailPane.addSubview(detailDescLabel)

        detailNoteLabel.font = .systemFont(ofSize: 11)
        detailNoteLabel.textColor = .tertiaryLabelColor
        detailNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        detailPane.addSubview(detailNoteLabel)

        detailTextView.isEditable = false
        detailTextView.isSelectable = true
        detailTextView.isRichText = false
        detailTextView.font = .systemFont(ofSize: 12)
        detailTextView.autoresizingMask = [.width]
        detailTextView.isVerticallyResizable = true
        detailTextView.isHorizontallyResizable = false
        detailTextView.textContainer?.widthTracksTextView = true
        detailTextView.string = LT("Skills", "skills.detail.empty.body")
        detailScroll.hasVerticalScroller = true
        detailScroll.borderType = .bezelBorder
        detailScroll.documentView = detailTextView
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        detailPane.addSubview(detailScroll)

        NSLayoutConstraint.activate([
            detailTitleLabel.topAnchor.constraint(equalTo: detailPane.topAnchor),
            detailTitleLabel.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor),
            detailTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: detailPane.trailingAnchor),

            detailDirLabel.topAnchor.constraint(equalTo: detailTitleLabel.bottomAnchor, constant: Spacing.xs),
            detailDirLabel.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor),
            detailDirLabel.trailingAnchor.constraint(equalTo: detailPane.trailingAnchor),

            detailDescLabel.topAnchor.constraint(equalTo: detailDirLabel.bottomAnchor, constant: Spacing.xs),
            detailDescLabel.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor),
            detailDescLabel.trailingAnchor.constraint(equalTo: detailPane.trailingAnchor),

            detailNoteLabel.topAnchor.constraint(equalTo: detailDescLabel.bottomAnchor, constant: Spacing.xs),
            detailNoteLabel.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor),
            detailNoteLabel.trailingAnchor.constraint(equalTo: detailPane.trailingAnchor),

            detailScroll.topAnchor.constraint(equalTo: detailNoteLabel.bottomAnchor, constant: Spacing.s),
            detailScroll.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: detailPane.trailingAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: detailPane.bottomAnchor)
        ])

        // 底部：未通过扫描的目录
        invalidLabel.font = .systemFont(ofSize: 11)
        invalidLabel.textColor = .systemOrange
        invalidLabel.isHidden = true
        invalidLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(invalidLabel)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.topAnchor, constant: Spacing.l),
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.l),
            headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.l),

            listPane.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: Spacing.l),
            listPane.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.l),
            listPane.bottomAnchor.constraint(equalTo: invalidLabel.topAnchor, constant: -Spacing.s),
            listPane.widthAnchor.constraint(equalToConstant: 250),

            detailPane.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: Spacing.l),
            detailPane.leadingAnchor.constraint(equalTo: listPane.trailingAnchor, constant: Spacing.l),
            detailPane.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.l),
            detailPane.bottomAnchor.constraint(equalTo: invalidLabel.topAnchor, constant: -Spacing.s),

            invalidLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.l),
            invalidLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.l),
            invalidLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Spacing.l)
        ])
    }

    // MARK: - 技能列表（NSTableViewDataSource / Delegate）

    func numberOfRows(in tableView: NSTableView) -> Int {
        skills.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < skills.count else { return nil }
        let skill = skills[row]

        let cell = NSTableCellView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = NSTextField(labelWithString: skill.name)
        nameLabel.font = .systemFont(ofSize: 13)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let descriptionLabel = NSTextField(labelWithString: skill.description)
        descriptionLabel.font = .systemFont(ofSize: 11)
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.lineBreakMode = .byTruncatingTail
        descriptionLabel.toolTip = skill.description
        descriptionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let directoryLabel = NSTextField(labelWithString: LT("Skills", "skills.dir.format", skill.id))
        directoryLabel.font = .systemFont(ofSize: 10)
        directoryLabel.textColor = .tertiaryLabelColor
        directoryLabel.lineBreakMode = .byTruncatingTail
        directoryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let toggle = NSSwitch()
        toggle.controlSize = .small
        toggle.state = skill.isEnabled ? .on : .off
        toggle.identifier = NSUserInterfaceItemIdentifier(skill.id)
        toggle.target = self
        toggle.action = #selector(enabledSwitchChanged(_:))
        toggle.setAccessibilityLabel(LT("Skills", "skills.enabled") + ": " + skill.name)
        toggle.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(nameLabel)
        stack.addArrangedSubview(descriptionLabel)
        stack.addArrangedSubview(directoryLabel)
        cell.addSubview(stack)
        cell.addSubview(toggle)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Spacing.xs),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -Spacing.s),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            toggle.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -Spacing.s),
            toggle.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingSelection else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < skills.count else {
            selectedSkillID = nil
            return
        }
        selectedSkillID = skills[row].id
        showDetail(for: skills[row])
        updateControls()
    }

    // MARK: - 数据加载

    /// 后台重新扫描，回主线程刷新列表与拒绝原因。
    private func refreshSkills(selecting: String?) {
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                let scanned = try self.manager.scan()
                let invalid = self.manager.invalidSkills
                DispatchQueue.main.async {
                    self.applyScanResult(scanned, invalid: invalid, selecting: selecting)
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error))
                }
            }
        }
    }

    private func applyScanResult(_ scanned: [Skill],
                                 invalid: [String: SkillError],
                                 selecting: String?) {
        skills = scanned
        invalidSkills = invalid

        isUpdatingSelection = true
        tableView.reloadData()
        if let id = selecting ?? selectedSkillID,
           let row = scanned.firstIndex(where: { $0.id == id }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            selectedSkillID = id
        } else {
            tableView.deselectAll(nil)
            selectedSkillID = nil
        }
        isUpdatingSelection = false

        listEmptyLabel.isHidden = !scanned.isEmpty
        updateInvalidLabel()
        if let id = selectedSkillID, let skill = scanned.first(where: { $0.id == id }) {
            showDetail(for: skill)
        } else {
            showDetailPlaceholder()
        }
        updateControls()
    }

    private func updateInvalidLabel() {
        guard !invalidSkills.isEmpty else {
            invalidLabel.isHidden = true
            invalidLabel.stringValue = ""
            return
        }
        var lines = [LT("Skills", "skills.invalid.header")]
        for (directory, error) in invalidSkills.sorted(by: { $0.key < $1.key }) {
            lines.append("• " + directory + " — " + (error.errorDescription ?? String(describing: error)))
        }
        invalidLabel.stringValue = lines.joined(separator: "\n")
        invalidLabel.isHidden = false
    }

    // MARK: - 详情展示

    private func showDetailPlaceholder() {
        detailTitleLabel.stringValue = LT("Skills", "skills.detail.empty.title")
        detailDirLabel.stringValue = ""
        detailDescLabel.stringValue = ""
        detailNoteLabel.stringValue = ""
        detailTextView.string = LT("Skills", "skills.detail.empty.body")
    }

    private func showDetail(for skill: Skill) {
        detailTitleLabel.stringValue = skill.name
        detailDirLabel.stringValue = LT("Skills", "skills.dir.format", skill.directoryURL.path)
        detailDescLabel.stringValue = skill.description
        detailTextView.string = ""

        guard skill.isEnabled else {
            detailNoteLabel.stringValue = LT("Skills", "skills.detail.disabled.body")
            detailTextView.string = ""
            return
        }
        detailNoteLabel.stringValue = LT("Skills", "skills.detail.loading")

        let skillID = skill.id
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                let body = try self.manager.activate(skillID)
                DispatchQueue.main.async {
                    // 选择可能在读取期间变化，避免串行。
                    guard self.selectedSkillID == skillID else { return }
                    self.detailTextView.string = body
                    self.detailNoteLabel.stringValue = LT("Skills", "skills.detail.untrusted_note")
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.selectedSkillID == skillID else { return }
                    self.detailNoteLabel.stringValue = self.localizedMessage(for: error)
                }
            }
        }
    }

    // MARK: - 动作

    @objc private func enabledSwitchChanged(_ sender: NSSwitch) {
        guard let id = sender.identifier?.rawValue,
              let skill = skills.first(where: { $0.id == id }) else { return }
        let enabled = sender.state == .on
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.manager.setEnabled(enabled, for: id)
                DispatchQueue.main.async {
                    self.onConfigChanged?()
                    self.refreshSkills(selecting: skill.id)
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error))
                    // 开关回滚到实际状态。
                    self.refreshSkills(selecting: skill.id)
                }
            }
            DispatchQueue.main.async {
                self.setBusy(false)
            }
        }
    }

    /// 导入：选择包含 SKILL.md 的目录（复制管理，导入后与源头目录无关）。
    @objc private func importClicked() {
        guard !isBusy, let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = LT("Skills", "skills.import.panel_message")
        panel.prompt = LT("Skills", "skills.import")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.setBusy(true)
            self.workQueue.async {
                do {
                    let skill = try self.manager.importSkill(from: url)
                    DispatchQueue.main.async {
                        self.setStatus(LT("Skills", "skills.status.imported", skill.name))
                        self.onConfigChanged?()
                        self.refreshSkills(selecting: skill.id)
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.setStatus(self.localizedMessage(for: error))
                        self.refreshSkills(selecting: nil)
                    }
                }
                DispatchQueue.main.async {
                    self.setBusy(false)
                }
            }
        }
    }

    @objc private func deleteClicked() {
        guard !isBusy, let id = selectedSkillID, let window = view.window else { return }
        guard let skill = skills.first(where: { $0.id == id }) else { return }

        let alert = NSAlert()
        alert.messageText = LT("Skills", "skills.confirm.delete_title")
        alert.informativeText = LT("Skills", "skills.confirm.delete_message", skill.name)
        alert.addButton(withTitle: LT("Skills", "skills.confirm.delete_confirm"))
        alert.addButton(withTitle: LT("Skills", "skills.confirm.delete_cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.performDelete(id: id, name: skill.name)
        }
    }

    private func performDelete(id: String, name: String) {
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.manager.remove(id: id)
                DispatchQueue.main.async {
                    self.selectedSkillID = nil
                    self.setStatus(LT("Skills", "skills.status.deleted", name))
                    self.onConfigChanged?()
                    self.refreshSkills(selecting: nil)
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error))
                }
            }
            DispatchQueue.main.async {
                self.setBusy(false)
            }
        }
    }

    @objc private func rescanClicked() {
        guard !isBusy else { return }
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                let scanned = try self.manager.scan()
                let invalid = self.manager.invalidSkills
                DispatchQueue.main.async {
                    self.applyScanResult(scanned, invalid: invalid, selecting: nil)
                    self.setStatus(LT("Skills", "skills.status.rescanned", scanned.count))
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error))
                }
            }
            DispatchQueue.main.async {
                self.setBusy(false)
            }
        }
    }

    // MARK: - 状态

    private func setBusy(_ busy: Bool) {
        isBusy = busy
        updateControls()
    }

    private func updateControls() {
        let hasSelection = selectedSkillID != nil
        importButton.isEnabled = !isBusy
        deleteButton.isEnabled = !isBusy && hasSelection
        rescanButton.isEnabled = !isBusy
    }

    private func setStatus(_ text: String) {
        detailNoteLabel.stringValue = text
    }

    /// 把任意错误转成可展示文本：SkillError 等 LocalizedError 用本地化描述，
    /// 其余用调试描述兜底（不回显技能文件内容）。
    private func localizedMessage(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
