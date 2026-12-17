import Cocoa

/// 内置离线帮助中心。主流程只需调用 `HelpCenterPane.makeView()` 并嵌入设置窗口。
enum HelpCenterPane {
    static func makeView() -> NSView {
        HelpCenterRootView()
    }
}

private struct HelpTopic {
    let id: String
    let title: String
    let body: String
    let keywords: String

    init(id: String) {
        self.id = id
        title = LT("HelpCenter", "help.topic.\(id).title")
        body = LT("HelpCenter", "help.topic.\(id).body")
        keywords = LT("HelpCenter", "help.topic.\(id).keywords")
    }

    static let all = [
        HelpTopic(id: "windows"),
        HelpTopic(id: "tabs"),
        HelpTopic(id: "home"),
        HelpTopic(id: "icons"),
        HelpTopic(id: "scripts"),
        HelpTopic(id: "privacy"),
        HelpTopic(id: "passwords"),
        HelpTopic(id: "permissions"),
        HelpTopic(id: "downloads"),
        HelpTopic(id: "backup"),
        HelpTopic(id: "knowledge"),
        HelpTopic(id: "faq"),
        HelpTopic(id: "ai_status"),
        HelpTopic(id: "ai_models"),
        HelpTopic(id: "ai_chat"),
        HelpTopic(id: "agent"),
        HelpTopic(id: "mcp"),
        HelpTopic(id: "skills"),
        HelpTopic(id: "changelog")
    ]
}

private final class HelpCenterRootView: NSView, NSSearchFieldDelegate {
    private let topics = HelpTopic.all
    private var visibleTopics = HelpTopic.all
    private var sectionViews: [String: HelpCardView] = [:]

    private let searchField = NSSearchField()
    private let resultLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let documentView = HelpFlippedDocumentView()
    private let contentStack = NSStackView()
    private let noResultsCard: HelpCardView

    override init(frame frameRect: NSRect) {
        noResultsCard = HelpCardView(
            title: LT("HelpCenter", "help.no_results.title"),
            paragraphs: [LT("HelpCenter", "help.no_results.message")]
        )
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("pinbar.help.guide")
        buildUI()
        applyFilter(scrollToTop: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI() {
        let titleLabel = NSTextField(labelWithString: LT("HelpCenter", "help.title"))
        titleLabel.font = Typography.title()

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let versionText = version?.isEmpty == false
            ? version!
            : LT("HelpCenter", "help.version.unknown")
        let versionLabel = NSTextField(
            labelWithString: LT("HelpCenter", "help.version.format", versionText)
        )
        versionLabel.font = Typography.caption()
        versionLabel.textColor = .tertiaryLabelColor

        let titleRow = NSStackView(views: [titleLabel, versionLabel])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = Spacing.m

        searchField.placeholderString = LT("HelpCenter", "help.search.placeholder")
        searchField.font = Typography.body()
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchFieldAction)
        searchField.sendsSearchStringImmediately = true
        searchField.setAccessibilityLabel(LT("HelpCenter", "help.search.accessibility"))

        resultLabel.font = Typography.micro()
        resultLabel.textColor = .tertiaryLabelColor

        let headerStack = NSStackView(views: [titleRow, searchField, resultLabel])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = Spacing.m
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.identifier = NSUserInterfaceItemIdentifier("pinbar.help.guide.header")
        addSubview(headerStack)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.verticalScroller?.controlSize = .small
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.setAccessibilityLabel(LT("HelpCenter", "help.content.accessibility"))
        scrollView.identifier = NSUserInterfaceItemIdentifier("pinbar.help.guide.scroll")
        addSubview(scrollView)

        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = Spacing.m
        contentStack.detachesHiddenViews = true
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(contentStack)

        for topic in topics {
            let card = HelpCardView(title: topic.title, paragraphs: paragraphs(in: topic.body))
            sectionViews[topic.id] = card
            // 必须先加入层级再激活跨视图约束，否则无公共祖先会直接崩溃
            contentStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }

        let clearButton = NSButton(
            title: LT("HelpCenter", "help.no_results.clear"),
            target: self,
            action: #selector(clearSearch)
        )
        clearButton.applySubtleStyle()
        noResultsCard.addAction(clearButton)
        noResultsCard.isHidden = true
        contentStack.addArrangedSubview(noResultsCard)
        noResultsCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            // 独立窗口与设置页共用 28/26pt 内容边距，避免标题、搜索和卡片贴边。
            headerStack.topAnchor.constraint(equalTo: topAnchor, constant: 26),
            headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            headerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            titleRow.widthAnchor.constraint(equalTo: headerStack.widthAnchor),
            searchField.widthAnchor.constraint(equalTo: headerStack.widthAnchor),

            scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: Spacing.l),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -26),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 280),

            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            documentView.heightAnchor.constraint(
                greaterThanOrEqualTo: scrollView.contentView.heightAnchor
            ),
            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            contentStack.bottomAnchor.constraint(
                equalTo: documentView.bottomAnchor,
                constant: -Spacing.l
            )
        ])
    }

    private func paragraphs(in body: String) -> [String] {
        body.components(separatedBy: "\n\n").filter { !$0.isEmpty }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field === searchField else { return }
        applyFilter(scrollToTop: true)
    }

    @objc private func searchFieldAction() {
        applyFilter(scrollToTop: true)
    }

    @objc private func clearSearch() {
        searchField.stringValue = ""
        applyFilter(scrollToTop: true)
        window?.makeFirstResponder(searchField)
    }

    private func applyFilter(scrollToTop shouldScroll: Bool) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = query
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .map { normalize($0) }

        visibleTopics = topics.filter { topic in
            guard !terms.isEmpty else { return true }
            let haystack = normalize([topic.title, topic.body, topic.keywords].joined(separator: "\n"))
            return terms.allSatisfy { haystack.contains($0) }
        }

        for topic in topics {
            sectionViews[topic.id]?.isHidden = !visibleTopics.contains(where: { $0.id == topic.id })
        }
        noResultsCard.isHidden = !visibleTopics.isEmpty
        resultLabel.stringValue = LT(
            "HelpCenter", "help.results.format", visibleTopics.count, topics.count
        )

        if shouldScroll {
            contentStack.layoutSubtreeIfNeeded()
            documentView.layoutSubtreeIfNeeded()
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
    }
}

private final class HelpCardView: NSView {
    private let card = DynamicColorView()
    private let stack = NSStackView()
    private var wrappingLabels: [NSTextField] = []

    init(title: String?, paragraphs: [String]) {
        super.init(frame: .zero)

        card.dynamicBackgroundColor = .controlBackgroundColor
        card.layer?.cornerRadius = Radius.card
        card.layer?.cornerCurve = .continuous
        card.layer?.borderWidth = 0.5
        card.dynamicBorderColor = NSColor.separatorColor.withDynamicAlphaComponent(0.22)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.s
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        if let title {
            let label = NSTextField(wrappingLabelWithString: title)
            label.font = Typography.emphasized()
            label.textColor = .labelColor
            stack.addArrangedSubview(label)
            wrappingLabels.append(label)
            stack.setCustomSpacing(Spacing.m, after: label)
        }

        for paragraph in paragraphs {
            let label = NSTextField(wrappingLabelWithString: paragraph)
            label.font = Typography.body()
            label.textColor = .secondaryLabelColor
            stack.addArrangedSubview(label)
            wrappingLabels.append(label)
        }

        for label in wrappingLabels {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: Spacing.l),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Spacing.l),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Spacing.l),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Spacing.l)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func addAction(_ view: NSView) {
        stack.addArrangedSubview(view)
        stack.setCustomSpacing(Spacing.m, after: wrappingLabels.last ?? view)
    }

    override func layout() {
        super.layout()
        let textWidth = max(80, bounds.width - Spacing.l * 2)
        for label in wrappingLabels where label.preferredMaxLayoutWidth != textWidth {
            label.preferredMaxLayoutWidth = textWidth
        }
    }
}

private final class HelpFlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}
