import AppKit

final class MonitorViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum OllamaPhase {
        case disabled
        case idle
        case loading
        case loaded([OllamaModel])
        case invalidURL
        case unavailable
        case badResponse
        case http(Int)
    }

    private let monitor = SystemMonitor()
    private let ollama = OllamaClient()
    private let defaultOllamaURL = "http://127.0.0.1:11434"
    private let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter
    }()
    private let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()

    private var timer: Timer?
    private var isSampling = false
    private var isViewVisible = false
    private var processes: [MonitorProcessSnapshot] = []
    private weak var observedWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []
    private var ollamaEnabled = false
    private var ollamaPhase: OllamaPhase = .disabled
    private var ollamaGeneration = 0

    private var cpuValueLabel: NSTextField!
    private var cpuDetailLabel: NSTextField!
    private var cpuBar: MonitorUsageBar!
    private var memoryValueLabel: NSTextField!
    private var memoryAvailableLabel: NSTextField!
    private var memoryPressureLabel: NSTextField!
    private var memoryBar: MonitorUsageBar!
    private var uptimeLabel: NSTextField!
    private var sampledAtLabel: NSTextField!
    private var tableView: NSTableView!
    private var processFooterLabel: NSTextField!
    private var ollamaEnableButton: NSButton!
    private var ollamaURLField: NSTextField!
    private var ollamaRefreshButton: NSButton!
    private var ollamaStatusLabel: NSTextField!
    private var ollamaModelsStack: NSStackView!

    override init(nibName nibNameOrNil: NSNib.Name?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nil, bundle: nil)
    }

    convenience init() {
        self.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    deinit {
        timer?.invalidate()
        ollama.cancel()
        ollamaGeneration += 1
        let center = NotificationCenter.default
        for observer in windowObservers {
            center.removeObserver(observer)
        }
        NotificationCenter.default.removeObserver(self)
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 640))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = LT("Monitor", "monitor.title")
        preferredContentSize = NSSize(width: 700, height: 640)
        buildInterface()
        configureOllamaSettings()
        renderOllamaPhase()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(themeDidChange),
            name: .pinbarThemeChanged,
            object: nil
        )
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        isViewVisible = true
        if let window = view.window {
            observe(window: window)
        }
        startMonitoring()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        isViewVisible = false
        stopMonitoring()
        cancelOllamaRequest()
    }

    func startMonitoring() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.sampleNow()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        sampleNow()
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        monitor.reset()
    }

    func refreshNow() {
        sampleNow()
    }

    private func sampleNow() {
        guard !isSampling else { return }
        isSampling = true
        monitor.sample { [weak self] snapshot in
            guard let self else { return }
            self.isSampling = false
            self.render(snapshot: snapshot)
        }
    }

    private func buildInterface() {
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        view.addSubview(scrollView)

        let documentView = NSView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.m
        documentView.addSubview(stack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: Spacing.l),
            stack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: Spacing.l),
            stack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -Spacing.l),
            stack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -Spacing.l)
        ])

        let header = makeHeader()
        let uptime = makeLabel("", font: .systemFont(ofSize: Typography.caption), color: .secondaryLabelColor)
        let sampled = makeLabel("", font: .systemFont(ofSize: Typography.caption), color: .secondaryLabelColor)
        uptimeLabel = uptime
        sampledAtLabel = sampled
        let metadata = makeMetadataRow(uptime: uptime, sampledAt: sampled)

        let cpu = makeMetricCard(title: LT("Monitor", "monitor.cpu.title"))
        cpuValueLabel = makeLabel(
            LT("Monitor", "monitor.value.waiting"),
            font: .monospacedDigitSystemFont(ofSize: 24, weight: .semibold),
            color: .labelColor
        )
        cpuBar = MonitorUsageBar()
        cpuDetailLabel = makeLabel("", font: .systemFont(ofSize: Typography.caption), color: .secondaryLabelColor)
        cpu.body.addArrangedSubview(cpuValueLabel)
        cpu.body.addArrangedSubview(cpuBar)
        cpu.body.addArrangedSubview(cpuDetailLabel)
        pinToWidth(cpuValueLabel, in: cpu.body)
        pinToWidth(cpuBar, in: cpu.body)
        pinToWidth(cpuDetailLabel, in: cpu.body)

        let memory = makeMetricCard(title: LT("Monitor", "monitor.memory.title"))
        memoryValueLabel = makeLabel(
            LT("Monitor", "monitor.value.waiting"),
            font: .monospacedDigitSystemFont(ofSize: 22, weight: .semibold),
            color: .labelColor
        )
        memoryBar = MonitorUsageBar()
        memoryAvailableLabel = makeLabel("", font: .systemFont(ofSize: Typography.caption), color: .secondaryLabelColor)
        memoryPressureLabel = makeLabel("", font: .systemFont(ofSize: Typography.caption), color: .secondaryLabelColor)
        memory.body.addArrangedSubview(memoryValueLabel)
        memory.body.addArrangedSubview(memoryBar)
        memory.body.addArrangedSubview(memoryAvailableLabel)
        memory.body.addArrangedSubview(memoryPressureLabel)
        pinToWidth(memoryValueLabel, in: memory.body)
        pinToWidth(memoryBar, in: memory.body)
        pinToWidth(memoryAvailableLabel, in: memory.body)
        pinToWidth(memoryPressureLabel, in: memory.body)

        let summary = NSStackView(views: [cpu.card, memory.card])
        summary.orientation = .horizontal
        summary.alignment = .top
        summary.distribution = .fillEqually
        summary.spacing = Spacing.m
        cpu.card.heightAnchor.constraint(equalTo: memory.card.heightAnchor).isActive = true

        let memoryFootnote = makeWrappingLabel(
            LT("Monitor", "monitor.memory.footnote"),
            font: Typography.mini(),
            color: .tertiaryLabelColor
        )

        let processesCard = makeProcessesCard()
        let gpuCard = makeGPUCard()

        for arrangedView in [header, metadata, summary, memoryFootnote, processesCard, gpuCard] {
            stack.addArrangedSubview(arrangedView)
            pinToWidth(arrangedView, in: stack)
        }

        uptimeLabel.stringValue = LT("Monitor", "monitor.uptime.waiting")
        sampledAtLabel.stringValue = LT("Monitor", "monitor.sampled_at.waiting")
        cpuDetailLabel.stringValue = LT("Monitor", "monitor.cpu.waiting")
        memoryAvailableLabel.stringValue = LT("Monitor", "monitor.memory.waiting")
        memoryPressureLabel.stringValue = ""
        processFooterLabel.stringValue = LT("Monitor", "monitor.processes.footer")
    }

    private func makeHeader() -> NSView {
        let header = NSView()
        let titleLabel = makeLabel(
            LT("Monitor", "monitor.title"),
            font: Typography.title(.semibold),
            color: .labelColor
        )
        let subtitleLabel = makeWrappingLabel(
            LT("Monitor", "monitor.subtitle"),
            font: .systemFont(ofSize: Typography.caption),
            color: .secondaryLabelColor
        )
        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = Spacing.xs

        let refreshButton = NSButton(
            title: LT("Monitor", "monitor.refresh"),
            target: self,
            action: #selector(refreshSystemNow(_:))
        )
        refreshButton.controlSize = .regular
        refreshButton.bezelStyle = .rounded

        header.addSubview(textStack)
        header.addSubview(refreshButton)
        textStack.translatesAutoresizingMaskIntoConstraints = false
        refreshButton.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            textStack.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            textStack.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: refreshButton.leadingAnchor, constant: -Spacing.m),
            refreshButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            refreshButton.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])
        return header
    }

    private func makeMetadataRow(uptime: NSTextField, sampledAt: NSTextField) -> NSView {
        let row = NSView()
        row.addSubview(uptime)
        row.addSubview(sampledAt)
        uptime.translatesAutoresizingMaskIntoConstraints = false
        sampledAt.translatesAutoresizingMaskIntoConstraints = false
        uptime.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sampledAt.setContentCompressionResistancePriority(.required, for: .horizontal)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 18),
            uptime.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            uptime.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            uptime.trailingAnchor.constraint(lessThanOrEqualTo: sampledAt.leadingAnchor, constant: -Spacing.m),
            sampledAt.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            sampledAt.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func makeMetricCard(title: String) -> (card: MonitorCardView, body: NSStackView) {
        let card = MonitorCardView()
        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = Spacing.s
        body.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(body)

        let titleLabel = makeLabel(
            title,
            font: Typography.caption(.semibold),
            color: .secondaryLabelColor
        )
        body.addArrangedSubview(titleLabel)
        pinToWidth(titleLabel, in: body)

        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: card.topAnchor, constant: Spacing.l),
            body.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Spacing.l),
            body.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Spacing.l),
            body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Spacing.l)
        ])
        return (card, body)
    }

    private func makeProcessesCard() -> NSView {
        let card = MonitorCardView()
        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = Spacing.s
        body.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(body)

        let titleLabel = makeLabel(
            LT("Monitor", "monitor.processes.title"),
            font: Typography.emphasized(),
            color: .labelColor
        )
        let subtitleLabel = makeWrappingLabel(
            LT("Monitor", "monitor.processes.subtitle"),
            font: Typography.mini(),
            color: .secondaryLabelColor
        )

        let tableView = NSTableView()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 25
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.selectionHighlightStyle = .none
        tableView.backgroundColor = .clear
        tableView.gridStyleMask = []
        tableView.intercellSpacing = NSSize(width: Spacing.s, height: 0)
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.headerView = NSTableHeaderView()

        addProcessColumn(to: tableView, identifier: "name", title: LT("Monitor", "monitor.process.name"), width: 230)
        addProcessColumn(to: tableView, identifier: "pid", title: LT("Monitor", "monitor.process.pid"), width: 70)
        addProcessColumn(to: tableView, identifier: "cpu", title: LT("Monitor", "monitor.process.cpu"), width: 80)
        addProcessColumn(to: tableView, identifier: "memory", title: LT("Monitor", "monitor.process.memory"), width: 100)
        self.tableView = tableView

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.heightAnchor.constraint(equalToConstant: 220).isActive = true

        let footer = makeWrappingLabel(
            "",
            font: Typography.mini(),
            color: .tertiaryLabelColor
        )
        processFooterLabel = footer

        body.addArrangedSubview(titleLabel)
        body.addArrangedSubview(subtitleLabel)
        body.addArrangedSubview(scrollView)
        body.addArrangedSubview(footer)
        pinToWidth(titleLabel, in: body)
        pinToWidth(subtitleLabel, in: body)
        pinToWidth(scrollView, in: body)
        pinToWidth(footer, in: body)

        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: card.topAnchor, constant: Spacing.l),
            body.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Spacing.l),
            body.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Spacing.l),
            body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Spacing.l)
        ])
        return card
    }

    private func addProcessColumn(to tableView: NSTableView, identifier: String, title: String, width: CGFloat) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
        column.title = title
        column.width = width
        column.minWidth = 56
        column.resizingMask = [.autoresizingMask, .userResizingMask]
        tableView.addTableColumn(column)
    }

    private func makeGPUCard() -> NSView {
        let card = MonitorCardView()
        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = Spacing.s
        body.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(body)

        let titleLabel = makeLabel(
            LT("Monitor", "monitor.gpu.title"),
            font: Typography.emphasized(),
            color: .labelColor
        )
        let gpuTitle = makeLabel(
            LT("Monitor", "monitor.gpu.unavailable.title"),
            font: Typography.body(.medium),
            color: .labelColor
        )
        let gpuDetail = makeWrappingLabel(
            LT("Monitor", "monitor.gpu.unavailable.detail"),
            font: .systemFont(ofSize: Typography.caption),
            color: .secondaryLabelColor
        )
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let enableButton = NSButton(
            checkboxWithTitle: LT("Monitor", "monitor.ollama.enable"),
            target: self,
            action: #selector(ollamaEnabledChanged(_:))
        )
        self.ollamaEnableButton = enableButton

        let urlLabel = makeLabel(
            LT("Monitor", "monitor.ollama.url"),
            font: .systemFont(ofSize: Typography.caption),
            color: .secondaryLabelColor
        )
        let urlField = NSTextField()
        urlField.placeholderString = LT("Monitor", "monitor.ollama.url.placeholder")
        urlField.target = self
        urlField.action = #selector(refreshOllamaModels(_:))
        urlField.translatesAutoresizingMaskIntoConstraints = false
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        urlField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.ollamaURLField = urlField

        let refreshButton = NSButton(
            title: LT("Monitor", "monitor.ollama.refresh"),
            target: self,
            action: #selector(refreshOllamaModels(_:))
        )
        refreshButton.controlSize = .small
        refreshButton.bezelStyle = .rounded
        self.ollamaRefreshButton = refreshButton

        let urlRow = NSStackView(views: [urlLabel, urlField, refreshButton])
        urlRow.orientation = .horizontal
        urlRow.alignment = .centerY
        urlRow.spacing = Spacing.s
        urlField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true

        let status = makeWrappingLabel(
            "",
            font: Typography.mini(),
            color: .secondaryLabelColor
        )
        ollamaStatusLabel = status

        let models = NSStackView()
        models.orientation = .vertical
        models.alignment = .leading
        models.spacing = Spacing.s
        self.ollamaModelsStack = models

        body.addArrangedSubview(titleLabel)
        body.addArrangedSubview(gpuTitle)
        body.addArrangedSubview(gpuDetail)
        body.addArrangedSubview(separator)
        body.addArrangedSubview(enableButton)
        body.addArrangedSubview(urlRow)
        body.addArrangedSubview(status)
        body.addArrangedSubview(models)

        for view in [titleLabel, gpuTitle, gpuDetail, separator, enableButton, urlRow, status, models] {
            pinToWidth(view, in: body)
        }

        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: card.topAnchor, constant: Spacing.l),
            body.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Spacing.l),
            body.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Spacing.l),
            body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Spacing.l)
        ])
        return card
    }

    private func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        return label
    }

    private func makeWrappingLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }

    private func pinToWidth(_ view: NSView, in stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func render(snapshot: SystemSnapshot) {
        if let usage = snapshot.cpuUsage {
            cpuValueLabel.stringValue = String(
                format: LT("Monitor", "monitor.percent.value"),
                locale: Locale.current,
                arguments: [usage]
            )
            cpuBar.value = usage
        } else {
            cpuValueLabel.stringValue = LT("Monitor", "monitor.value.waiting")
            cpuBar.value = 0
        }

        if let user = snapshot.userCPUUsage, let system = snapshot.systemCPUUsage {
            cpuDetailLabel.stringValue = LT(
                "Monitor",
                "monitor.cpu.detail",
                user,
                system,
                snapshot.coreCount
            )
        } else {
            cpuDetailLabel.stringValue = LT("Monitor", "monitor.cpu.detail.waiting", snapshot.coreCount)
        }

        if let memory = snapshot.memory {
            memoryValueLabel.stringValue = LT(
                "Monitor",
                "monitor.memory.usage_value",
                formatBytes(memory.usedBytes),
                formatBytes(snapshot.physicalMemoryBytes)
            )
            memoryAvailableLabel.stringValue = LT(
                "Monitor",
                "monitor.memory.available",
                formatBytes(memory.availableBytes)
            )
            let pressure = pressureText(memory.pressure)
            memoryPressureLabel.stringValue = LT(
                "Monitor",
                "monitor.memory.pressure",
                pressure,
                formatBytes(memory.compressedBytes)
            )
            memoryPressureLabel.textColor = pressureColor(memory.pressure)
            let ratio = snapshot.physicalMemoryBytes > 0
                ? Double(memory.usedBytes) / Double(snapshot.physicalMemoryBytes) * 100
                : 0
            memoryBar.value = ratio
        } else {
            memoryValueLabel.stringValue = LT("Monitor", "monitor.value.unavailable")
            memoryAvailableLabel.stringValue = LT("Monitor", "monitor.memory.unavailable")
            memoryPressureLabel.stringValue = ""
            memoryBar.value = 0
        }

        uptimeLabel.stringValue = LT("Monitor", "monitor.uptime.format", formatUptime(snapshot.uptime))
        sampledAtLabel.stringValue = LT(
            "Monitor",
            "monitor.sampled_at.format",
            timeFormatter.string(from: snapshot.sampledAt)
        )
        processes = snapshot.processes
        tableView.reloadData()
        processFooterLabel.stringValue = processes.isEmpty
            ? LT("Monitor", "monitor.processes.empty")
            : LT("Monitor", "monitor.processes.footer")
    }

    private func pressureText(_ pressure: MonitorMemoryPressure) -> String {
        switch pressure {
        case .normal:
            return LT("Monitor", "monitor.memory.pressure.normal")
        case .warning:
            return LT("Monitor", "monitor.memory.pressure.warning")
        case .critical:
            return LT("Monitor", "monitor.memory.pressure.critical")
        case .unknown:
            return LT("Monitor", "monitor.memory.pressure.unknown")
        }
    }

    private func pressureColor(_ pressure: MonitorMemoryPressure) -> NSColor {
        switch pressure {
        case .warning:
            return .systemOrange
        case .critical:
            return .systemRed
        case .normal, .unknown:
            return .secondaryLabelColor
        }
    }

    private func formatUptime(_ uptime: TimeInterval) -> String {
        let totalMinutes = max(0, Int(uptime / 60))
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes / 60) % 24
        let minutes = totalMinutes % 60

        if days > 0 {
            return LT("Monitor", "monitor.uptime.days_hours", days, hours)
        }
        if hours > 0 {
            return LT("Monitor", "monitor.uptime.hours_minutes", hours, minutes)
        }
        return LT("Monitor", "monitor.uptime.minutes", minutes)
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        byteFormatter.string(fromByteCount: Int64(clamping: bytes))
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        processes.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < processes.count, let column = tableColumn else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("MonitorCell.\(column.identifier.rawValue)")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Spacing.s),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -Spacing.s),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }

        guard let label = cell.textField else { return cell }
        let process = processes[row]
        let isName = column.identifier.rawValue == "name"
        label.font = isName
            ? .systemFont(ofSize: Typography.caption)
            : .monospacedDigitSystemFont(ofSize: Typography.caption, weight: .regular)
        label.alignment = isName ? .left : .right
        label.textColor = .labelColor

        switch column.identifier.rawValue {
        case "name":
            label.stringValue = process.name ?? LT("Monitor", "monitor.process.unnamed")
        case "pid":
            label.stringValue = String(process.pid)
        case "cpu":
            if let cpu = process.cpuUsage {
                label.stringValue = String(
                    format: LT("Monitor", "monitor.percent.value"),
                    locale: Locale.current,
                    arguments: [cpu]
                )
            } else {
                label.stringValue = LT("Monitor", "monitor.process.cpu.waiting")
                label.textColor = .tertiaryLabelColor
            }
        case "memory":
            label.stringValue = formatBytes(process.residentMemoryBytes)
        default:
            label.stringValue = ""
        }
        return cell
    }

    @objc private func refreshSystemNow(_ sender: Any?) {
        refreshNow()
    }

    @objc private func themeDidChange() {
        cpuBar.applyTheme()
        memoryBar.applyTheme()
        for view in view.subviews {
            updateCardColors(in: view)
        }
    }

    private func updateCardColors(in view: NSView) {
        if let card = view as? MonitorCardView {
            card.updateColors()
        }
        for subview in view.subviews {
            updateCardColors(in: subview)
        }
    }

    private func observe(window: NSWindow) {
        guard observedWindow !== window else { return }

        let center = NotificationCenter.default
        for observer in windowObservers {
            center.removeObserver(observer)
        }
        windowObservers.removeAll()
        observedWindow = window

        let names: [Notification.Name] = [
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeOcclusionStateNotification
        ]
        for name in names {
            let observer = center.addObserver(forName: name, object: window, queue: .main) { [weak self] notification in
                self?.windowStateChanged(notification)
            }
            windowObservers.append(observer)
        }
    }

    private func windowStateChanged(_ notification: Notification) {
        if notification.name == NSWindow.willCloseNotification {
            stopMonitoring()
            cancelOllamaRequest()
            return
        }

        guard isViewVisible,
              let window = view.window,
              window.isVisible,
              !window.isMiniaturized else {
            stopMonitoring()
            return
        }

        if notification.name == NSWindow.didDeminiaturizeNotification || window.occlusionState.contains(.visible) {
            startMonitoring()
        } else {
            stopMonitoring()
        }
    }

    private func configureOllamaSettings() {
        ollamaURLField.stringValue = defaultOllamaURL
        ollamaEnabled = false
        ollamaEnableButton.state = .off
        ollamaPhase = .disabled
    }

    @objc private func ollamaEnabledChanged(_ sender: Any?) {
        ollamaEnabled = ollamaEnableButton.state == .on

        if ollamaEnabled {
            ollamaPhase = .idle
            refreshOllamaModels()
        } else {
            cancelOllamaRequest()
            ollamaPhase = .disabled
            renderOllamaPhase()
        }
    }

    @objc private func refreshOllamaModels(_ sender: Any? = nil) {
        guard ollamaEnabled else { return }

        let generation = ollamaGeneration + 1
        ollamaGeneration = generation
        ollama.cancel()
        ollamaPhase = .loading
        renderOllamaPhase()

        let url = ollamaURLField.stringValue
        ollama.fetch(baseURL: url) { [weak self] result in
            guard let self, generation == self.ollamaGeneration else { return }

            switch result {
            case .success(let models):
                self.ollamaPhase = .loaded(models)
            case .failure(.invalidURL):
                self.ollamaPhase = .invalidURL
            case .failure(.unavailable):
                self.ollamaPhase = .unavailable
            case .failure(.badResponse):
                self.ollamaPhase = .badResponse
            case .failure(.http(let status)):
                self.ollamaPhase = .http(status)
            case .failure(.cancelled):
                self.ollamaPhase = self.ollamaEnabled ? .idle : .disabled
            }
            self.renderOllamaPhase()
        }
    }

    private func cancelOllamaRequest() {
        ollamaGeneration += 1
        ollama.cancel()
        if ollamaEnabled {
            ollamaPhase = .idle
        }
        if isViewLoaded {
            renderOllamaPhase()
        }
    }

    private func renderOllamaPhase() {
        guard isViewLoaded,
              let ollamaEnableButton,
              let ollamaURLField,
              let ollamaRefreshButton,
              let ollamaStatusLabel,
              let ollamaModelsStack else { return }

        let isLoading: Bool
        if case .loading = ollamaPhase {
            isLoading = true
        } else {
            isLoading = false
        }

        ollamaEnableButton.state = ollamaEnabled ? .on : .off
        ollamaURLField.isEnabled = ollamaEnabled && !isLoading
        ollamaRefreshButton.isEnabled = ollamaEnabled && !isLoading
        ollamaStatusLabel.textColor = .secondaryLabelColor

        for view in ollamaModelsStack.arrangedSubviews {
            ollamaModelsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        switch ollamaPhase {
        case .disabled:
            ollamaStatusLabel.stringValue = LT("Monitor", "monitor.ollama.disabled")
        case .idle:
            ollamaStatusLabel.stringValue = LT("Monitor", "monitor.ollama.idle")
        case .loading:
            ollamaStatusLabel.stringValue = LT("Monitor", "monitor.ollama.loading")
        case .invalidURL:
            ollamaStatusLabel.stringValue = LT("Monitor", "monitor.ollama.invalid_url")
            ollamaStatusLabel.textColor = .systemRed
        case .unavailable:
            ollamaStatusLabel.stringValue = LT("Monitor", "monitor.ollama.unavailable")
            ollamaStatusLabel.textColor = .systemRed
        case .badResponse:
            ollamaStatusLabel.stringValue = LT("Monitor", "monitor.ollama.bad_response")
            ollamaStatusLabel.textColor = .systemRed
        case .http(let status):
            ollamaStatusLabel.stringValue = LT("Monitor", "monitor.ollama.http_error", status)
            ollamaStatusLabel.textColor = .systemRed
        case .loaded(let models):
            if models.isEmpty {
                ollamaStatusLabel.stringValue = LT("Monitor", "monitor.ollama.empty")
            } else {
                ollamaStatusLabel.stringValue = LT("Monitor", "monitor.ollama.loaded", models.count)
                for model in models {
                    let entry = makeOllamaModelRow(model)
                    ollamaModelsStack.addArrangedSubview(entry)
                    entry.widthAnchor.constraint(equalTo: ollamaModelsStack.widthAnchor).isActive = true
                }
            }
        }
    }

    private func makeOllamaModelRow(_ model: OllamaModel) -> NSView {
        let entry = NSStackView()
        entry.orientation = .vertical
        entry.alignment = .leading
        entry.spacing = Spacing.xs

        let name = makeLabel(
            model.name?.isEmpty == false ? model.name! : LT("Monitor", "monitor.ollama.model.unnamed"),
            font: Typography.caption(.medium),
            color: .labelColor
        )
        let details = makeWrappingLabel(
            LT(
                "Monitor",
                "monitor.ollama.model.detail",
                formatBytes(model.sizeBytes),
                formatBytes(model.vramBytes)
            ),
            font: .monospacedDigitSystemFont(ofSize: Typography.mini, weight: .regular),
            color: .secondaryLabelColor
        )
        entry.addArrangedSubview(name)
        entry.addArrangedSubview(details)
        name.widthAnchor.constraint(equalTo: entry.widthAnchor).isActive = true
        details.widthAnchor.constraint(equalTo: entry.widthAnchor).isActive = true
        return entry
    }
}

private final class MonitorCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Radius.card
        layer?.borderWidth = 0.5
        updateColors()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateColors()
    }

    func updateColors() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.resolvedCGColor(for: effectiveAppearance)
        layer?.borderColor = NSColor.separatorColor
            .withDynamicAlphaComponent(0.22)
            .resolvedCGColor(for: effectiveAppearance)
    }
}

private final class MonitorUsageBar: NSView {
    private let fillView = NSView()
    private var progress: Double = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Radius.badge
        fillView.wantsLayer = true
        fillView.layer?.cornerRadius = Radius.badge
        addSubview(fillView)
        updateColors()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 6)
    }

    override func layout() {
        super.layout()
        let fraction = min(max(progress / 100, 0), 1)
        let width = bounds.width * CGFloat(fraction)
        fillView.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    func applyTheme() {
        updateColors()
    }

    var value: Double {
        get { progress }
        set {
            progress = newValue
            needsLayout = true
        }
    }

    private func updateColors() {
        layer?.backgroundColor = NSColor.separatorColor
            .withDynamicAlphaComponent(0.28)
            .resolvedCGColor(for: effectiveAppearance)
        fillView.layer?.backgroundColor = ThemeManager.accent.resolvedCGColor(for: effectiveAppearance)
    }
}
