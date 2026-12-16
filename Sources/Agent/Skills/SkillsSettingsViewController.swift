import Cocoa

/// 技能设置页：左侧搜索/技能列表，右侧技能详情。
///
/// 内置技能来自 Bundle 只读资源，禁用删除；用户技能来自 Application Support，
/// 支持导入/删除。两者都经 SkillCoordinator 统一路由。
final class SkillsSettingsViewController: NSViewController {
    /// 左侧技能列表固定宽度，与设置中心 master–detail 基准一致。
    static let listWidth: CGFloat = SettingsMetrics.masterWidth

    private let coordinator: SkillCoordinator
    var skills: [Skill] = []
    private(set) var filteredSkills: [Skill] = []
    private var selectedSkill: Skill?
    private var selectedSkillKey: String?
    private var detailWorkItem: DispatchWorkItem?
    private var detailLoadToken = UUID()
    private var statusWorkItem: DispatchWorkItem?
    private var isUpdatingSelection = false
    private var lastSearchQuery = ""

    let headerActions = NSStackView()
    let importButton = NSButton(title: L("skills.import"), target: nil, action: nil)
    let rescanButton = NSButton(title: L("skills.rescan"), target: nil, action: nil)
    let statusLabel = NSTextField(labelWithString: "")
    let invalidLabel = NSTextField(wrappingLabelWithString: "")
    let tableView = NSTableView()
    let emptyLabel = NSTextField(wrappingLabelWithString: L("skills.list.empty"))

    private let workspaceView = DynamicColorView()
    private let masterView = DynamicColorView()
    private let detailView = DynamicColorView()
    private let masterToolsView = NSView()
    private let searchField = PBPreviewSearchField()
    private let listScroll = NSScrollView()

    private let detailHeaderView = NSView()
    private let detailIconView = SettingsGradientIcon(size: 35, cornerRadius: 9)
    private let detailTitleLabel = NSTextField(labelWithString: "")
    private let detailMetaLabel = NSTextField(wrappingLabelWithString: "")
    private let sourceBadge = SettingsBadge(text: "")
    private let detailToggle = NSSwitch()

    private let bodyView = NSView()
    private let detailScroll = NSScrollView()
    private let contentStack = NSStackView()
    private let noteBanner = DynamicColorView()
    private let noteLabel = NSTextField(wrappingLabelWithString: L("skills.detail.untrusted_note"))
    private let sourceValueLabel = NSTextField(wrappingLabelWithString: "")
    private let directoryValueLabel = NSTextField(wrappingLabelWithString: "")
    private let summaryValueLabel = NSTextField(wrappingLabelWithString: "")
    private let triggerValueLabel = NSTextField(wrappingLabelWithString: "")
    private let detailCodeBox = DynamicColorView()
    private let detailTextView = NSTextView()
    private let emptyStateView = SettingsEmptyStateView(
        icon: "sparkles",
        title: L("skills.detail.empty.title"),
        message: L("skills.detail.empty.body"))

    private let footerView = DynamicColorView()
    private let finderButton = NSButton(title: L("skills.finder"), target: nil, action: nil)
    private let copyPathButton = NSButton(title: L("skills.copy_path"), target: nil, action: nil)
    private let deleteButton = NSButton(title: L("skills.delete"), target: nil, action: nil)
    private let footerMessageStack = NSStackView()

    init(coordinator: SkillCoordinator = .shared) {
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        // flipped 根视图：settings 内容宿主是 flipped 文档视图，普通视图会上下镜像。
        view = FlippedPaneView(frame: NSRect(x: 0, y: 0, width: 698, height: 466))
        view.translatesAutoresizingMaskIntoConstraints = false
        view.identifier = NSUserInterfaceItemIdentifier("PreviewWorkspace")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        _ = rescan()
    }

    private func buildInterface() {
        buildHeaderActions()
        buildWorkspace()
        buildMasterTools()
        buildTable()
        buildDetailHeader()
        buildDetailBody()
        buildFooter()
        activateWorkspaceConstraints()
        showEmptyDetail(searchNoResults: false)
    }

    private func buildHeaderActions() {
        importButton.target = self
        importButton.action = #selector(importClicked)
        importButton.image = PBPreviewIcon.image("upload", size: 13)
        importButton.imagePosition = .imageLeading
        importButton.applyPrimaryStyle()
        importButton.translatesAutoresizingMaskIntoConstraints = false
        importButton.setAccessibilityIdentifier("pinbar.skills.import")

        rescanButton.target = self
        rescanButton.action = #selector(rescanClicked)
        rescanButton.image = PBPreviewIcon.image("refresh", size: 13)
        rescanButton.imagePosition = .imageLeading
        rescanButton.applySubtleStyle()
        rescanButton.translatesAutoresizingMaskIntoConstraints = false
        rescanButton.setAccessibilityIdentifier("pinbar.skills.rescan")

        headerActions.addArrangedSubview(rescanButton)
        headerActions.addArrangedSubview(importButton)
        headerActions.orientation = .horizontal
        headerActions.spacing = Spacing.s
        headerActions.translatesAutoresizingMaskIntoConstraints = false
    }

    private func buildWorkspace() {
        PBWorkspaceChrome.apply(to: workspaceView)



        workspaceView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.28).cgColor

        workspaceView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(workspaceView)

        PBWorkspaceChrome.applyMaster(to: masterView)
        masterView.translatesAutoresizingMaskIntoConstraints = false
        workspaceView.addSubview(masterView)

        PBWorkspaceChrome.applyDetail(to: detailView)
        detailView.translatesAutoresizingMaskIntoConstraints = false
        workspaceView.addSubview(detailView)

        // 宿主通常给页面固定 466；这里的 750 高度仅作独立预览时的兜底，
        // 避免离屏测试把页面上下拉伸时与宿主约束冲突。
        let preferredHeight = view.heightAnchor.constraint(equalToConstant: SettingsMetrics.workspaceHeight)
        preferredHeight.priority = .defaultHigh
        preferredHeight.isActive = true
    }

    private func buildMasterTools() {
        masterToolsView.translatesAutoresizingMaskIntoConstraints = false
        masterView.addSubview(masterToolsView)

        searchField.placeholderString = L("skills.search.placeholder")
        searchField.setAccessibilityLabel(searchField.placeholderString)
        searchField.setAccessibilityIdentifier("pinbar.skills.search")
        searchField.font = .systemFont(ofSize: Typography.caption)
        searchField.controlSize = .small
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.translatesAutoresizingMaskIntoConstraints = false
        masterToolsView.addSubview(searchField)

        let separator = makeSeparator()
        masterToolsView.addSubview(separator)

        NSLayoutConstraint.activate([
            masterToolsView.topAnchor.constraint(equalTo: masterView.topAnchor),
            masterToolsView.leadingAnchor.constraint(equalTo: masterView.leadingAnchor),
            masterToolsView.trailingAnchor.constraint(equalTo: masterView.trailingAnchor),
            masterToolsView.heightAnchor.constraint(equalToConstant: 51),

            searchField.topAnchor.constraint(equalTo: masterToolsView.topAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: masterToolsView.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: masterToolsView.trailingAnchor, constant: -10),
            searchField.heightAnchor.constraint(equalToConstant: 30),

            separator.leadingAnchor.constraint(equalTo: masterToolsView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: masterToolsView.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: masterToolsView.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    private func buildTable() {
        tableView.identifier = NSUserInterfaceItemIdentifier("SkillsTable")
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.headerView = nil
        tableView.rowHeight = 55
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.usesAutomaticRowHeights = false
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel(L("skills.title"))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("skill"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        listScroll.documentView = tableView
        listScroll.applyPreviewWorkspaceListChrome()




        listScroll.translatesAutoresizingMaskIntoConstraints = false
        masterView.addSubview(listScroll)

        emptyLabel.font = .systemFont(ofSize: Typography.micro)
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.isHidden = true
        masterView.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: masterToolsView.bottomAnchor, constant: 7),
            listScroll.leadingAnchor.constraint(equalTo: masterView.leadingAnchor, constant: 7),
            listScroll.trailingAnchor.constraint(equalTo: masterView.trailingAnchor, constant: -7),
            listScroll.bottomAnchor.constraint(equalTo: masterView.bottomAnchor, constant: -7),

            emptyLabel.centerXAnchor.constraint(equalTo: masterView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: listScroll.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: masterView.leadingAnchor, constant: 18),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: masterView.trailingAnchor, constant: -18)
        ])
    }

    private func buildDetailHeader() {
        detailHeaderView.translatesAutoresizingMaskIntoConstraints = false
        detailHeaderView.setContentHuggingPriority(.required, for: .vertical)
        detailHeaderView.setContentCompressionResistancePriority(.required, for: .vertical)
        detailHeaderView.setAccessibilityIdentifier("pinbar.skills.detail_header")
        detailView.addSubview(detailHeaderView)

        detailTitleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        detailTitleLabel.lineBreakMode = .byTruncatingTail
        detailTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailMetaLabel.font = .systemFont(ofSize: 10)
        detailMetaLabel.textColor = .secondaryLabelColor
        detailMetaLabel.lineBreakMode = .byTruncatingTail
        detailMetaLabel.maximumNumberOfLines = 1
        detailMetaLabel.cell?.wraps = false
        detailMetaLabel.cell?.lineBreakMode = .byTruncatingTail
        detailMetaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailMetaLabel.setAccessibilityIdentifier("pinbar.skills.summary")

        let titleStack = NSStackView(views: [detailTitleLabel, detailMetaLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 4
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        detailIconView.translatesAutoresizingMaskIntoConstraints = false
        sourceBadge.setContentHuggingPriority(.required, for: .horizontal)
        detailToggle.controlSize = .regular
        detailToggle.target = self
        detailToggle.action = #selector(toggleChanged(_:))
        detailToggle.translatesAutoresizingMaskIntoConstraints = false

        detailHeaderView.addSubview(detailIconView)
        detailHeaderView.addSubview(titleStack)
        detailHeaderView.addSubview(sourceBadge)
        detailHeaderView.addSubview(detailToggle)

        let separator = makeSeparator()
        detailHeaderView.addSubview(separator)

        NSLayoutConstraint.activate([
            detailHeaderView.topAnchor.constraint(equalTo: detailView.topAnchor),
            detailHeaderView.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            detailHeaderView.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),
            detailHeaderView.heightAnchor.constraint(equalToConstant: 66),

            detailIconView.leadingAnchor.constraint(equalTo: detailHeaderView.leadingAnchor, constant: 18),
            detailIconView.centerYAnchor.constraint(equalTo: detailHeaderView.centerYAnchor),

            titleStack.leadingAnchor.constraint(equalTo: detailIconView.trailingAnchor, constant: 11),
            titleStack.centerYAnchor.constraint(equalTo: detailHeaderView.centerYAnchor),
            titleStack.trailingAnchor.constraint(equalTo: sourceBadge.leadingAnchor, constant: -10),
            titleStack.topAnchor.constraint(greaterThanOrEqualTo: detailHeaderView.topAnchor, constant: 9),
            titleStack.bottomAnchor.constraint(lessThanOrEqualTo: detailHeaderView.bottomAnchor, constant: -9),
            titleStack.heightAnchor.constraint(lessThanOrEqualToConstant: 48),

            detailToggle.trailingAnchor.constraint(equalTo: detailHeaderView.trailingAnchor, constant: -18),
            detailToggle.centerYAnchor.constraint(equalTo: detailHeaderView.centerYAnchor),
            sourceBadge.trailingAnchor.constraint(equalTo: detailToggle.leadingAnchor, constant: -10),
            sourceBadge.centerYAnchor.constraint(equalTo: detailHeaderView.centerYAnchor),

            separator.leadingAnchor.constraint(equalTo: detailHeaderView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: detailHeaderView.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: detailHeaderView.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    private func buildDetailBody() {
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        bodyView.setContentHuggingPriority(.defaultLow, for: .vertical)
        bodyView.setAccessibilityIdentifier("pinbar.skills.detail_body")
        detailView.addSubview(bodyView)

        detailScroll.drawsBackground = false
        detailScroll.borderType = .noBorder
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        detailScroll.verticalScroller?.controlSize = .small
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        bodyView.addSubview(detailScroll)

        let document = FlippedPaneView()
        document.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.documentView = document

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 18
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(contentStack)

        let infoSection = makeInfoSection()
        let previewSection = makePreviewSection()

        noteBanner.dynamicBackgroundColor = ThemeManager.accent.withDynamicAlphaComponent(0.10)
        noteBanner.layer?.cornerRadius = 7
        noteBanner.layer?.cornerCurve = .continuous
        noteBanner.translatesAutoresizingMaskIntoConstraints = false

        let warningIcon = NSImageView()
        warningIcon.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil)
        warningIcon.contentTintColor = ThemeManager.accent
        warningIcon.translatesAutoresizingMaskIntoConstraints = false
        warningIcon.widthAnchor.constraint(equalToConstant: 13).isActive = true
        warningIcon.heightAnchor.constraint(equalToConstant: 13).isActive = true

        noteLabel.font = .systemFont(ofSize: Typography.micro)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteBanner.addSubview(warningIcon)
        noteBanner.addSubview(noteLabel)

        NSLayoutConstraint.activate([
            warningIcon.leadingAnchor.constraint(equalTo: noteBanner.leadingAnchor, constant: 10),
            warningIcon.topAnchor.constraint(equalTo: noteBanner.topAnchor, constant: 10),
            noteLabel.leadingAnchor.constraint(equalTo: warningIcon.trailingAnchor, constant: 8),
            noteLabel.trailingAnchor.constraint(equalTo: noteBanner.trailingAnchor, constant: -10),
            noteLabel.topAnchor.constraint(equalTo: noteBanner.topAnchor, constant: 9),
            noteLabel.bottomAnchor.constraint(equalTo: noteBanner.bottomAnchor, constant: -9)
        ])

        contentStack.addArrangedSubview(infoSection)
        contentStack.addArrangedSubview(noteBanner)
        contentStack.addArrangedSubview(previewSection)
        for section in [infoSection, noteBanner, previewSection] {
            section.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            detailScroll.topAnchor.constraint(equalTo: bodyView.topAnchor),
            detailScroll.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),

            document.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: detailScroll.widthAnchor),
            document.bottomAnchor.constraint(equalTo: contentStack.bottomAnchor, constant: 16),

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            contentStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 18),
            contentStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -18)
        ])

        let fillDocument = document.heightAnchor.constraint(
            greaterThanOrEqualTo: detailScroll.contentView.heightAnchor)
        fillDocument.priority = .defaultLow
        fillDocument.isActive = true

        emptyStateView.isHidden = true
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        bodyView.addSubview(emptyStateView)
        NSLayoutConstraint.activate([
            emptyStateView.centerXAnchor.constraint(equalTo: bodyView.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: bodyView.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: bodyView.leadingAnchor, constant: 24),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: bodyView.trailingAnchor, constant: -24)
        ])
    }

    private func makeInfoSection() -> NSStackView {
        let titleLabel = makeSectionTitle(L("skills.detail.info"))
        let sourceRow = makeInfoRow(key: L("skills.info.source"), valueLabel: sourceValueLabel)
        let directoryRow = makeInfoRow(key: L("skills.info.directory"), valueLabel: directoryValueLabel)
        let summaryRow = makeInfoRow(key: L("skills.info.summary"), valueLabel: summaryValueLabel,
                                     maximumLines: 0)
        let triggerRow = makeInfoRow(key: L("skills.info.trigger"), valueLabel: triggerValueLabel)

        let stack = NSStackView(views: [titleLabel, sourceRow, directoryRow, summaryRow, triggerRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        for row in [sourceRow, directoryRow, summaryRow, triggerRow] {
            row.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        }
        return stack
    }

    private func makeInfoRow(key: String, valueLabel: NSTextField, maximumLines: Int = 2) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let keyLabel = NSTextField(labelWithString: key)
        keyLabel.font = .systemFont(ofSize: Typography.micro)
        keyLabel.textColor = .secondaryLabelColor
        keyLabel.translatesAutoresizingMaskIntoConstraints = false
        keyLabel.setContentHuggingPriority(.required, for: .horizontal)

        valueLabel.font = .systemFont(ofSize: Typography.micro)
        valueLabel.textColor = .labelColor
        valueLabel.lineBreakMode = .byWordWrapping
        valueLabel.maximumNumberOfLines = maximumLines
        valueLabel.cell?.wraps = true
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if valueLabel === directoryValueLabel {
            valueLabel.setAccessibilityIdentifier("pinbar.skills.directory_value")
        }

        row.addSubview(keyLabel)
        row.addSubview(valueLabel)
        NSLayoutConstraint.activate([
            keyLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            keyLabel.topAnchor.constraint(equalTo: row.topAnchor),
            keyLabel.widthAnchor.constraint(equalToConstant: 88),

            valueLabel.leadingAnchor.constraint(equalTo: keyLabel.trailingAnchor, constant: 12),
            valueLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            valueLabel.topAnchor.constraint(equalTo: row.topAnchor),
            valueLabel.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            keyLabel.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor)
        ])
        return row
    }

    private func makePreviewSection() -> NSStackView {
        let titleLabel = makeSectionTitle(L("skills.preview.title"))

        detailCodeBox.dynamicBackgroundColor = NSColor.labelColor.withDynamicAlphaComponent(0.045)
        detailCodeBox.layer?.cornerRadius = 8
        detailCodeBox.layer?.cornerCurve = .continuous
        detailCodeBox.translatesAutoresizingMaskIntoConstraints = false

        let codeScroll = NSScrollView()
        codeScroll.hasVerticalScroller = true
        codeScroll.autohidesScrollers = true
        codeScroll.verticalScroller?.controlSize = .small
        codeScroll.borderType = .noBorder
        codeScroll.drawsBackground = false
        codeScroll.translatesAutoresizingMaskIntoConstraints = false

        detailTextView.isEditable = false
        detailTextView.isSelectable = true
        detailTextView.isRichText = false
        detailTextView.drawsBackground = false
        detailTextView.font = .monospacedSystemFont(ofSize: Typography.micro, weight: .regular)
        detailTextView.textColor = .labelColor
        detailTextView.autoresizingMask = [.width]
        detailTextView.minSize = .zero
        detailTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                        height: CGFloat.greatestFiniteMagnitude)
        detailTextView.isVerticallyResizable = true
        detailTextView.isHorizontallyResizable = false
        detailTextView.textContainer?.widthTracksTextView = true
        codeScroll.documentView = detailTextView
        detailCodeBox.addSubview(codeScroll)

        NSLayoutConstraint.activate([
            detailCodeBox.heightAnchor.constraint(equalToConstant: 210),
            codeScroll.leadingAnchor.constraint(equalTo: detailCodeBox.leadingAnchor, constant: 12),
            codeScroll.trailingAnchor.constraint(equalTo: detailCodeBox.trailingAnchor, constant: -12),
            codeScroll.topAnchor.constraint(equalTo: detailCodeBox.topAnchor, constant: 11),
            codeScroll.bottomAnchor.constraint(equalTo: detailCodeBox.bottomAnchor, constant: -11)
        ])

        let stack = NSStackView(views: [titleLabel, detailCodeBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        detailCodeBox.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        return stack
    }

    private func buildFooter() {
        footerView.dynamicBackgroundColor = PBPreviewAppearance.surfaceSubtle
        footerView.translatesAutoresizingMaskIntoConstraints = false
        detailView.addSubview(footerView)

        let separator = makeSeparator()
        footerView.addSubview(separator)

        finderButton.target = self
        finderButton.action = #selector(showInFinderClicked)
        finderButton.applySubtleStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        finderButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        finderButton.imagePosition = .imageLeading
        finderButton.translatesAutoresizingMaskIntoConstraints = false
        finderButton.setAccessibilityIdentifier("pinbar.skills.finder")

        copyPathButton.target = self
        copyPathButton.action = #selector(copyDiagnosticPath)
        copyPathButton.applySubtleStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        copyPathButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyPathButton.imagePosition = .imageLeading
        copyPathButton.translatesAutoresizingMaskIntoConstraints = false
        copyPathButton.setAccessibilityLabel(L("skills.copy_path.accessibility"))
        copyPathButton.setAccessibilityIdentifier("pinbar.skills.copy_path")

        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.applyDangerStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.setAccessibilityIdentifier("pinbar.skills.delete")

        statusLabel.font = .systemFont(ofSize: 9.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.isHidden = true

        invalidLabel.font = .systemFont(ofSize: 9.5)
        invalidLabel.textColor = .systemOrange
        invalidLabel.alignment = .right
        invalidLabel.lineBreakMode = .byTruncatingTail
        invalidLabel.maximumNumberOfLines = 1
        invalidLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        invalidLabel.isHidden = true

        footerMessageStack.orientation = .vertical
        footerMessageStack.alignment = .trailing
        footerMessageStack.spacing = 2
        footerMessageStack.translatesAutoresizingMaskIntoConstraints = false
        footerMessageStack.addArrangedSubview(statusLabel)
        footerMessageStack.addArrangedSubview(invalidLabel)

        footerView.addSubview(finderButton)
        footerView.addSubview(copyPathButton)
        footerView.addSubview(deleteButton)
        footerView.addSubview(footerMessageStack)

        NSLayoutConstraint.activate([
            footerView.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: detailView.bottomAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 52),

            separator.topAnchor.constraint(equalTo: footerView.topAnchor),
            separator.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            finderButton.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 18),
            finderButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            copyPathButton.leadingAnchor.constraint(equalTo: finderButton.trailingAnchor, constant: 8),
            copyPathButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            deleteButton.leadingAnchor.constraint(equalTo: copyPathButton.trailingAnchor, constant: 8),
            deleteButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            footerMessageStack.leadingAnchor.constraint(greaterThanOrEqualTo: deleteButton.trailingAnchor,
                                                        constant: 10),
            footerMessageStack.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -18),
            footerMessageStack.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: footerMessageStack.widthAnchor),
            invalidLabel.widthAnchor.constraint(lessThanOrEqualTo: footerMessageStack.widthAnchor)
        ])
    }

    private func activateWorkspaceConstraints() {
        NSLayoutConstraint.activate([
            workspaceView.topAnchor.constraint(equalTo: view.topAnchor),
            workspaceView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            workspaceView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            workspaceView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            masterView.topAnchor.constraint(equalTo: workspaceView.topAnchor),
            masterView.leadingAnchor.constraint(equalTo: workspaceView.leadingAnchor),
            masterView.widthAnchor.constraint(equalToConstant: Self.listWidth),
            masterView.bottomAnchor.constraint(equalTo: workspaceView.bottomAnchor),

            detailView.topAnchor.constraint(equalTo: workspaceView.topAnchor),
            detailView.leadingAnchor.constraint(equalTo: masterView.trailingAnchor, constant: 1),
            detailView.trailingAnchor.constraint(equalTo: workspaceView.trailingAnchor),
            detailView.bottomAnchor.constraint(equalTo: workspaceView.bottomAnchor),

            detailHeaderView.topAnchor.constraint(equalTo: detailView.topAnchor),
            detailHeaderView.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            detailHeaderView.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),

            bodyView.topAnchor.constraint(equalTo: detailHeaderView.bottomAnchor),
            bodyView.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            bodyView.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),
            bodyView.bottomAnchor.constraint(equalTo: footerView.topAnchor)
        ])
    }

    private func makeSeparator() -> DynamicColorView {
        PBWorkspaceChrome.makeSeparator()
    }

    private func makeSectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: Typography.micro, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    // MARK: - 数据与动作

    @discardableResult
    private func rescan(preferredSkill: Skill? = nil) -> Bool {
        do {
            skills = try coordinator.scan()
            if !coordinator.invalidSkills.isEmpty {
                let message = L("skills.invalid.header") + " "
                    + coordinator.invalidSkills.keys.sorted().joined(separator: ", ")
                invalidLabel.stringValue = message
                invalidLabel.toolTip = message
                invalidLabel.isHidden = false
            } else {
                invalidLabel.stringValue = ""
                invalidLabel.toolTip = nil
                invalidLabel.isHidden = true
            }
            reloadListAndSelection(preferredSkill: preferredSkill)
            return true
        } catch {
            showStatus(error.localizedDescription)
            return false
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
            if !filteredSkills.contains(where: { $0.settingsSelectionKey == imported.settingsSelectionKey }) {
                searchField.stringValue = ""
                lastSearchQuery = ""
            }
            _ = rescan(preferredSkill: imported)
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
            selectedSkillKey = nil
            _ = rescan()
            showStatus(String(format: L("skills.status.deleted"), skill.name))
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    @objc private func rescanClicked() {
        guard rescan() else { return }
        showStatus(String(format: L("skills.status.rescanned"), skills.count))
    }

    @objc func toggleChanged(_ toggle: NSSwitch) {
        guard let identifier = toggle.identifier?.rawValue,
              let skill = skills.first(where: { $0.settingsSelectionKey == identifier }) else {
            _ = rescan()
            return
        }

        do {
            try coordinator.setEnabled(toggle.state == .on, for: skill)
            _ = rescan()
        } catch {
            showStatus(error.localizedDescription)
            _ = rescan()
        }
    }

    @objc private func showInFinderClicked() {
        guard let skill = selectedSkill else { return }
        let skillDocument = skill.directoryURL.appendingPathComponent("SKILL.md")
        if FileManager.default.fileExists(atPath: skillDocument.path) {
            NSWorkspace.shared.activateFileViewerSelecting([skillDocument])
        } else {
            NSWorkspace.shared.open(skill.directoryURL)
        }
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        let query = sender.stringValue
        guard query != lastSearchQuery else { return }
        lastSearchQuery = query
        updateFilteredSkills()
        reloadListAndSelection(preferredSkill: nil)
    }

    // MARK: - 过滤与选择

    private func updateFilteredSkills() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            filteredSkills = skills
            return
        }
        filteredSkills = skills.filter { skill in
            skill.name.localizedCaseInsensitiveContains(query)
                || skill.description.localizedCaseInsensitiveContains(query)
        }
    }

    private func reloadListAndSelection(preferredSkill: Skill?) {
        updateFilteredSkills()

        let preferredKey = preferredSkill?.settingsSelectionKey ?? selectedSkillKey
        var target: Skill?
        if let preferredKey {
            target = filteredSkills.first(where: { $0.settingsSelectionKey == preferredKey })
        }
        if target == nil, let selectedSkillKey {
            target = filteredSkills.first(where: { $0.settingsSelectionKey == selectedSkillKey })
        }
        if target == nil {
            target = filteredSkills.first
        }

        isUpdatingSelection = true
        tableView.reloadData()
        if let target,
           let row = filteredSkills.firstIndex(where: { $0.settingsSelectionKey == target.settingsSelectionKey }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        isUpdatingSelection = false
        updateVisibleRowSelection()

        let hasRows = !filteredSkills.isEmpty
        tableView.isHidden = !hasRows
        emptyLabel.isHidden = hasRows
        if !hasRows {
            emptyLabel.stringValue = skills.isEmpty
                ? L("skills.list.empty")
                : L("skills.search.empty")
        }

        if let target {
            showDetail(target)
        } else {
            showEmptyDetail(searchNoResults: !skills.isEmpty)
        }
    }

    func handleTableSelectionChange() {
        guard !isUpdatingSelection else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < filteredSkills.count else {
            showEmptyDetail(searchNoResults: false)
            return
        }
        showDetail(filteredSkills[row])
    }

    func updateVisibleRowSelection() {
        let selectedRow = tableView.selectedRow
        for row in 0..<filteredSkills.count {
            (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SkillRowView)?
                .setRowSelected(row == selectedRow)
        }
    }

    // MARK: - 详情

    private func showEmptyDetail(searchNoResults: Bool) {
        selectedSkill = nil
        selectedSkillKey = nil
        cancelDetailLoad()

        detailTitleLabel.stringValue = L("skills.detail.empty.title")
        detailMetaLabel.stringValue = ""
        detailIconView.configure(title: "", key: "empty", symbol: "sparkles")
        sourceBadge.isHidden = true
        detailToggle.isHidden = true
        finderButton.isHidden = true
        copyPathButton.isHidden = true
        deleteButton.isHidden = true
        noteBanner.isHidden = true
        detailTextView.string = ""

        emptyStateView.setAndRender(
            icon: "sparkles",
            title: L("skills.detail.empty.title"),
            message: searchNoResults
                ? L("skills.detail.empty.search")
                : L("skills.detail.empty.body"))
        emptyStateView.isHidden = false
        detailScroll.isHidden = true
    }

    func showDetail(_ skill: Skill) {
        selectedSkill = skill
        selectedSkillKey = skill.settingsSelectionKey
        cancelDetailLoad()

        emptyStateView.isHidden = true
        detailScroll.isHidden = false
        sourceBadge.isHidden = false
        detailToggle.isHidden = false
        finderButton.isHidden = false
        copyPathButton.isHidden = false
        deleteButton.isHidden = skill.isBundled
        noteBanner.isHidden = skill.isBundled

        detailTitleLabel.stringValue = skill.name
        detailTitleLabel.toolTip = skill.name
        detailMetaLabel.stringValue = skill.description
        detailMetaLabel.toolTip = skill.description
        detailIconView.configure(title: skill.name, key: skill.id,
                                 symbol: Self.symbol(for: skill.name))

        sourceBadge.stringValue = skill.isBundled
            ? L("skills.source.bundled") : L("skills.source.user")
        sourceBadge.apply(tone: skill.isBundled ? .neutral : .accent)

        detailToggle.state = skill.isEnabled ? .on : .off
        detailToggle.identifier = NSUserInterfaceItemIdentifier(skill.settingsSelectionKey)
        detailToggle.setAccessibilityLabel(skill.name)

        sourceValueLabel.stringValue = skill.isBundled
            ? L("skills.info.source.bundled")
            : L("skills.info.source.user")
        let directory = Self.displayDirectory(skill.directoryURL, isBundled: skill.isBundled)
        directoryValueLabel.stringValue = directory
        directoryValueLabel.toolTip = L("skills.directory.tooltip")
        directoryValueLabel.setAccessibilityLabel(directory)
        summaryValueLabel.stringValue = skill.description.isEmpty
            ? L("skills.summary.empty") : skill.description
        summaryValueLabel.toolTip = summaryValueLabel.stringValue
        summaryValueLabel.setAccessibilityIdentifier("pinbar.skills.full_summary")
        triggerValueLabel.stringValue = L("skills.info.trigger.value")

        guard skill.isEnabled else {
            detailTextView.string = L("skills.detail.disabled.body")
            return
        }

        detailTextView.string = L("skills.detail.loading")
        let token = UUID()
        detailLoadToken = token
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            do {
                let body = try self.coordinator.activate(skill.id)
                guard self.detailLoadToken == token,
                      self.selectedSkillKey == skill.settingsSelectionKey else { return }
                self.detailTextView.string = body
                self.detailTextView.scrollToBeginningOfDocument(nil)
            } catch {
                guard self.detailLoadToken == token,
                      self.selectedSkillKey == skill.settingsSelectionKey else { return }
                self.detailTextView.string = error.localizedDescription
            }
        }
        detailWorkItem = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    private func cancelDetailLoad() {
        detailWorkItem?.cancel()
        detailWorkItem = nil
        detailLoadToken = UUID()
    }

    private func showStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.toolTip = text
        statusLabel.isHidden = text.isEmpty
        statusWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.statusLabel.stringValue = ""
            self?.statusLabel.toolTip = nil
            self?.statusLabel.isHidden = true
        }
        statusWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: workItem)
    }

    static func displayDirectory(_ url: URL, isBundled: Bool, homeDirectory: String = NSHomeDirectory()) -> String {
        if isBundled {
            return L("skills.directory.bundled")
        }
        let path = url.standardizedFileURL.path
        let home = URL(fileURLWithPath: homeDirectory).standardizedFileURL.path
        if path == home { return L("skills.directory.user_root") }
        if path.hasPrefix(home + "/") {
            return L("skills.directory.user_named", url.lastPathComponent)
        }
        return L("skills.directory.external")
    }

    @objc private func copyDiagnosticPath() {
        guard let selectedSkill else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selectedSkill.directoryURL.standardizedFileURL.path, forType: .string)
        showStatus(L("skills.path.copied"))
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

extension Skill {
    /// 列表选择与开关的稳定标识；同时区分可能重名的内置/用户来源。
    var settingsSelectionKey: String {
        (isBundled ? "bundled:" : "user:") + id
    }
}
