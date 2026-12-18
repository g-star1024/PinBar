import AppKit

/// 输入卡固定尺寸图标按钮：关闭 AppKit bezel 的 alignment inset，
/// 使实际 layer 背景与 Auto Layout 的 30×30 区域完全一致。
final class AIComposerIconButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    }
}

/// AI 对话与 Agent 共用的输入卡外观和布局。
///
/// 现有控制器仍持有 textView、send/stop 与 toolbar，并保留 target/action；
/// 这里只统一视觉，不介入发送、流式更新、技能/模型菜单或 Agent 状态机。
class AIComposerCard: DynamicColorView {
    enum Style {
        case overlay
        case assistant
        case agent
    }

    let style: Style

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false
        dynamicBackgroundColor = AIAssistantTheme.surface
        dynamicBorderColor = AIAssistantTheme.lineStrong
        layer?.borderWidth = 1
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.06
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: 3)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 安装输入区和底部操作行。调用前各控件已完成自身 target/action 配置。
    func install(inputScroll: NSScrollView,
                 placeholder: NSView,
                 send: NSButton,
                 stop: NSButton,
                 toolbar: NSView? = nil) {
        [inputScroll, placeholder, send, stop].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        if let toolbar {
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(toolbar)
        }

        styleActionButton(send)
        send.identifier = NSUserInterfaceItemIdentifier("pinbar.assistant.send")
        send.setAccessibilityIdentifier("pinbar.assistant.send")
        let actionSize: CGFloat = style == .overlay ? 27 : 30
        send.setAssistantControlHeight(actionSize)
        styleStopButton(stop)

        let sendWidth = send.widthAnchor.constraint(equalToConstant: actionSize)
        let sendHeight = send.heightAnchor.constraint(equalToConstant: actionSize)
        sendWidth.priority = .required
        sendHeight.priority = .required
        let horizontalInset: CGFloat = style == .overlay ? 11 : Spacing.m
        let topInset: CGFloat = style == .overlay ? 8 : Spacing.s + 2
        let bottomInset: CGFloat = style == .overlay ? -7 : -Spacing.s + 2
        NSLayoutConstraint.activate([
            inputScroll.topAnchor.constraint(equalTo: topAnchor, constant: topInset),
            inputScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            inputScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset),

            placeholder.leadingAnchor.constraint(equalTo: inputScroll.leadingAnchor, constant: 6),
            placeholder.topAnchor.constraint(equalTo: inputScroll.topAnchor,
                                             constant: style == .overlay ? 4 : Spacing.s + 4),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -horizontalInset),

            send.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset),
            send.bottomAnchor.constraint(equalTo: bottomAnchor, constant: bottomInset),
            sendWidth,
            sendHeight,

            stop.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -Spacing.s),
            stop.centerYAnchor.constraint(equalTo: send.centerYAnchor),
            stop.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            stop.heightAnchor.constraint(equalToConstant: 26)
        ])

        if let toolbar {
            NSLayoutConstraint.activate([
                inputScroll.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -Spacing.xs),
                toolbar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.m),
                toolbar.trailingAnchor.constraint(lessThanOrEqualTo: stop.leadingAnchor, constant: -Spacing.s),
                toolbar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.s + 2),
                toolbar.heightAnchor.constraint(equalToConstant: 24)
            ])
        } else {
            inputScroll.bottomAnchor.constraint(equalTo: send.topAnchor,
                                                constant: style == .overlay ? -4 : -Spacing.s).isActive = true
        }
    }

    private func styleActionButton(_ button: NSButton) {
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.cell?.isBordered = false
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
        button.imagePosition = .imageOnly
        button.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
        button.setContentHuggingPriority(.defaultHigh, for: .vertical)
        button.applyAssistantStyle(.primary, font: .systemFont(ofSize: Typography.body, weight: .bold))
        button.layer?.cornerRadius = 8
        button.title = ""
    }

    private func styleStopButton(_ button: NSButton) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.applyAssistantStyle(.secondary, font: .systemFont(ofSize: Typography.caption, weight: .medium))
    }
}

struct AIInputPickerItem {
    let identifier: String?
    let title: String
    let detail: String?
    let isEnabled: Bool

    init(identifier: String?, title: String, detail: String? = nil, isEnabled: Bool = true) {
        self.identifier = identifier
        self.title = title
        self.detail = detail
        self.isEnabled = isEnabled
    }

    static func skillItems(selectedIdentifier: String?) -> [AIInputPickerItem] {
        var items = [AIInputPickerItem(
            identifier: nil,
            title: LT("Assistant", "assistant.chat.skill.clear"),
            detail: LT("Assistant", "assistant.chat.skill.clear.detail")
        )]
        let skills = SkillCoordinator.shared.enabledSkills()
        if skills.isEmpty {
            items.append(AIInputPickerItem(
                identifier: "empty-skills",
                title: LT("Assistant", "assistant.chat.skill.empty"),
                detail: LT("Assistant", "assistant.chat.skill.empty.detail"),
                isEnabled: false
            ))
        } else {
            items.append(contentsOf: skills.map { skill in
                let detail = skill.description
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return AIInputPickerItem(identifier: skill.id,
                                         title: skill.name,
                                         detail: detail.isEmpty ? nil : detail)
            })
        }
        return items
    }

    static func modelItems(profiles: [AIProviderProfile],
                           selectedIdentifier: UUID?) -> [AIInputPickerItem] {
        guard !profiles.isEmpty else {
            return [AIInputPickerItem(
                identifier: "empty-models",
                title: LT("Assistant", "assistant.chat.model.empty"),
                detail: LT("Assistant", "assistant.chat.model.empty.detail"),
                isEnabled: false
            )]
        }
        return profiles.map { profile in
            AIInputPickerItem(identifier: profile.id.uuidString,
                              title: profile.model,
                              detail: profile.name)
        }
    }
}

enum AIInputPickerMetrics {
    static let width: CGFloat = 340
    static let rowHeight: CGFloat = 48
    static let maxHeight: CGFloat = 380
    /// NSPopover 向上箭头和阴影预留空间，避免首行紧贴屏幕顶部。
    static let upwardAnchorPadding: CGFloat = 12

    static func height(itemCount: Int, availableScreenHeight: CGFloat) -> CGFloat {
        let contentHeight = CGFloat(max(itemCount, 1)) * rowHeight
        let screenCap = max(rowHeight, availableScreenHeight - 80)
        return min(contentHeight, min(maxHeight, screenCap))
    }

    /// 普通 NSButton 的坐标系里 `.minY` 始终对应视觉上方；
    /// 统一返回 `.minY`，让技能与模型选择器都向上弹出。
    static let upwardEdge: NSRectEdge = .minY

    /// 返回「向上方向」可容纳的最大完整行数对应的高度，避免首尾行被裁切。
    static func height(itemCount: Int, above anchor: NSView, fallbackScreenHeight: CGFloat) -> CGFloat {
        let screenHeight = anchor.window?.screen?.visibleFrame.height ?? fallbackScreenHeight
        let baseHeight = height(itemCount: itemCount, availableScreenHeight: screenHeight)
        guard let window = anchor.window else { return rowCountHeight(itemCount: itemCount, height: baseHeight) }
        let anchorRect = anchor.convert(anchor.bounds, to: nil)
        let anchorScreenRect = window.convertToScreen(anchorRect)
        let visibleTop = (window.screen ?? NSScreen.main)?.visibleFrame.maxY
            ?? anchorScreenRect.maxY + screenHeight
        let availableAbove = visibleTop - anchorScreenRect.maxY - upwardAnchorPadding
        let rowsThatFit = max(1, min(itemCount, Int(floor(availableAbove / rowHeight))))
        return min(baseHeight, CGFloat(rowsThatFit) * rowHeight)
    }

    private static func rowCountHeight(itemCount: Int, height: CGFloat) -> CGFloat {
        let rows = max(1, Int(floor(height / rowHeight)))
        return CGFloat(min(rows, itemCount)) * rowHeight
    }
}

/// 限高、可滚动的技能/模型选择器。复用同一个 popover，避免旧菜单超出屏幕。
final class AIInputPickerPresenter: NSObject, NSPopoverDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = AIInputPickerPresenter()

    private var popover: NSPopover?
    private var tableView: NSTableView?
    private var items: [AIInputPickerItem] = []
    private var selectedIdentifier: String?
    private var onSelect: ((String?) -> Void)?

    func present(items: [AIInputPickerItem],
                 selectedIdentifier: String?,
                 anchor: NSButton,
                 accessibilityLabel: String,
                 onSelect: @escaping (String?) -> Void) {
        popover?.close()
        self.items = items
        self.selectedIdentifier = selectedIdentifier
        self.onSelect = onSelect

        let screenHeight = anchor.window?.screen?.visibleFrame.height
            ?? NSScreen.main?.visibleFrame.height
            ?? 900
        let height = AIInputPickerMetrics.height(itemCount: items.count,
                                                  above: anchor,
                                                  fallbackScreenHeight: screenHeight)
        let contentSize = NSSize(width: AIInputPickerMetrics.width, height: height)
        let contentView = NSView(frame: NSRect(origin: .zero, size: contentSize))

        let scrollView = NSScrollView(frame: contentView.bounds)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let tableView = AIInputPickerTableView()
        tableView.rowHeight = AIInputPickerMetrics.rowHeight
        tableView.headerView = nil
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.setAccessibilityLabel(accessibilityLabel)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("AIInputPickerRow"))
        column.width = AIInputPickerMetrics.width
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        scrollView.documentView = tableView
        contentView.addSubview(scrollView)
        self.tableView = tableView

        let controller = NSViewController()
        controller.view = contentView
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = contentSize
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        self.popover = popover
        tableView.reloadData()

        if let selectedRow = items.firstIndex(where: { $0.identifier == selectedIdentifier }) {
            tableView.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
        }
        popover.show(relativeTo: anchor.bounds, of: anchor,
                     preferredEdge: AIInputPickerMetrics.upwardEdge)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("AIInputPickerCell")
        let cell: AIInputPickerCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? AIInputPickerCellView {
            cell = reused
        } else {
            cell = AIInputPickerCellView()
            cell.identifier = identifier
        }
        let item = items[row]
        cell.textField?.stringValue = item.title
        cell.textField?.textColor = item.isEnabled ? .labelColor : .tertiaryLabelColor
        cell.detailLabel.stringValue = item.detail ?? ""
        cell.detailLabel.isHidden = item.detail == nil
        cell.detailLabel.textColor = item.isEnabled ? .secondaryLabelColor : .tertiaryLabelColor
        cell.checkmark.isHidden = item.identifier != selectedIdentifier || !item.isEnabled
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard items.indices.contains(row) else { return false }
        return items[row].isEnabled
    }

    @objc private func rowClicked() {
        let row = tableView?.clickedRow ?? -1
        let selectedRow = tableView?.selectedRow ?? -1
        let index = row >= 0 ? row : selectedRow
        guard items.indices.contains(index), items[index].isEnabled else { return }
        let identifier = items[index].identifier
        let handler = onSelect
        popover?.close()
        onSelect = nil
        handler?(identifier)
    }

    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        popover = nil
        tableView = nil
        onSelect = nil
    }
}

private final class AIInputPickerTableView: NSTableView {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            if let target, let action {
                NSApp.sendAction(action, to: target, from: self)
            }
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class AIInputPickerCellView: NSTableCellView {
    let detailLabel = NSTextField(labelWithString: "")
    let checkmark = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = label

        detailLabel.font = .systemFont(ofSize: 10.5)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [label, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        checkmark.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        checkmark.contentTintColor = ThemeManager.accent
        checkmark.translatesAutoresizingMaskIntoConstraints = false
        addSubview(checkmark)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: checkmark.leadingAnchor, constant: -8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: stack.trailingAnchor),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: stack.trailingAnchor),
            checkmark.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            checkmark.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkmark.widthAnchor.constraint(equalToConstant: 12),
            checkmark.heightAnchor.constraint(equalToConstant: 12)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
