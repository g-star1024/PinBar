import Cocoa

/// 标签页数据模型 + 标签条 UI（对标 MenubarX TabManager/TabItem）
struct TabInfo: Codable {
    var id = UUID()
    var url: String
    var title: String
}

/// 文件内共享的拖拽事件阶段（point 已转换到 TabBar 坐标）
enum TabDragPhase {
    case began
    case moved(NSPoint)
    case ended
}

/// 面板顶部标签条：≥2 个标签时显示，字母徽章 + 标题 + 关闭钮 + 新建钮。
/// 支持拖拽重排（P1）：拖动超过阈值即进入排序态，实时交换位置，松手回传新顺序。
final class TabBar: NSView {

    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onNew: (() -> Void)?
    /// 拖拽排序完成：uids 为最终顺序（BrowserViewController 据此重排 tabs）
    var onReorder: (([UUID]) -> Void)?

    private let stack = NSStackView()
    private let newButton = NSButton()
    /// cell.identifier 存 tab.id，用于拖拽排序与索引换算
    private var draggingID: UUID?
    private var isDragging = false
    private var lastTabs: [TabInfo] = []
    private var lastCurrent: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor

        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 2)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        newButton.isBordered = false
        newButton.image = NSImage(systemSymbolName: "plus",
                                  accessibilityDescription: L("menu.new_tab"))?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        newButton.imagePosition = .imageOnly
        newButton.contentTintColor = .secondaryLabelColor
        newButton.translatesAutoresizingMaskIntoConstraints = false
        newButton.target = self
        newButton.action = #selector(newClicked)
        addSubview(newButton)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),

            newButton.leadingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 2),
            newButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            newButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            newButton.widthAnchor.constraint(equalToConstant: 22),
            newButton.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(tabs: [TabInfo], current: Int) {
        lastTabs = tabs
        lastCurrent = current
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, tab) in tabs.enumerated() {
            let cell = makeCell(tab, index: index, active: index == current)
            cell.identifier = NSUserInterfaceItemIdentifier(tab.id.uuidString)
            stack.addArrangedSubview(cell)
        }
    }

    /// 主题切换：用上次数据重建 cell 以刷新 accent 底色
    func applyTheme() {
        configure(tabs: lastTabs, current: lastCurrent)
    }

    private func makeCell(_ tab: TabInfo, index: Int, active: Bool) -> NSControl {
        let cell = TabCell()
        cell.wantsLayer = true
        cell.layer?.backgroundColor = active
            ? ThemeManager.accent.withAlphaComponent(0.16).cgColor
            : NSColor.clear.cgColor
        cell.layer?.cornerRadius = 6
        // 微交互：非活动 cell 绘制 hover 底；全部 cell 按压缩放 0.97（蓝图 W2）
        cell.hoverBackground = !active
        cell.pressScale = 0.97
        cell.onDrag = { [weak self] phase in
            self?.handleDrag(cell: cell, phase: phase)
        }

        let badge = SiteMonogram.badge(title: tab.title.isEmpty ? tab.url : tab.title,
                                       key: tab.url, diameter: 14, fontSize: 8)
        let title = NSTextField(labelWithString: tab.title.isEmpty ? tab.url : tab.title)
        title.font = .systemFont(ofSize: 10)
        title.textColor = active ? .textColor : .secondaryLabelColor
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1

        let close = NSButton()
        close.isBordered = false
        close.image = NSImage(systemSymbolName: "xmark",
                              accessibilityDescription: L("menu.close_tab"))?
            .withSymbolConfiguration(.init(pointSize: 7, weight: .medium))
        close.contentTintColor = .tertiaryLabelColor
        close.target = self
        close.action = #selector(closeClicked(_:))
        close.tag = index

        let row = NSStackView(views: [badge, title, close])
        row.orientation = .horizontal
        row.spacing = 4
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(row)

        NSLayoutConstraint.activate([
            cell.widthAnchor.constraint(equalToConstant: 96),
            cell.heightAnchor.constraint(equalToConstant: 22),
            row.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.widthAnchor.constraint(lessThanOrEqualToConstant: 52)
        ])

        cell.toolTip = tab.url
        cell.onTap = { [weak self] in self?.onSelect?(index) }
        return cell
    }

    // MARK: - 拖拽排序

    private func handleDrag(cell: NSControl, phase: TabDragPhase) {
        switch phase {
        case .began:
            draggingID = cell.identifier.flatMap { UUID(uuidString: $0.rawValue) }
            isDragging = false
        case .moved(let stackPoint):
            guard let draggingID, let index = indexOf(id: draggingID) else { return }
            isDragging = true
            reorder(dragging: index, toX: convert(stackPoint, from: stack).x)
        case .ended:
            if isDragging, let ordered = orderedIDs() {
                onReorder?(ordered)
            }
            draggingID = nil
            isDragging = false
        }
    }

    private func indexOf(id: UUID?) -> Int? {
        guard let id else { return nil }
        return stack.arrangedSubviews.firstIndex {
            $0.identifier?.rawValue == id.uuidString
        }
    }

    /// 将拖动中的 cell 实时移动到光标所在位置
    private func reorder(dragging index: Int, toX x: CGFloat) {
        let views = stack.arrangedSubviews
        guard views.indices.contains(index) else { return }
        var target = index
        for (i, view) in views.enumerated() where i != index {
            let midX = view.frame.midX
            if x < midX && i < index { target = i }
            if x > midX && i > index { target = i }
        }
        guard target != index else { return }
        let view = views[index]
        stack.removeArrangedSubview(view)
        stack.insertArrangedSubview(view, at: target)
    }

    private func orderedIDs() -> [UUID]? {
        stack.arrangedSubviews.compactMap { view -> UUID? in
            view.identifier.flatMap { UUID(uuidString: $0.rawValue) }
        }
    }

    @objc private func closeClicked(_ sender: NSButton) {
        onClose?(sender.tag)
    }

    @objc private func newClicked() {
        onNew?()
    }
}

/// 可感知拖拽的标签 cell：超过 4pt 判定为拖拽，拖拽结束抑制点击
private final class TabCell: ClosureControl {

    var onDrag: ((TabDragPhase) -> Void)?
    private var downPoint: NSPoint?
    private var dragging = false

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
        onDrag?(.began)
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if let downPoint {
            let local = convert(event.locationInWindow, from: nil)
            if !dragging, abs(local.x - downPoint.x) > 4 {
                dragging = true
            }
            if dragging {
                let barPoint = convert(event.locationInWindow, to: superview ?? self)
                onDrag?(.moved(barPoint))
            }
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if dragging {
            onDrag?(.ended)   // 拖拽结束，抑制点击
        } else {
            super.mouseUp(with: event)   // 普通点击 → ClosureControl.onTap
        }
        downPoint = nil
        dragging = false
    }
}
