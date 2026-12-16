import Cocoa

/// 用户脚本编辑器（对标 MenubarX EditScriptViewController）：
/// 左侧脚本列表（新建 / URL 安装 / 删除 / 全部更新），右侧名称/启用/注入时机/
/// 站点匹配/JS/CSS 编辑区，保存即写回 ScriptStore 并通知 WebView 重建。
final class ScriptEditorWindowController: NSWindowController, NSTextViewDelegate {

    static let shared = ScriptEditorWindowController()

    private let editorRootView = FlippedPaneView(frame: NSRect(x: 0, y: 0, width: 780, height: 560))
    private var listTable: NSTableView!
    private var searchField: NSSearchField!
    private var sidebarSummaryLabel: NSTextField!
    private var listEmptyLabel: NSTextField!
    private var visibleScripts: [UserScript] = []
    private var nameField: NSTextField!
    private var sourceField: NSTextField!
    private var sourcePopover: NSPopover!
    private var sourceButton: NSButton!
    private var metadataQuickButton: NSButton!
    private var runAtPopup: NSPopUpButton!
    private var matchField: NSTextField!
    private var jsText: NSTextView!
    private var cssText: NSTextView!
    private var statusLabel: NSTextField!
    private var enabledStatusLabel: NSTextField!
    private var enabledStatusDot: SettingsStatusDot!
    private var detailEnabledSwitch: NSSwitch!
    private var metadataButton: NSButton!
    private var saveButton: NSButton!
    private var deleteMenuItem: NSMenuItem?
    private var selectionLabel: NSTextField!
    private var codeLanguageLabel: NSTextField!
    private var emptyDetailLabel: NSTextField!
    private var codeTabs: SettingsSegmentedControl!
    private var jsScrollView: NSScrollView!
    private var cssScrollView: NSScrollView!
    private var gutterScrollView: NSScrollView!
    private var gutterText: NSTextView!
    private var renderedLineCount = 0
    private var selectedID: UUID?
    private var loadedDraft: Draft?
    private var isProgrammaticSelection = false
    private var isConfirmingDiscardChanges = false
    private var closeConfirmationGranted = false
    private var zipImportWindow: ScriptZipImportWindowController?
    private var metadataWindow: ScriptMetadataWindowController?
    private lazy var settingsHeaderActionsView: NSStackView = {
        let zip = NSButton(title: scriptLocalized("script.zip.button", fallback: "导入 ZIP"),
                           target: self, action: #selector(importZIP))
        zip.image = PBPreviewIcon.image("upload", size: 13)
        zip.imagePosition = .imageLeading
        zip.applySubtleStyle()
        let new = NSButton(title: scriptLocalized("script.new.full", fallback: "新建脚本"),
                           target: self, action: #selector(newScript))
        new.image = PBPreviewIcon.image("plus", size: 13)
        new.imagePosition = .imageLeading
        new.applyPrimaryStyle()
        let stack = NSStackView(views: [zip, new])
        stack.orientation = .horizontal
        stack.spacing = 7
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private struct Draft: Equatable {
        var name: String
        var sourceURL: String
        var matchPatterns: String
        var js: String
        var css: String
        var enabled: Bool
        var runAtStart: Bool

        init(script: UserScript) {
            name = script.name
            sourceURL = script.sourceURL ?? ""
            matchPatterns = script.matchPatterns.joined(separator: ", ")
            js = script.js
            css = script.css
            enabled = script.enabled
            runAtStart = script.runAtStart
        }
    }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = L("script.title")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildUI()
        reloadList(selecting: ScriptStore.shared.scripts.first?.id)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showEditor() {
        SettingsWindowController.shared.showScripts()
    }

    /// 设置中心复用同一份脚本管理界面与控制器。
    var settingsContentView: NSView {
        editorRootView
    }

    func prepareForSettingsDisplay(shouldReload: Bool) {
        guard shouldReload, listTable != nil else { return }
        if isDirty {
            refreshTableKeepingSelection()
        } else {
            reloadList(selectingIDs: selectedScriptIDs)
        }
    }

    func confirmBeforeSettingsClose() -> Bool {
        confirmDiscardChanges()
    }

    // MARK: - UI

    /// 页头统一操作区：由 SettingsWindowController 在 scripts 分栏挂载。
    /// 左列的 + 与更多菜单仍保留相同真实动作，宿主尚未接入时功能也不会消失。
    func makeSettingsHeaderActions() -> NSView {
        settingsHeaderActionsView
    }

    /// 兼容主线程按控制器获取页头操作区的接法。
    var headerActions: NSView { settingsHeaderActionsView }

    private func buildUI() {
        let root = editorRootView
        visibleScripts = ScriptStore.shared.scripts

        let workspace = DynamicColorView()
        PBWorkspaceChrome.apply(to: workspace)





        workspace.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(workspace)

        // MARK: 左列：搜索、新增、脚本列表
        let master = DynamicColorView()
        PBWorkspaceChrome.applyMaster(to: master)
        master.translatesAutoresizingMaskIntoConstraints = false
        workspace.addSubview(master)

        let tools = NSView()
        tools.translatesAutoresizingMaskIntoConstraints = false
        master.addSubview(tools)

        let search = PBPreviewSearchField()
        search.placeholderString = scriptLocalized("script.search.placeholder", fallback: "搜索脚本")
        search.font = Typography.caption()
        search.sendsSearchStringImmediately = true
        search.sendsWholeSearchString = false
        search.target = self
        search.action = #selector(searchScriptsChanged(_:))
        search.setAccessibilityLabel(search.placeholderString)
        search.translatesAutoresizingMaskIntoConstraints = false
        searchField = search
        tools.addSubview(search)

        let add = NSButton(title: "", target: self, action: #selector(newScript))
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: L("script.new"))
        add.imagePosition = .imageOnly
        add.contentTintColor = .white
        add.setAccessibilityLabel(L("script.new"))
        add.applyPrimaryStyle()
        add.translatesAutoresizingMaskIntoConstraints = false
        tools.addSubview(add)

        let summary = NSTextField(labelWithString: "")
        summary.font = .systemFont(ofSize: 9.5, weight: .medium)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.translatesAutoresizingMaskIntoConstraints = false
        summary.setAccessibilityIdentifier("pinbar.scripts.sidebar_summary")
        master.addSubview(summary)
        sidebarSummaryLabel = summary

        let listEmpty = NSTextField(wrappingLabelWithString: "")
        listEmpty.font = Typography.caption()
        listEmpty.textColor = .secondaryLabelColor
        listEmpty.alignment = .center
        listEmpty.maximumNumberOfLines = 0
        listEmpty.translatesAutoresizingMaskIntoConstraints = false
        listEmpty.setAccessibilityIdentifier("pinbar.scripts.list_empty")
        listEmpty.isHidden = true
        listEmptyLabel = listEmpty

        let table = NSTableView()
        table.headerView = nil
        table.rowHeight = 55
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.selectionHighlightStyle = .none
        table.style = .plain
        table.backgroundColor = .clear
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = true
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel(L("script.title"))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        listTable = table

        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.drawsBackground = false
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        master.addSubview(listScroll)
        master.addSubview(listEmpty, positioned: .above, relativeTo: listScroll)

        let listSeparator = DynamicColorView()
        listSeparator.dynamicBackgroundColor = PBPreviewAppearance.line
        listSeparator.translatesAutoresizingMaskIntoConstraints = false
        workspace.addSubview(listSeparator)

        // MARK: 右侧：详情头
        let editor = NSView()
        editor.translatesAutoresizingMaskIntoConstraints = false
        workspace.addSubview(editor)

        let detailHead = NSView()
        detailHead.translatesAutoresizingMaskIntoConstraints = false
        editor.addSubview(detailHead)

        nameField = NSTextField()
        nameField.placeholderString = L("script.name")
        nameField.font = Typography.emphasized(.semibold)
        nameField.isBordered = false
        nameField.drawsBackground = false
        nameField.focusRingType = .none
        nameField.lineBreakMode = .byTruncatingTail
        PBTextFieldCellGeometry.install(on: nameField)
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameField.translatesAutoresizingMaskIntoConstraints = false
        detailHead.addSubview(nameField)

        enabledStatusDot = SettingsStatusDot(state: .disabled)
        detailHead.addSubview(enabledStatusDot)
        enabledStatusLabel = NSTextField(labelWithString: "")
        enabledStatusLabel.font = Typography.mini()
        enabledStatusLabel.textColor = .secondaryLabelColor
        enabledStatusLabel.setContentHuggingPriority(.required, for: .horizontal)
        enabledStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        detailHead.addSubview(enabledStatusLabel)

        let enabledSwitch = NSSwitch()
        enabledSwitch.controlSize = .small
        enabledSwitch.target = self
        enabledSwitch.action = #selector(detailEnabledChanged(_:))
        enabledSwitch.translatesAutoresizingMaskIntoConstraints = false
        detailHead.addSubview(enabledSwitch)
        detailEnabledSwitch = enabledSwitch

        runAtPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        runAtPopup.addItems(withTitles: [L("script.runat.end"), L("script.runat.start")])
        runAtPopup.target = self
        runAtPopup.action = #selector(runAtChanged)
        runAtPopup.font = Typography.micro()
        PBWorkspaceChrome.applyFormControl(runAtPopup)
        runAtPopup.controlSize = .small
        runAtPopup.translatesAutoresizingMaskIntoConstraints = false
        detailHead.addSubview(runAtPopup)

        matchField = NSTextField()
        matchField.placeholderString = "*://*/*"
        matchField.font = Typography.micro()
        PBWorkspaceChrome.applyFormControl(matchField)
        matchField.controlSize = .small
        matchField.setAccessibilityLabel(L("script.match"))
        matchField.translatesAutoresizingMaskIntoConstraints = false
        detailHead.addSubview(matchField)

        let metadataQuick = NSButton(title: scriptLocalized("script.metadata.short", fallback: "元数据"),
                                     target: self, action: #selector(editMetadata))
        metadataQuick.isBordered = false
        metadataQuick.bezelStyle = .inline
        metadataQuick.font = Typography.micro(.medium)
        metadataQuick.contentTintColor = .secondaryLabelColor
        metadataQuick.translatesAutoresizingMaskIntoConstraints = false
        detailHead.addSubview(metadataQuick)
        metadataQuickButton = metadataQuick

        let headSeparator = DynamicColorView()
        headSeparator.dynamicBackgroundColor = PBPreviewAppearance.line
        headSeparator.translatesAutoresizingMaskIntoConstraints = false
        editor.addSubview(headSeparator)

        // 来源 URL 放在轻量 popover，不挤占预览中的名称/匹配规则行。
        sourceField = NSTextField()
        sourceField.placeholderString = L("script.source")
        sourceField.font = Typography.caption()
        PBTextFieldCellGeometry.install(on: sourceField)
        sourceField.translatesAutoresizingMaskIntoConstraints = false
        let sourceHost = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: 54))
        sourceHost.addSubview(sourceField)
        NSLayoutConstraint.activate([
            sourceField.leadingAnchor.constraint(equalTo: sourceHost.leadingAnchor, constant: 12),
            sourceField.trailingAnchor.constraint(equalTo: sourceHost.trailingAnchor, constant: -12),
            sourceField.centerYAnchor.constraint(equalTo: sourceHost.centerYAnchor),
            sourceField.heightAnchor.constraint(equalToConstant: 26)
        ])
        let sourceController = NSViewController()
        sourceController.view = sourceHost
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 330, height: 54)
        popover.contentViewController = sourceController
        sourcePopover = popover

        // MARK: 编辑 tab / 工具区（38pt）
        let tabBar = DynamicColorView()
        tabBar.dynamicBackgroundColor = PBPreviewAppearance.surfaceSubtle
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        editor.addSubview(tabBar)

        codeTabs = SettingsSegmentedControl(items: [L("script.js"), L("script.css")])
        codeTabs.onChange = { [weak self] index in
            self?.jsScrollView.isHidden = index != 0
            self?.cssScrollView.isHidden = index != 1
            self?.codeLanguageLabel.stringValue = index == 0
                ? scriptLocalized("script.code.javascript_encoding", fallback: "JavaScript · UTF-8")
                : scriptLocalized("script.code.css_encoding", fallback: "CSS · UTF-8")
            self?.refreshLineNumbers()
            if index == 0 { self?.jsText.window?.makeFirstResponder(self?.jsText) }
            else { self?.cssText.window?.makeFirstResponder(self?.cssText) }
        }
        tabBar.addSubview(codeTabs)

        let more = makeScriptIconButton(symbol: "ellipsis",
                                        label: scriptLocalized("script.more", fallback: "更多脚本操作"),
                                        action: #selector(showMoreMenu(_:)))
        tabBar.addSubview(more)
        let source = makeScriptIconButton(symbol: "link",
                                          label: L("script.source"),
                                          action: #selector(showSourcePopover(_:)))
        tabBar.addSubview(source)
        sourceButton = source

        let tabSeparator = DynamicColorView()
        tabSeparator.dynamicBackgroundColor = PBPreviewAppearance.line
        tabSeparator.translatesAutoresizingMaskIntoConstraints = false
        tabBar.addSubview(tabSeparator)

        // MARK: 深色代码区
        let codeBox = DynamicColorView()
        codeBox.dynamicBackgroundColor = NSColor(calibratedWhite: 0.075, alpha: 1)
        codeBox.translatesAutoresizingMaskIntoConstraints = false
        editor.addSubview(codeBox)

        let (jsScroll, jsView) = makeTextView()
        jsText = jsView
        jsScrollView = jsScroll
        let (cssScroll, cssView) = makeTextView()
        cssText = cssView
        cssScrollView = cssScroll
        cssScroll.isHidden = true
        for text in [jsText!, cssText!] {
            text.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
            text.textColor = NSColor(calibratedWhite: 0.82, alpha: 1)
            text.insertionPointColor = NSColor(calibratedWhite: 0.92, alpha: 1)
            text.drawsBackground = false
            text.delegate = self
            text.textContainerInset = NSSize(width: 15, height: 13)
            text.textContainer?.lineFragmentPadding = 0
        }

        let gutter = NSTextView()
        gutter.isEditable = false
        gutter.isSelectable = false
        gutter.isRichText = false
        gutter.drawsBackground = false
        gutter.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        gutter.textColor = NSColor(calibratedWhite: 0.34, alpha: 1)
        gutter.alignment = .right
        gutter.textContainerInset = NSSize(width: 9, height: 13)
        gutter.textContainer?.lineFragmentPadding = 0
        gutter.isVerticallyResizable = true
        gutter.isHorizontallyResizable = false
        gutter.autoresizingMask = [.width]
        gutter.textContainer?.widthTracksTextView = true
        gutterText = gutter
        let gutterScroll = NSScrollView()
        gutterScroll.documentView = gutter
        gutterScroll.hasVerticalScroller = false
        gutterScroll.hasHorizontalScroller = false
        gutterScroll.borderType = .noBorder
        gutterScroll.drawsBackground = false
        gutterScroll.translatesAutoresizingMaskIntoConstraints = false
        gutterScrollView = gutterScroll
        codeBox.addSubview(gutterScroll)

        let gutterSeparator = DynamicColorView()
        gutterSeparator.dynamicBackgroundColor = NSColor.white.withAlphaComponent(0.055)
        gutterSeparator.translatesAutoresizingMaskIntoConstraints = false
        codeBox.addSubview(gutterSeparator)
        codeBox.addSubview(jsScroll)
        codeBox.addSubview(cssScroll)

        jsScroll.contentView.postsBoundsChangedNotifications = true
        cssScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(codeClipDidScroll(_:)),
            name: NSView.boundsDidChangeNotification, object: nil)

        emptyDetailLabel = NSTextField(labelWithString: scriptLocalized(
            "script.detail.empty", fallback: "选择左侧脚本，或点击 + 新建脚本"))
        emptyDetailLabel.font = Typography.body()
        emptyDetailLabel.textColor = NSColor(calibratedWhite: 0.58, alpha: 1)
        emptyDetailLabel.alignment = .center
        emptyDetailLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyDetailLabel.isHidden = true
        codeBox.addSubview(emptyDetailLabel)

        // MARK: 43pt 底栏
        let footer = DynamicColorView()
        footer.dynamicBackgroundColor = PBPreviewAppearance.surfaceSubtle
        footer.translatesAutoresizingMaskIntoConstraints = false
        editor.addSubview(footer)

        let footerSeparator = DynamicColorView()
        footerSeparator.dynamicBackgroundColor = PBPreviewAppearance.line
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(footerSeparator)

        codeLanguageLabel = NSTextField(labelWithString: "JavaScript · UTF-8")
        codeLanguageLabel.font = Typography.micro()
        codeLanguageLabel.textColor = .tertiaryLabelColor
        codeLanguageLabel.setContentHuggingPriority(.required, for: .horizontal)
        codeLanguageLabel.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(codeLanguageLabel)

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = Typography.micro()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(statusLabel)

        selectionLabel = NSTextField(labelWithString: "")
        selectionLabel.font = Typography.micro()
        selectionLabel.textColor = .tertiaryLabelColor
        selectionLabel.lineBreakMode = .byTruncatingTail
        selectionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        selectionLabel.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(selectionLabel)

        let metadata = NSButton(title: scriptLocalized("script.metadata.button", fallback: "元数据与权限"),
                                target: self, action: #selector(editMetadata))
        metadata.applySubtleStyle(font: .systemFont(ofSize: Typography.micro, weight: .medium))
        metadataButton = metadata
        footer.addSubview(metadata)

        let save = NSButton(title: L("script.save") + " · ⌘S",
                            target: self, action: #selector(saveScript))
        save.applyPrimaryStyle(font: .systemFont(ofSize: Typography.micro, weight: .semibold))
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        saveButton = save
        footer.addSubview(save)

        NSLayoutConstraint.activate([
            workspace.topAnchor.constraint(equalTo: root.topAnchor),
            workspace.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            workspace.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            workspace.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            master.topAnchor.constraint(equalTo: workspace.topAnchor),
            master.leadingAnchor.constraint(equalTo: workspace.leadingAnchor),
            master.bottomAnchor.constraint(equalTo: workspace.bottomAnchor),
            master.widthAnchor.constraint(equalToConstant: SettingsMetrics.scriptMasterWidth),
            listSeparator.leadingAnchor.constraint(equalTo: master.trailingAnchor),
            listSeparator.topAnchor.constraint(equalTo: workspace.topAnchor),
            listSeparator.bottomAnchor.constraint(equalTo: workspace.bottomAnchor),
            listSeparator.widthAnchor.constraint(equalToConstant: 1),

            tools.topAnchor.constraint(equalTo: master.topAnchor),
            tools.leadingAnchor.constraint(equalTo: master.leadingAnchor),
            tools.trailingAnchor.constraint(equalTo: master.trailingAnchor),
            tools.heightAnchor.constraint(equalToConstant: 51),
            sidebarSummaryLabel.topAnchor.constraint(equalTo: tools.bottomAnchor),
            sidebarSummaryLabel.leadingAnchor.constraint(equalTo: master.leadingAnchor, constant: 14),
            sidebarSummaryLabel.trailingAnchor.constraint(equalTo: master.trailingAnchor, constant: -12),
            sidebarSummaryLabel.heightAnchor.constraint(equalToConstant: 20),
            listScroll.topAnchor.constraint(equalTo: sidebarSummaryLabel.bottomAnchor),
            listEmptyLabel.centerXAnchor.constraint(equalTo: listScroll.centerXAnchor),
            listEmptyLabel.centerYAnchor.constraint(equalTo: listScroll.centerYAnchor),
            listEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: master.leadingAnchor, constant: 22),
            listEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: master.trailingAnchor, constant: -22),
            search.leadingAnchor.constraint(equalTo: tools.leadingAnchor, constant: 10),
            search.centerYAnchor.constraint(equalTo: tools.centerYAnchor),
            search.heightAnchor.constraint(equalToConstant: 30),
            add.leadingAnchor.constraint(equalTo: search.trailingAnchor, constant: 7),
            add.trailingAnchor.constraint(equalTo: tools.trailingAnchor, constant: -10),
            add.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            add.widthAnchor.constraint(equalToConstant: 30),
            add.heightAnchor.constraint(equalToConstant: 30),
            listScroll.leadingAnchor.constraint(equalTo: master.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: master.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: master.bottomAnchor),

            editor.topAnchor.constraint(equalTo: workspace.topAnchor),
            editor.leadingAnchor.constraint(equalTo: listSeparator.trailingAnchor),
            editor.trailingAnchor.constraint(equalTo: workspace.trailingAnchor),
            editor.bottomAnchor.constraint(equalTo: workspace.bottomAnchor),

            detailHead.topAnchor.constraint(equalTo: editor.topAnchor),
            detailHead.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
            detailHead.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            detailHead.heightAnchor.constraint(equalToConstant: 66),
            nameField.topAnchor.constraint(equalTo: detailHead.topAnchor, constant: 9),
            nameField.leadingAnchor.constraint(equalTo: detailHead.leadingAnchor, constant: 15),
            nameField.trailingAnchor.constraint(equalTo: enabledStatusDot.leadingAnchor, constant: -10),
            nameField.heightAnchor.constraint(equalToConstant: 18),
            enabledStatusLabel.trailingAnchor.constraint(equalTo: enabledSwitch.leadingAnchor, constant: -7),
            enabledStatusLabel.centerYAnchor.constraint(equalTo: nameField.centerYAnchor),
            enabledStatusDot.trailingAnchor.constraint(equalTo: enabledStatusLabel.leadingAnchor, constant: -5),
            enabledStatusDot.centerYAnchor.constraint(equalTo: nameField.centerYAnchor),
            enabledSwitch.trailingAnchor.constraint(equalTo: detailHead.trailingAnchor, constant: -15),
            enabledSwitch.centerYAnchor.constraint(equalTo: nameField.centerYAnchor),

            runAtPopup.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: 9),
            runAtPopup.leadingAnchor.constraint(equalTo: detailHead.leadingAnchor, constant: 15),
            runAtPopup.widthAnchor.constraint(equalToConstant: 112),
            runAtPopup.heightAnchor.constraint(equalToConstant: 25),
            matchField.leadingAnchor.constraint(equalTo: runAtPopup.trailingAnchor, constant: 8),
            matchField.centerYAnchor.constraint(equalTo: runAtPopup.centerYAnchor),
            matchField.heightAnchor.constraint(equalToConstant: 25),
            matchField.trailingAnchor.constraint(equalTo: metadataQuickButton.leadingAnchor, constant: -8),
            metadataQuickButton.trailingAnchor.constraint(equalTo: detailHead.trailingAnchor, constant: -12),
            metadataQuickButton.centerYAnchor.constraint(equalTo: runAtPopup.centerYAnchor),
            metadataQuickButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            metadataQuickButton.heightAnchor.constraint(equalToConstant: 25),
            headSeparator.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
            headSeparator.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            headSeparator.topAnchor.constraint(equalTo: detailHead.bottomAnchor),
            headSeparator.heightAnchor.constraint(equalToConstant: 1),

            tabBar.topAnchor.constraint(equalTo: headSeparator.bottomAnchor),
            tabBar.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: 38),
            codeTabs.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor, constant: 14),
            codeTabs.centerYAnchor.constraint(equalTo: tabBar.centerYAnchor),
            more.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor, constant: -12),
            more.centerYAnchor.constraint(equalTo: tabBar.centerYAnchor),
            more.widthAnchor.constraint(equalToConstant: 24),
            more.heightAnchor.constraint(equalToConstant: 24),
            source.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -2),
            source.centerYAnchor.constraint(equalTo: tabBar.centerYAnchor),
            source.widthAnchor.constraint(equalToConstant: 24),
            source.heightAnchor.constraint(equalToConstant: 24),
            tabSeparator.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor),
            tabSeparator.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor),
            tabSeparator.bottomAnchor.constraint(equalTo: tabBar.bottomAnchor),
            tabSeparator.heightAnchor.constraint(equalToConstant: 1),

            codeBox.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            codeBox.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
            codeBox.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            codeBox.bottomAnchor.constraint(equalTo: footer.topAnchor),
            gutterScroll.topAnchor.constraint(equalTo: codeBox.topAnchor),
            gutterScroll.leadingAnchor.constraint(equalTo: codeBox.leadingAnchor),
            gutterScroll.bottomAnchor.constraint(equalTo: codeBox.bottomAnchor),
            gutterScroll.widthAnchor.constraint(equalToConstant: 42),
            gutterSeparator.leadingAnchor.constraint(equalTo: gutterScroll.trailingAnchor),
            gutterSeparator.topAnchor.constraint(equalTo: codeBox.topAnchor),
            gutterSeparator.bottomAnchor.constraint(equalTo: codeBox.bottomAnchor),
            gutterSeparator.widthAnchor.constraint(equalToConstant: 1),
            jsScroll.topAnchor.constraint(equalTo: codeBox.topAnchor),
            jsScroll.leadingAnchor.constraint(equalTo: gutterSeparator.trailingAnchor),
            jsScroll.trailingAnchor.constraint(equalTo: codeBox.trailingAnchor),
            jsScroll.bottomAnchor.constraint(equalTo: codeBox.bottomAnchor),
            cssScroll.topAnchor.constraint(equalTo: jsScroll.topAnchor),
            cssScroll.leadingAnchor.constraint(equalTo: jsScroll.leadingAnchor),
            cssScroll.trailingAnchor.constraint(equalTo: jsScroll.trailingAnchor),
            cssScroll.bottomAnchor.constraint(equalTo: jsScroll.bottomAnchor),
            emptyDetailLabel.centerXAnchor.constraint(equalTo: codeBox.centerXAnchor),
            emptyDetailLabel.centerYAnchor.constraint(equalTo: codeBox.centerYAnchor),
            emptyDetailLabel.leadingAnchor.constraint(greaterThanOrEqualTo: codeBox.leadingAnchor, constant: 54),
            emptyDetailLabel.trailingAnchor.constraint(lessThanOrEqualTo: codeBox.trailingAnchor, constant: -16),

            footer.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: editor.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 43),
            footerSeparator.topAnchor.constraint(equalTo: footer.topAnchor),
            footerSeparator.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            footerSeparator.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            footerSeparator.heightAnchor.constraint(equalToConstant: 1),
            codeLanguageLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 14),
            codeLanguageLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: codeLanguageLabel.trailingAnchor, constant: 10),
            statusLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: selectionLabel.leadingAnchor, constant: -8),
            save.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -14),
            save.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            metadata.trailingAnchor.constraint(equalTo: save.leadingAnchor, constant: -8),
            metadata.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            selectionLabel.trailingAnchor.constraint(equalTo: metadata.leadingAnchor, constant: -10),
            selectionLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])

        loadSelection()
    }

    private func makeScriptIconButton(symbol: String, label: String, action: Selector) -> NSButton {
        let button = NSButton(title: "", target: self, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.bezelStyle = .inline
        button.contentTintColor = .tertiaryLabelColor
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    @objc private func showSourcePopover(_ sender: NSButton) {
        sourcePopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        sourceField.window?.makeFirstResponder(sourceField)
    }

    @objc private func showMoreMenu(_ sender: NSButton) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
            return item
        }
        _ = add(L("script.install"), #selector(installFromURL))
        _ = add(scriptLocalized("script.zip.button", fallback: "导入 ZIP"), #selector(importZIP))
        _ = add(L("script.update_all"), #selector(updateAll))
        menu.addItem(.separator())
        deleteMenuItem = add(L("script.delete_selected"), #selector(deleteScript),
                             enabled: !selectedScriptIDs.isEmpty)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func makeTextView() -> (NSScrollView, NSTextView) {
        let view = NSTextView()
        view.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        view.isRichText = false
        view.allowsUndo = true
        view.autoresizingMask = [.width]
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        return (scroll, view)
    }

    // MARK: - 数据

    private var selectedScriptIDs: Set<UUID> {
        guard listTable != nil else { return [] }
        var ids = Set<UUID>()
        for row in listTable.selectedRowIndexes where row >= 0 && row < visibleScripts.count {
            ids.insert(visibleScripts[row].id)
        }
        return ids
    }

    @objc private func searchScriptsChanged(_ sender: NSSearchField) {
        let query = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = selectedScriptIDs
        refreshVisibleScripts()
        let previousDetailID = selectedID
        isProgrammaticSelection = true
        listTable.reloadData()
        restoreSelection(selected, preservesDetailWhenEmpty: true)
        if let previousDetailID {
            // 过滤可能暂时隐藏当前行；不要因此清空尚未保存的详情草稿。
            selectedID = previousDetailID
        } else if selectedID != nil {
            loadSelection()
        }
        DispatchQueue.main.async { [weak self] in
            self?.isProgrammaticSelection = false
        }
    }

    @discardableResult
    private func reloadList(selecting id: UUID?) -> Bool {
        reloadList(selectingIDs: id.map { [$0] } ?? [])
    }

    @discardableResult
    private func reloadList(selectingIDs ids: Set<UUID>, confirmsDiscardChanges: Bool = true) -> Bool {
        if confirmsDiscardChanges {
            guard confirmDiscardChanges() else {
                refreshTableKeepingSelection()
                return false
            }
        }
        refreshVisibleScripts()
        isProgrammaticSelection = true
        listTable.reloadData()
        restoreSelection(ids)
        loadSelection()
        DispatchQueue.main.async { [weak self] in
            self?.isProgrammaticSelection = false
        }
        return true
    }

    private func refreshTableKeepingSelection() {
        let ids = selectedScriptIDs
        refreshVisibleScripts()
        isProgrammaticSelection = true
        listTable.reloadData()
        restoreSelection(ids, preservesDetailWhenEmpty: true)
        DispatchQueue.main.async { [weak self] in
            self?.isProgrammaticSelection = false
        }
    }

    private func refreshVisibleScripts() {
        let query = searchField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if query.isEmpty {
            visibleScripts = ScriptStore.shared.scripts
        } else {
            visibleScripts = ScriptStore.shared.scripts.filter { script in
                let haystack = [script.name, script.sourceURL ?? "", script.version ?? "",
                                script.matchPatterns.joined(separator: " ")]
                    .joined(separator: "\n")
                return haystack.localizedCaseInsensitiveContains(query)
            }
        }
        updateSidebarState(query: query)
    }

    private func updateSidebarState(query: String? = nil) {
        let query = query ?? searchField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let allScripts = ScriptStore.shared.scripts
        sidebarSummaryLabel.stringValue = Self.sidebarSummary(
            all: allScripts, visible: visibleScripts, query: query)
        sidebarSummaryLabel.toolTip = sidebarSummaryLabel.stringValue
        listEmptyLabel.isHidden = !visibleScripts.isEmpty
        guard visibleScripts.isEmpty else { return }
        if let loadError = ScriptStore.shared.lastLoadError {
            listEmptyLabel.stringValue = L("script.load.error")
            listEmptyLabel.toolTip = loadError
        } else if !query.isEmpty {
            listEmptyLabel.stringValue = L("script.search.empty")
            listEmptyLabel.toolTip = nil
        } else {
            listEmptyLabel.stringValue = L("script.list.empty.detail")
            listEmptyLabel.toolTip = nil
        }
    }

    static func sidebarSummary(all: [UserScript], visible: [UserScript], query: String) -> String {
        let enabled = all.filter(\.enabled).count
        if !query.isEmpty {
            return L("script.sidebar.filtered_count", visible.count, all.count, enabled)
        }
        return L("script.sidebar.enabled_count", enabled, all.count)
    }

    private func restoreSelection(_ ids: Set<UUID>, preservesDetailWhenEmpty: Bool = false) {
        var indexes = IndexSet()
        for (index, script) in visibleScripts.enumerated() where ids.contains(script.id) {
            indexes.insert(index)
        }
        if indexes.isEmpty {
            listTable.deselectAll(nil)
        } else {
            listTable.selectRowIndexes(indexes, byExtendingSelection: false)
        }
        if indexes.count == 1, let row = indexes.first {
            selectedID = visibleScripts[row].id
        } else if !(preservesDetailWhenEmpty && indexes.isEmpty) {
            selectedID = nil
        }
        updateSelectionState()
    }

    private func updateSelectionState() {
        let count = selectedScriptIDs.count
        deleteMenuItem?.isEnabled = count > 0
        selectionLabel.stringValue = count > 1 ? L("script.selected_count", count) : ""
    }

    private func updateVisibleRowSelection() {
        for row in 0..<visibleScripts.count {
            (listTable.view(atColumn: 0, row: row, makeIfNecessary: false) as? ScriptRowView)?
                .setRowSelected(listTable.selectedRowIndexes.contains(row))
        }
    }

    private func loadSelection() {
        defer { updateSelectionState() }
        guard let id = selectedID,
              let script = ScriptStore.shared.scripts.first(where: { $0.id == id }) else {
            nameField.stringValue = ""
            sourceField.stringValue = ""
            matchField.stringValue = ""
            jsText.string = ""
            cssText.string = ""
            runAtPopup.selectItem(at: 0)
            loadedDraft = nil
            setFieldsEnabled(false)
            if ScriptStore.shared.lastLoadError != nil {
                emptyDetailLabel.stringValue = L("script.load.error.detail")
                emptyDetailLabel.toolTip = ScriptStore.shared.lastLoadError
            } else if visibleScripts.isEmpty,
                      !(searchField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                emptyDetailLabel.stringValue = L("script.search.empty.detail")
                emptyDetailLabel.toolTip = nil
            } else {
                emptyDetailLabel.stringValue = L("script.detail.empty")
                emptyDetailLabel.toolTip = nil
            }
            updateEnabledState(nil)
            refreshLineNumbers(force: true)
            return
        }
        setFieldsEnabled(true)
        emptyDetailLabel.stringValue = L("script.detail.empty")
        emptyDetailLabel.toolTip = nil
        nameField.stringValue = script.name
        sourceField.stringValue = script.sourceURL ?? ""
        matchField.stringValue = script.matchPatterns.joined(separator: ", ")
        jsText.string = script.js
        cssText.string = script.css
        runAtPopup.selectItem(at: script.runAtStart ? 1 : 0)
        loadedDraft = Draft(script: script)
        updateEnabledState(script)
        refreshLineNumbers(force: true)
    }

    private func updateEnabledState(_ script: UserScript?) {
        let enabled = script?.enabled ?? false
        detailEnabledSwitch.state = enabled ? .on : .off
        enabledStatusLabel.stringValue = script == nil
            ? ""
            : (enabled
               ? scriptLocalized("script.status.enabled", fallback: "已启用")
               : scriptLocalized("script.status.disabled", fallback: "已停用"))
        enabledStatusDot.update(state: script == nil ? .disabled : (enabled ? .connected : .disabled))
    }

    private func setFieldsEnabled(_ on: Bool) {
        [nameField, sourceField, matchField, runAtPopup, sourceButton,
         metadataQuickButton, detailEnabledSwitch].forEach { $0.isEnabled = on }
        codeTabs.isEnabled = on
        metadataButton.isEnabled = on
        saveButton.isEnabled = on
        jsText.isEditable = on
        cssText.isEditable = on
        emptyDetailLabel.isHidden = on
        gutterScrollView.isHidden = !on
    }

    private func refreshLineNumbers(force: Bool = false) {
        guard let gutterText, let jsText, let cssText else { return }
        let text = codeTabs.selectedIndex == 0 ? jsText.string : cssText.string
        let lines = text.isEmpty ? 1 : text.components(separatedBy: "\n").count
        guard force || lines != renderedLineCount else { return }
        renderedLineCount = lines
        gutterText.string = (1...max(lines, 1)).map(String.init).joined(separator: "\n")
    }

    @objc private func codeClipDidScroll(_ notification: Notification) {
        guard let clip = notification.object as? NSClipView else { return }
        let activeScroll = codeTabs.selectedIndex == 0 ? jsScrollView : cssScrollView
        guard clip === activeScroll?.contentView else { return }
        let origin = NSPoint(x: 0, y: clip.bounds.origin.y)
        gutterScrollView.contentView.scroll(to: origin)
        gutterScrollView.reflectScrolledClipView(gutterScrollView.contentView)
    }

    private func currentFieldsDraft() -> Draft? {
        guard let loadedDraft else { return nil }
        var current = loadedDraft
        current.name = nameField.stringValue
        current.sourceURL = sourceField.stringValue
        current.matchPatterns = matchField.stringValue
        current.js = jsText.string
        current.css = cssText.string
        if let selectedID,
           let script = ScriptStore.shared.scripts.first(where: { $0.id == selectedID }) {
            current.enabled = script.enabled
        }
        current.runAtStart = runAtPopup.indexOfSelectedItem == 1
        return current
    }

    private var isDirty: Bool {
        guard let loadedDraft, let selectedID,
              ScriptStore.shared.scripts.contains(where: { $0.id == selectedID }),
              let current = currentFieldsDraft() else { return false }
        return current != loadedDraft
    }

    /// 返回 false 表示用户取消导航或操作。
    @discardableResult
    private func confirmDiscardChanges() -> Bool {
        guard isDirty else { return true }
        guard !isConfirmingDiscardChanges else { return false }
        isConfirmingDiscardChanges = true
        defer { isConfirmingDiscardChanges = false }

        let alert = NSAlert()
        alert.messageText = scriptLocalized("script.unsaved.title", fallback: "当前脚本有未保存的修改")
        alert.informativeText = scriptLocalized("script.unsaved.message", fallback: "是否先保存修改，再继续切换或导入？")
        alert.addButton(withTitle: scriptLocalized("script.unsaved.save", fallback: "保存并继续"))
        alert.addButton(withTitle: scriptLocalized("script.unsaved.discard", fallback: "不保存"))
        alert.addButton(withTitle: scriptLocalized("script.unsaved.cancel", fallback: "取消"))
        let response: NSApplication.ModalResponse
        if let hostWindow = editorRootView.window, hostWindow.isVisible {
            alert.beginSheetModal(for: hostWindow) { modalResponse in
                NSApp.stopModal(withCode: modalResponse)
            }
            response = NSApp.runModal(for: hostWindow)
        } else {
            response = alert.runModal()
        }
        switch response {
        case .alertFirstButtonReturn:
            guard persistCurrentScript() != nil else { return false }
            statusLabel.stringValue = L("script.saved")
            return true
        case .alertSecondButtonReturn:
            // 立即恢复持久化内容，避免后续操作取消后，界面残留却被误判为干净。
            loadSelection()
            return true
        default:
            return false
        }
    }

    @objc private func newScript() {
        guard confirmDiscardChanges() else { return }
        searchField.stringValue = ""
        let script = UserScript(name: scriptLocalized("script.new.defaultName", fallback: "新脚本"))
        ScriptStore.shared.upsert(script)
        reloadList(selecting: script.id)
    }

    @objc private func installFromURL() {
        guard confirmDiscardChanges() else { return }
        let alert = NSAlert()
        alert.messageText = L("script.install")
        alert.informativeText = L("script.url.placeholder")
        alert.addButton(withTitle: L("script.install"))
        alert.addButton(withTitle: scriptLocalized("script.cancel", fallback: "取消"))
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        input.placeholderString = L("script.url.placeholder")
        PBTextFieldCellGeometry.install(on: input)
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let urlString = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlString.isEmpty else { return }

        statusLabel.stringValue = L("script.installing")
        ScriptStore.shared.install(from: urlString) { [weak self] script, error in
            guard let self else { return }
            if let script {
                self.statusLabel.stringValue = L("script.installed_ok")
                self.searchField.stringValue = ""
                self.reloadList(selecting: script.id)
                if let warning = error {
                    let warningAlert = NSAlert()
                    warningAlert.messageText = scriptLocalized(
                        "script.install.warningsTitle", fallback: "脚本已保存，但部分依赖下载失败")
                    warningAlert.informativeText = warning
                    warningAlert.addButton(withTitle: scriptLocalized("script.ok", fallback: "好"))
                    warningAlert.runModal()
                }
            } else {
                self.statusLabel.stringValue = error ?? "error"
            }
        }
    }

    private func confirmedSelectedIDs() -> Set<UUID>? {
        guard confirmDiscardChanges() else { return nil }
        let ids = selectedScriptIDs
        return ids.isEmpty ? nil : ids
    }

    /// 行内开关即时启停，不影响当前文本编辑草稿，也不触发切换确认。
    @objc private func scriptSwitchChanged(_ sender: NSSwitch) {
        guard visibleScripts.indices.contains(sender.tag) else { return }
        setScriptEnabled(sender.state == .on, ids: [visibleScripts[sender.tag].id])
    }

    @objc private func detailEnabledChanged(_ sender: NSSwitch) {
        guard let id = selectedID else { return }
        setScriptEnabled(sender.state == .on, ids: [id])
    }

    private func setScriptEnabled(_ enabled: Bool, ids: Set<UUID>) {
        ScriptStore.shared.setEnabled(enabled, for: ids)
        if let id = selectedID, ids.contains(id) {
            loadedDraft?.enabled = enabled
            updateEnabledState(ScriptStore.shared.scripts.first(where: { $0.id == id }))
        }
        refreshTableKeepingSelection()
        statusLabel.stringValue = enabled
            ? L("script.enabled_count", ids.count)
            : L("script.disabled_count", ids.count)
    }

    func textDidChange(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView,
              textView === jsText || textView === cssText else { return }
        refreshLineNumbers()
    }

    @objc private func deleteScript() {
        guard let ids = confirmedSelectedIDs() else { return }
        let count = ids.count
        if count > 1 {
            let alert = NSAlert()
            alert.messageText = L("script.delete_selected.confirm_title", count)
            alert.informativeText = L("script.delete_selected.confirm_message")
            alert.addButton(withTitle: L("script.delete_selected.confirm"))
            alert.addButton(withTitle: L("script.unsaved.cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        ScriptStore.shared.remove(ids)
        reloadList(selectingIDs: [], confirmsDiscardChanges: false)
        statusLabel.stringValue = count == 1
            ? L("script.deleted")
            : L("script.deleted_count", count)
    }

    @objc private func updateAll() {
        guard confirmDiscardChanges() else { return }
        let selectedIDs = selectedScriptIDs
        statusLabel.stringValue = L("script.updating")
        ScriptStore.shared.updateAllDetailed { [weak self] count, failed, warnings in
            if failed > 0 {
                self?.statusLabel.stringValue = L("script.update_partial")
                    .replacingOccurrences(of: "%d", with: "\(count)")
                    .replacingOccurrences(of: "%f", with: "\(failed)")
            } else if count > 0 {
                self?.statusLabel.stringValue = L("script.updated_ok").replacingOccurrences(
                    of: "%d", with: "\(count)")
            } else {
                self?.statusLabel.stringValue = L("script.no_updates")
            }
            self?.reloadList(selectingIDs: selectedIDs)
            guard !warnings.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = scriptLocalized("script.update.warningsTitle", fallback: "部分依赖未能更新")
            alert.informativeText = warnings.joined(separator: "\n")
            alert.addButton(withTitle: scriptLocalized("script.ok", fallback: "好"))
            alert.runModal()
        }
    }

    @objc private func runAtChanged() {
        statusLabel.stringValue = ""
    }

    @objc private func saveScript() {
        guard persistCurrentScript() != nil else { return }
        statusLabel.stringValue = L("script.saved")
    }

    @discardableResult
    private func persistCurrentScript() -> UserScript? {
        guard let id = selectedID,
              let index = ScriptStore.shared.scripts.firstIndex(where: { $0.id == id }) else { return nil }
        var script = ScriptStore.shared.scripts[index]
        script.name = nameField.stringValue.isEmpty ? "Script" : nameField.stringValue
        nameField.stringValue = script.name
        script.sourceURL = sourceField.stringValue.isEmpty ? nil : sourceField.stringValue
        // 启停由列表行内开关即时持久化；保存文本时沿用最新状态。
        script.enabled = ScriptStore.shared.scripts[index].enabled
        script.runAtStart = runAtPopup.indexOfSelectedItem == 1
        let separators = CharacterSet(charactersIn: ",\n")
        script.matchPatterns = matchField.stringValue
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        script.js = jsText.string
        script.css = cssText.string
        ScriptStore.shared.upsert(script)
        loadedDraft = Draft(script: script)
        if let visibleIndex = visibleScripts.firstIndex(where: { $0.id == script.id }) {
            visibleScripts[visibleIndex] = script
        }
        if let visibleRow = visibleScripts.firstIndex(where: { $0.id == script.id }),
           let cell = listTable.view(atColumn: 0, row: visibleRow, makeIfNecessary: false) as? ScriptRowView {
            cell.configure(script: script, row: visibleRow,
                           selected: listTable.selectedRowIndexes.contains(visibleRow),
                           target: self, toggleAction: #selector(scriptSwitchChanged(_:)))
        }
        return script
    }

    @objc private func editMetadata() {
        if isDirty {
            guard persistCurrentScript() != nil else { return }
            statusLabel.stringValue = L("script.saved")
        }
        guard let id = selectedID,
              let script = ScriptStore.shared.scripts.first(where: { $0.id == id }) else { return }
        let controller = ScriptMetadataWindowController(script: script)
        controller.onSave = { [weak self] updated in
            guard let self,
                  let index = ScriptStore.shared.scripts.firstIndex(where: { $0.id == updated.id }) else { return }
            var current = ScriptStore.shared.scripts[index]
            // 元数据窗口只合并它负责的字段，不能覆盖主编辑器里的脚本内容和站点配置。
            current.version = updated.version
            current.description = updated.description
            current.updateURL = updated.updateURL
            current.downloadURL = updated.downloadURL
            current.includePatterns = updated.includePatterns
            current.excludeMatchPatterns = updated.excludeMatchPatterns
            current.excludePatterns = updated.excludePatterns
            current.connect = updated.connect
            current.grant = updated.grant
            current.noframes = updated.noframes
            current.updatedAt = updated.updatedAt ?? Date()
            ScriptStore.shared.upsert(current)
            self.reloadList(selecting: updated.id)
            self.statusLabel.stringValue = scriptLocalized("script.metadata.saved", fallback: "元数据与权限已保存")
        }
        metadataWindow = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - ZIP 导入

    @objc private func importZIP() {
        guard confirmDiscardChanges() else { return }
        guard let hostWindow = editorRootView.window ?? window else { return }
        let panel = NSOpenPanel()
        panel.allowedFileTypes = ["zip"]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = scriptLocalized("script.zip.openMessage", fallback: "选择 Tampermonkey / ScriptCat 脚本 ZIP 备份")
        panel.beginSheetModal(for: hostWindow) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                let controller = try ScriptZipImportWindowController(archiveURL: url)
                controller.onImport = { [weak self] entries, mode in
                    self?.finishZIPImport(entries, mode: mode) ?? false
                }
                self.zipImportWindow = controller
                controller.showWindow(nil)
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                self.showZIPImportError(error)
            }
        }
    }

    private func showZIPImportError(_ error: Error) {
        let detail = error.localizedDescription
        let alert = NSAlert()
        alert.messageText = scriptLocalized("script.zip.openFailed", fallback: "无法导入 ZIP")
        alert.addButton(withTitle: scriptLocalized("script.ok", fallback: "好"))

        if detail.count > 240 || detail.contains("\n") {
            alert.informativeText = scriptLocalized("script.zip.errorDetails", fallback: "详细信息如下。")

            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 180))
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.borderType = .bezelBorder

            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 178))
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.drawsBackground = false
            textView.font = .monospacedSystemFont(ofSize: Typography.caption, weight: .regular)
            textView.textContainerInset = NSSize(width: 6, height: 6)
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.textContainer?.widthTracksTextView = true
            textView.textContainer?.containerSize = NSSize(
                width: 500, height: CGFloat.greatestFiniteMagnitude)
            textView.string = detail
            scrollView.documentView = textView
            alert.accessoryView = scrollView
        } else {
            alert.informativeText = detail
        }
        alert.runModal()
    }

    private func finishZIPImport(_ entries: [ScriptZipEntry], mode: ScriptZipConflictMode) -> Bool {
        // 选择 ZIP 与冲突处理期间，主编辑器仍可能产生未保存修改；替换列表前重新确认。
        guard confirmDiscardChanges() else { return false }
        var scripts = ScriptStore.shared.scripts
        var lastImportedID: UUID?
        var inserted = 0
        var replaced = 0
        var skipped = 0
        var replacedIDs = Set<UUID>()

        for entry in entries {
            entry.refreshConflict()
            let conflictIndex = entry.conflictID.flatMap { id in
                scripts.firstIndex(where: { $0.id == id })
            }
            if conflictIndex != nil, mode == .skip {
                skipped += 1
                continue
            }

            var imported = entry.script
            imported.enabled = false
            if let index = conflictIndex, mode == .replace,
               !replacedIDs.contains(scripts[index].id) {
                let old = scripts[index]
                imported.id = old.id
                imported.installedAt = old.installedAt
                if imported.sourceURL == nil { imported.sourceURL = old.sourceURL }
                if imported.updateURL == nil { imported.updateURL = old.updateURL }
                if imported.downloadURL == nil { imported.downloadURL = old.downloadURL }
                scripts[index] = imported
                replacedIDs.insert(old.id)
                lastImportedID = imported.id
                replaced += 1
            } else {
                if conflictIndex != nil { imported.id = UUID() }
                scripts.append(imported)
                lastImportedID = imported.id
                inserted += 1
            }
        }

        if inserted + replaced > 0 {
            ScriptStore.shared.replaceScripts(scripts)
            reloadList(selecting: lastImportedID)
        }
        statusLabel.stringValue = scriptLocalizedFormat(
            "script.zip.importResult",
            fallback: "ZIP 导入：新增 %d，替换 %d，跳过 %d；新导入脚本默认停用",
            inserted, replaced, skipped)
        return true
    }
}

extension ScriptEditorWindowController: NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !closeConfirmationGranted else { return true }
        guard confirmDiscardChanges() else { return false }
        closeConfirmationGranted = true
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if closeConfirmationGranted {
            closeConfirmationGranted = false
            return
        }
        // 少数关闭路径会绕过 windowShouldClose；这里仍给一次取消机会。
        guard isDirty else { return }
        if confirmDiscardChanges() {
            closeConfirmationGranted = true
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.showEditor()
            }
        }
    }
}

extension ScriptEditorWindowController: NSTableViewDataSource, NSTableViewDelegate {

    func numberOfRows(in tableView: NSTableView) -> Int {
        visibleScripts.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visibleScripts.indices.contains(row) else { return nil }
        let identifier = ScriptRowView.reuseID
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? ScriptRowView)
            ?? ScriptRowView(frame: .zero)
        cell.configure(script: visibleScripts[row], row: row,
                       selected: tableView.selectedRowIndexes.contains(row),
                       target: self, toggleAction: #selector(scriptSwitchChanged(_:)))
        return cell
    }

    func tableView(_ tableView: NSTableView,
                   selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
        guard !isProgrammaticSelection else { return proposedSelectionIndexes }
        guard proposedSelectionIndexes != tableView.selectedRowIndexes else {
            return proposedSelectionIndexes
        }
        guard confirmDiscardChanges() else { return tableView.selectedRowIndexes }
        return proposedSelectionIndexes
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateVisibleRowSelection()
        guard !isProgrammaticSelection else { return }
        let ids = selectedScriptIDs
        let newID = ids.count == 1 ? ids.first : nil
        if newID != selectedID {
            selectedID = newID
            loadSelection()
        } else {
            updateSelectionState()
        }
    }
}

/// 脚本行：渐变图标、名称、版本/更新时间与行内开关。
private final class ScriptRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("ScriptRowView")

    private let rowBackground = SettingsRowBackground()
    private let iconView = SettingsGradientIcon(size: 28, cornerRadius: 8)
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let toggle = NSSwitch()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID
        nameLabel.font = Typography.caption(.semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.font = Typography.micro()
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toggle.controlSize = .small
        toggle.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [nameLabel, detailLabel])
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
            nameLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),
            detailLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),
            toggle.trailingAnchor.constraint(equalTo: rowBackground.trailingAnchor, constant: -9),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(script: UserScript, row: Int, selected: Bool,
                   target: AnyObject, toggleAction: Selector) {
        nameLabel.stringValue = script.name
        var parts: [String] = []
        if let version = script.version, !version.isEmpty { parts.append("v\(version)") }
        if let firstPattern = script.matchPatterns.first, !firstPattern.isEmpty {
            parts.append(firstPattern)
        } else {
            parts.append(L("external.all_sites"))
        }
        detailLabel.stringValue = parts.joined(separator: " · ")
        iconView.configure(title: script.name, key: script.id.uuidString, symbol: "chevron.left.forwardslash.chevron.right")
        rowBackground.isRowSelected = selected
        toggle.state = script.enabled ? .on : .off
        toggle.tag = row
        toggle.target = target
        toggle.action = toggleAction
    }

    func setRowSelected(_ selected: Bool) {
        rowBackground.isRowSelected = selected
    }
}
