import Cocoa

final class DownloadManagerWindowController: NSWindowController {
    init(manager: DownloadManager) {
        let contentRect = NSRect(x: 0, y: 0, width: 720, height: 460)
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let window = NSWindow(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = L("downloads.title")
        window.minSize = NSSize(width: 580, height: 320)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)

        let contentView = DownloadManagerContentView(manager: manager, frame: contentRect)
        contentView.autoresizingMask = [.width, .height]
        window.contentView = contentView
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// 独立下载窗口与设置中心共用的完整下载管理器。
final class DownloadManagerContentView: NSView {
    private let manager: DownloadManager
    private var tableView: NSTableView!
    private var emptyLabel: NSTextField!
    private var clearButton: NSButton!
    private var notificationObservers: [NSObjectProtocol] = []

    init(manager: DownloadManager, frame frameRect: NSRect = .zero) {
        self.manager = manager
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("pinbar.downloads.manager")
        buildContents()
        reloadContents()

        let center = NotificationCenter.default
        notificationObservers.append(center.addObserver(
            forName: .pinbarDownloadsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reloadContents()
        })
        notificationObservers.append(center.addObserver(
            forName: .pinbarDownloadsDidUpdateProgress,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reloadTable()
        })
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func buildContents() {
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = false

        let tableView = NSTableView()
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.rowHeight = 94
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.headerView = nil
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.identifier = NSUserInterfaceItemIdentifier("pinbar.downloads.table")
        tableView.setAccessibilityLabel(L("downloads.title"))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("DownloadColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        scrollView.documentView = tableView
        self.tableView = tableView

        let emptyLabel = NSTextField(labelWithString: L("downloads.empty"))
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = Typography.emphasized()
        emptyLabel.alignment = .center
        emptyLabel.identifier = NSUserInterfaceItemIdentifier("pinbar.downloads.empty")
        self.emptyLabel = emptyLabel

        let folderButton = NSButton(
            title: L("downloads.folder"),
            target: self,
            action: #selector(showDownloadsFolder)
        )
        folderButton.translatesAutoresizingMaskIntoConstraints = false
        folderButton.applySubtleStyle(font: Typography.caption())
        folderButton.controlSize = .small
        folderButton.identifier = NSUserInterfaceItemIdentifier("pinbar.downloads.folder")

        let clearButton = NSButton(
            title: L("downloads.clear"),
            target: self,
            action: #selector(clearHistory)
        )
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.applySubtleStyle(font: Typography.caption())
        clearButton.controlSize = .small
        clearButton.identifier = NSUserInterfaceItemIdentifier("pinbar.downloads.clear")
        self.clearButton = clearButton

        addSubview(scrollView)
        addSubview(emptyLabel)
        addSubview(folderButton)
        addSubview(clearButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.l),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.l),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.l),
            scrollView.bottomAnchor.constraint(equalTo: folderButton.topAnchor, constant: -Spacing.m),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            folderButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.l),
            folderButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.m),

            clearButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.l),
            clearButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.m)
        ])
    }

    private func displayedItems() -> [DownloadItem] {
        manager.items.reversed()
    }

    private func reloadContents() {
        reloadTable()
        let hasHistory = manager.items.contains { !$0.isActive }
        clearButton.isEnabled = hasHistory
        emptyLabel.isHidden = !manager.items.isEmpty
    }

    private func reloadTable() {
        tableView.reloadData()
    }

    @objc private func showDownloadsFolder() {
        manager.showDownloadsFolder()
    }

    @objc private func clearHistory() {
        manager.clearHistory()
    }
}

extension DownloadManagerContentView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedItems().count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = DownloadRowView.identifier
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? DownloadRowView
            ?? DownloadRowView()
        let item = displayedItems()[row]
        cell.configure(with: item)
        cell.onAction = { [weak self] id, action in
            guard let self else { return }
            switch action {
            case .cancel:
                self.manager.cancel(id)
            case .retry:
                self.manager.retry(id)
            case .reveal:
                self.manager.revealInFinder(id)
            case .open:
                self.manager.openFile(id)
            case .remove:
                self.manager.remove(id)
            }
        }
        return cell
    }
}

private enum DownloadRowAction: Int {
    case cancel
    case retry
    case reveal
    case open
    case remove
}

private final class DownloadRowView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("DownloadRowView")

    private let fileNameLabel = NSTextField(labelWithString: "")
    private let sourceLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let progressIndicator = NSProgressIndicator()
    private let cancelButton: NSButton
    private let retryButton: NSButton
    private let revealButton: NSButton
    private let openButton: NSButton
    private let removeButton: NSButton
    private let buttonsStack: NSStackView

    private var itemID: UUID?
    var onAction: ((UUID, DownloadRowAction) -> Void)?

    override init(frame frameRect: NSRect) {
        cancelButton = Self.makeButton(L("downloads.cancel"), action: .cancel)
        retryButton = Self.makeButton(L("downloads.retry"), action: .retry)
        revealButton = Self.makeButton(L("downloads.reveal"), action: .reveal)
        openButton = Self.makeButton(L("downloads.open"), action: .open)
        removeButton = Self.makeButton(L("downloads.remove"), action: .remove)
        buttonsStack = NSStackView(views: [
            cancelButton, retryButton, revealButton, openButton, removeButton
        ])

        super.init(frame: frameRect)
        identifier = Self.identifier

        configureLabel(fileNameLabel, font: Typography.emphasized(.medium), color: .labelColor)
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        fileNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configureLabel(sourceLabel, font: Typography.micro(), color: .secondaryLabelColor)
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configureLabel(statusLabel, font: Typography.caption(.medium), color: .secondaryLabelColor)
        statusLabel.alignment = .right
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        configureLabel(detailLabel, font: Typography.micro(), color: .secondaryLabelColor)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        progressIndicator.style = .bar
        progressIndicator.controlSize = .small
        progressIndicator.minValue = 0
        progressIndicator.maxValue = 1
        progressIndicator.isIndeterminate = false

        buttonsStack.translatesAutoresizingMaskIntoConstraints = false
        buttonsStack.orientation = .horizontal
        buttonsStack.spacing = 6
        buttonsStack.detachesHiddenViews = true

        addSubview(fileNameLabel)
        addSubview(sourceLabel)
        addSubview(statusLabel)
        addSubview(progressIndicator)
        addSubview(detailLabel)
        addSubview(buttonsStack)

        for button in [cancelButton, retryButton, revealButton, openButton, removeButton] {
            button.target = self
            button.action = #selector(buttonPressed(_:))
        }

        NSLayoutConstraint.activate([
            fileNameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            fileNameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            fileNameLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: statusLabel.leadingAnchor,
                constant: -12
            ),

            statusLabel.centerYAnchor.constraint(equalTo: fileNameLabel.centerYAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            sourceLabel.topAnchor.constraint(equalTo: fileNameLabel.bottomAnchor, constant: 3),
            sourceLabel.leadingAnchor.constraint(equalTo: fileNameLabel.leadingAnchor),
            sourceLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),

            progressIndicator.topAnchor.constraint(equalTo: sourceLabel.bottomAnchor, constant: 8),
            progressIndicator.leadingAnchor.constraint(equalTo: fileNameLabel.leadingAnchor),
            progressIndicator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            progressIndicator.heightAnchor.constraint(equalToConstant: 6),

            buttonsStack.topAnchor.constraint(greaterThanOrEqualTo: progressIndicator.bottomAnchor, constant: 4),
            buttonsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            buttonsStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),

            detailLabel.leadingAnchor.constraint(equalTo: fileNameLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: buttonsStack.leadingAnchor,
                constant: -12
            ),
            detailLabel.centerYAnchor.constraint(equalTo: buttonsStack.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        itemID = nil
        onAction = nil
        progressIndicator.stopAnimation(nil)
    }

    func configure(with item: DownloadItem) {
        itemID = item.id
        fileNameLabel.stringValue = item.fileName
        fileNameLabel.toolTip = item.destinationURL?.path
        sourceLabel.stringValue = item.sourceURL?.absoluteString ?? L("downloads.source_unknown")
        sourceLabel.toolTip = item.sourceURL?.absoluteString

        statusLabel.stringValue = statusText(for: item)
        statusLabel.textColor = statusColor(for: item)

        let byteFormatter = ByteCountFormatter()
        byteFormatter.countStyle = .file
        let completed = byteFormatter.string(fromByteCount: item.completedBytes)
        if item.totalBytes > 0 {
            let total = byteFormatter.string(fromByteCount: item.totalBytes)
            let percent = Int((item.fractionCompleted * 100).rounded())
            detailLabel.stringValue = L("downloads.progress", completed, total, percent)
        } else {
            detailLabel.stringValue = completed
        }
        if item.state == .failed, let error = item.errorDescription, !error.isEmpty {
            detailLabel.stringValue += " · \(error)"
            detailLabel.toolTip = error
        } else {
            detailLabel.toolTip = nil
        }

        let indeterminate = item.isActive && item.totalBytes <= 0
        if indeterminate {
            if !progressIndicator.isIndeterminate {
                progressIndicator.isIndeterminate = true
            }
            progressIndicator.startAnimation(nil)
        } else {
            if progressIndicator.isIndeterminate {
                progressIndicator.stopAnimation(nil)
                progressIndicator.isIndeterminate = false
            }
            progressIndicator.doubleValue = item.state == .completed
                ? 1
                : item.fractionCompleted
        }

        cancelButton.isHidden = !item.isActive
        retryButton.isHidden = item.state != .failed && item.state != .cancelled
        retryButton.isEnabled = item.canRetry
        retryButton.toolTip = item.canRetry ? nil : L("downloads.retry_unavailable")
        revealButton.isHidden = item.destinationURL == nil
        revealButton.isEnabled = item.fileExists
        openButton.isHidden = item.state != .completed
        openButton.isEnabled = item.fileExists
        removeButton.isHidden = item.isActive
    }

    private func statusText(for item: DownloadItem) -> String {
        switch item.state {
        case .waiting:
            return item.isRedownload ? L("downloads.state.redownloading") : L("downloads.state.waiting")
        case .downloading:
            return item.isRedownload ? L("downloads.state.redownloading") : L("downloads.state.downloading")
        case .completed:
            return L("downloads.state.completed")
        case .failed:
            return L("downloads.state.failed")
        case .cancelled:
            return L("downloads.state.cancelled")
        }
    }

    private func statusColor(for item: DownloadItem) -> NSColor {
        switch item.state {
        case .completed:
            return .systemGreen
        case .failed:
            return .systemRed
        case .cancelled:
            return .secondaryLabelColor
        case .waiting, .downloading:
            return ThemeManager.accent
        }
    }

    private static func makeButton(_ title: String, action: DownloadRowAction) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.tag = action.rawValue
        button.applySubtleStyle(font: Typography.caption())
        button.controlSize = .small
        button.font = Typography.caption()
        return button
    }

    private func configureLabel(_ label: NSTextField, font: NSFont, color: NSColor) {
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = font
        label.textColor = color
        label.isBezeled = false
        label.drawsBackground = false
        label.isEditable = false
        label.isSelectable = false
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        guard let action = DownloadRowAction(rawValue: sender.tag), let itemID else { return }
        onAction?(itemID, action)
    }
}
