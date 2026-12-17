import AppKit

// MARK: - 审批模型

/// 一次工具调用审批请求。
/// 铁律：审批永远一次性有效，任何实现都不得提供"永久允许"。
struct AgentApprovalRequest: Equatable {
    enum Kind: Equatable {
        case writeFile(path: String, diff: String, isNewFile: Bool)
        case runCommand(command: String, workingDirectory: String)
        case generic(summary: String)
        case browserAction(summary: String, domain: String, detail: String, risk: String)
    }

    let id: UUID
    let toolName: String
    let kind: Kind
    let warnings: [String]

    init(toolName: String, kind: Kind, warnings: [String] = []) {
        self.id = UUID()
        self.toolName = toolName
        self.kind = kind
        self.warnings = warnings
    }

    /// 展示用的一句话摘要。
    var summary: String {
        switch kind {
        case .writeFile(let path, _, let isNewFile):
            return isNewFile
                ? LT("Agent", "approval.summary.new_file", path)
                : LT("Agent", "approval.summary.overwrite", path)
        case .runCommand(let command, _):
            return LT("Agent", "approval.summary.command", command)
        case .generic(let text):
            return text
        case .browserAction(let summary, _, _, _):
            return summary
        }
    }

    /// 详情区展示的路径（写文件时）。
    var displayPath: String? {
        if case .writeFile(let path, _, _) = kind { return path }
        return nil
    }

    /// 详情区展示的 diff（写文件时）。
    var displayDiff: String? {
        if case .writeFile(_, let diff, _) = kind { return diff }
        return nil
    }

    /// 通用工具的完整审批摘要；摘要可包含多行参数。
    var displayGenericDetail: String? {
        if case .generic(let summary) = kind { return summary }
        return nil
    }

    /// 详情区展示的命令（run_command 时）。
    var displayCommand: String? {
        if case .runCommand(let command, _) = kind { return command }
        if case .browserAction(_, _, let detail, _) = kind { return detail }
        return nil
    }

    var displayDomain: String? {
        if case .browserAction(_, let domain, _, _) = kind { return domain }
        return nil
    }
}

enum AgentApprovalDecision: Equatable {
    case approved
    case rejected(reason: String?)
}

/// 审批入口协议。实现方必须每次都让用户现场决定，不得记住任何"允许"。
protocol AgentApprovalHandling: AnyObject {
    func requestApproval(_ request: AgentApprovalRequest,
                         completion: @escaping (AgentApprovalDecision) -> Void)
}

// MARK: - 可嵌入审批视图

/// 审批视图：展示路径 / diff / 命令 / 警告，提供批准与拒绝按钮。
/// 不自行弹独立窗口——宿主把它嵌入自己的面板或页面即可。
final class AgentApprovalView: DynamicColorView {
    /// 用户点击批准/拒绝后的回调（主线程触发），视图随后应被宿主移除。
    var onDecision: ((AgentApprovalDecision) -> Void)?

    private let stackView = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = Radius.card
        layer?.cornerCurve = .continuous
        dynamicBackgroundColor = NSColor.systemOrange.withAlphaComponent(0.075)
        dynamicBorderColor = NSColor.systemOrange.withAlphaComponent(0.24)
        layer?.borderWidth = 1
        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 8
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])
    }

    /// 配置一次审批请求；每次展示都应新建视图或重新 configure。
    func configure(request: AgentApprovalRequest) {
        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let titleLabel = NSTextField(labelWithString: LT("Agent", "approval.title"))
        titleLabel.font = Typography.emphasized(.bold)
        stackView.addArrangedSubview(titleLabel)

        let toolLabel = NSTextField(labelWithString: LT("Agent", "approval.tool", request.toolName))
        toolLabel.font = Typography.body()
        stackView.addArrangedSubview(toolLabel)

        if let path = request.displayPath {
            stackView.addArrangedSubview(makeSection(header: LT("Agent", "approval.path"),
                                                     body: path))
            if case .writeFile(_, _, let isNewFile) = request.kind, isNewFile {
                let badge = NSTextField(labelWithString: LT("Agent", "approval.new_file_badge"))
                badge.font = Typography.caption(.bold)
                badge.textColor = NSColor.controlAccentColor
                stackView.addArrangedSubview(badge)
            }
        }

        if let domain = request.displayDomain {
            stackView.addArrangedSubview(makeSection(header: L("ai.browser.action.domain"),
                                                     body: domain))
        }

        if let genericDetail = request.displayGenericDetail {
            stackView.addArrangedSubview(makeSection(header: LT("Agent", "approval.request"),
                                                     body: genericDetail,
                                                     maxHeight: 260))
        }

        if let command = request.displayCommand {
            stackView.addArrangedSubview(makeSection(header: request.displayDomain == nil
                                                        ? LT("Agent", "approval.command")
                                                        : L("ai.browser.action.detail"),
                                                     body: command))
        }

        if let diff = request.displayDiff {
            stackView.addArrangedSubview(makeSection(header: LT("Agent", "approval.diff"),
                                                     body: diff,
                                                     monospaced: true,
                                                     maxHeight: 220))
        }

        if !request.warnings.isEmpty {
            let header = NSTextField(labelWithString: LT("Agent", "approval.warnings"))
            header.font = Typography.body(.bold)
            header.textColor = NSColor.systemOrange
            stackView.addArrangedSubview(header)
            for warning in request.warnings {
                let label = NSTextField(wrappingLabelWithString: "• " + warning)
                label.font = Typography.caption()
                label.textColor = NSColor.systemOrange
                stackView.addArrangedSubview(label)
            }
        }

        stackView.addArrangedSubview(makeButtonRow(request: request))
    }

    // MARK: 构建子视图

    private func makeSection(header: String,
                             body: String,
                             monospaced: Bool = false,
                             maxHeight: CGFloat = 120) -> NSView {
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 2

        let headerLabel = NSTextField(labelWithString: header)
        headerLabel.font = Typography.body(.bold)
        container.addArrangedSubview(headerLabel)

        if monospaced {
            let scrollView = NSScrollView()
            scrollView.hasVerticalScroller = true
            scrollView.borderType = .bezelBorder
            scrollView.translatesAutoresizingMaskIntoConstraints = false

            let textView = NSTextView()
            textView.isEditable = false
            textView.isRichText = false
            textView.font = NSFont.monospacedSystemFont(ofSize: Typography.caption, weight: .regular)
            textView.string = body
            textView.autoresizingMask = [.width]
            textView.isVerticallyResizable = true
            textView.textContainer?.widthTracksTextView = true
            scrollView.documentView = textView
            scrollView.heightAnchor.constraint(equalToConstant: min(maxHeight, max(60, CGFloat(body.components(separatedBy: "\n").count) * 15 + 10))).isActive = true
            scrollView.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
            container.addArrangedSubview(scrollView)
        } else {
            let label = NSTextField(wrappingLabelWithString: body)
            label.font = monospaced
                ? NSFont.monospacedSystemFont(ofSize: Typography.caption, weight: .regular)
                : Typography.body()
            label.isSelectable = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            container.addArrangedSubview(label)
        }
        return container
    }

    private func makeButtonRow(request: AgentApprovalRequest) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        let rejectButton = NSButton(title: LT("Agent", "approval.reject"),
                                    target: nil,
                                    action: nil)
        rejectButton.applySubtleStyle(font: .systemFont(ofSize: Typography.caption, weight: .medium))
        rejectButton.target = self
        rejectButton.action = #selector(rejectClicked(_:))

        let approveButton = NSButton(title: LT("Agent", "approval.approve"),
                                     target: nil,
                                     action: nil)
        approveButton.applyPrimaryStyle(font: .systemFont(ofSize: Typography.caption, weight: .semibold))
        approveButton.keyEquivalent = "\r"
        approveButton.target = self
        approveButton.action = #selector(approveClicked(_:))

        row.addArrangedSubview(rejectButton)
        row.addArrangedSubview(approveButton)
        row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        return row
    }

    @objc private func approveClicked(_ sender: NSButton) {
        onDecision?(.approved)
    }

    @objc private func rejectClicked(_ sender: NSButton) {
        onDecision?(.rejected(reason: nil))
    }
}

// MARK: - 容器协调器

/// 把审批请求串行展示到宿主提供的容器区域中。
/// 一次只显示一个请求（逐次审批），决定完成后自动展示下一个。
/// 不创建任何独立窗口。
final class AgentApprovalCoordinator: AgentApprovalHandling {
    private weak var containerView: NSView?
    private let queueLock = NSLock()
    private var pending: [(request: AgentApprovalRequest,
                           completion: (AgentApprovalDecision) -> Void)] = []
    private var showing = false

    /// `container` 应是一个专门放审批 UI 的空白区域（例如面板底部的占位 stack）。
    init(container: NSView) {
        self.containerView = container
    }

    func requestApproval(_ request: AgentApprovalRequest,
                         completion: @escaping (AgentApprovalDecision) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                completion(.rejected(reason: nil))
                return
            }
            self.pending.append((request, completion))
            self.showNextIfNeeded()
        }
    }

    private func showNextIfNeeded() {
        guard !showing, let containerView, !pending.isEmpty else { return }
        showing = true
        let item = pending.removeFirst()

        let view = AgentApprovalView(frame: .zero)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.configure(request: item.request)
        containerView.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: containerView.topAnchor),
            view.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: containerView.trailingAnchor)
        ])

        view.onDecision = { [weak self] decision in
            guard let self else { return }
            view.removeFromSuperview()
            self.showing = false
            item.completion(decision)
            self.showNextIfNeeded()
        }
    }
}
