import Cocoa

/// 设置中心「关于 / Pro / 帮助」高保真预览分栏。
/// 尺寸基准：preview/settings-center-redesign.html；卡片统一 10pt 圆角、细边框、无阴影。
extension SettingsWindowController {

    // MARK: - About

    func buildPreviewAboutPane() -> NSView {
        let hero = DynamicColorView()
        hero.dynamicBackgroundColor = .controlBackgroundColor
        hero.dynamicBorderColor = PBPreviewAppearance.line
        hero.layer?.cornerRadius = SettingsMetrics.cardRadius
        hero.layer?.cornerCurve = .continuous
        hero.layer?.borderWidth = 1
        hero.layer?.shadowOpacity = 0
        hero.translatesAutoresizingMaskIntoConstraints = false
        hero.heightAnchor.constraint(equalToConstant: 111).isActive = true

        let appIcon = NSImageView()
        appIcon.image = NSApp.applicationIconImage
        appIcon.imageScaling = .scaleProportionallyUpOrDown
        appIcon.translatesAutoresizingMaskIntoConstraints = false
        hero.addSubview(appIcon)

        let nameLabel = NSTextField(labelWithString: "PinBar")
        // HTML 基准为 19px；原生使用 19pt。
        nameLabel.font = .systemFont(ofSize: 19, weight: .bold)
        nameLabel.textColor = .labelColor

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.10.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let versionText = build.isEmpty ? version : "\(version) (\(build))"
        let slogan = L("about.slogan").trimmingCharacters(in: CharacterSet(charactersIn: "。."))
        let versionLabel = NSTextField(
            labelWithString: L("about.version.format", slogan, versionText)
        )
        versionLabel.font = Typography.body()
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.lineBreakMode = .byTruncatingTail
        versionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let statusDot = NSView()
        statusDot.identifier = NSUserInterfaceItemIdentifier("pinbar.about.update.dot")
        statusDot.wantsLayer = true
        statusDot.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
        statusDot.layer?.cornerRadius = 3
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 6).isActive = true

        let statusLabel = NSTextField(labelWithString: L("settings.update.not_checked"))
        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = PBPreviewAppearance.text3(for: NSApp.effectiveAppearance)
        statusLabel.setAccessibilityIdentifier("pinbar.about.update.status")

        let statusRow = NSStackView(views: [statusDot, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 5

        let textStack = NSStackView(views: [nameLabel, versionLabel, statusRow])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setCustomSpacing(5, after: versionLabel)
        hero.addSubview(textStack)

        NSLayoutConstraint.activate([
            appIcon.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 22),
            appIcon.centerYAnchor.constraint(equalTo: hero.centerYAnchor),
            appIcon.widthAnchor.constraint(equalToConstant: 62),
            appIcon.heightAnchor.constraint(equalToConstant: 62),

            textStack.leadingAnchor.constraint(equalTo: appIcon.trailingAnchor, constant: 16),
            textStack.centerYAnchor.constraint(equalTo: hero.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: hero.trailingAnchor, constant: -22)
        ])

        let changelog = PBInformationActionCard(
            symbol: "refresh",
            title: L("about.changelog.title"),
            detail: L("about.changelog.detail"),
            target: self,
            action: #selector(openPreviewChangelog)
        )
        let help = PBInformationActionCard(
            symbol: "help",
            title: L("about.help.title"),
            detail: L("about.help.detail"),
            target: self,
            action: #selector(openPreviewHelp)
        )
        let privacy = PBInformationActionCard(
            symbol: "shield",
            title: L("about.privacy.title"),
            detail: L("about.privacy.detail"),
            target: self,
            action: #selector(openPreviewPrivacy)
        )
        let links = PBInformationEqualRow(views: [changelog, help, privacy])

        let resources = PBInformationSection(title: L("about.resources"), content: links)
        let column = pbInformationColumn([hero, resources])
        column.stack.setCustomSpacing(18, after: hero)
        return column.host
    }


    // MARK: - Pro

    func buildPreviewProPane() -> NSView {
        let banner = PBInformationGradientView()
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.heightAnchor.constraint(equalToConstant: 210).isActive = true

        let titleLabel = NSTextField(labelWithString: L("pro.banner.title"))
        // HTML 基准为 18px；原生使用 18pt。
        titleLabel.font = .systemFont(ofSize: 18, weight: .bold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(titleLabel)

        let descriptionLabel = NSTextField(wrappingLabelWithString: L("pro.banner.description"))
        descriptionLabel.font = .systemFont(ofSize: 11.5)
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.translatesAutoresizingMaskIntoConstraints = false
        descriptionLabel.preferredMaxLayoutWidth = 610
        banner.addSubview(descriptionLabel)

        let learnButton = NSButton(
            title: L("pro.banner.view_spaces"),
            target: self,
            action: #selector(openPreviewSpaces)
        )
        learnButton.setAccessibilityIdentifier("pinbar.pro.open_spaces")
        learnButton.applyPrimaryStyle()
        learnButton.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(learnButton)

        let availabilityLabel = NSTextField(labelWithString: L("pro.banner.availability"))
        availabilityLabel.font = Typography.mini()
        availabilityLabel.textColor = .secondaryLabelColor
        availabilityLabel.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(availabilityLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: banner.topAnchor, constant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: banner.trailingAnchor, constant: -24),

            descriptionLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 7),
            descriptionLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            descriptionLabel.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -24),

            learnButton.topAnchor.constraint(equalTo: descriptionLabel.bottomAnchor, constant: 15),
            learnButton.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),

            availabilityLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            availabilityLabel.trailingAnchor.constraint(lessThanOrEqualTo: banner.trailingAnchor, constant: -24),
            availabilityLabel.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -20)
        ])

        let sync = PBInformationFeatureCard(
            symbol: "refresh",
            title: L("pro.feature.sync.title"),
            detail: L("pro.feature.sync.detail"),
            status: L("pro.planned"),
            accessibilityID: "pinbar.pro.feature.sync"
        )
        let profiles = PBInformationFeatureCard(
            symbol: "shield",
            title: L("pro.feature.profiles.title"),
            detail: L("pro.feature.profiles.detail"),
            status: L("pro.available"),
            isAvailable: true,
            accessibilityID: "pinbar.pro.feature.profiles"
        )
        let workspace = PBInformationFeatureCard(
            symbol: "features",
            title: L("pro.feature.workspace.title"),
            detail: L("pro.feature.workspace.detail"),
            status: L("pro.available"),
            isAvailable: true,
            accessibilityID: "pinbar.pro.feature.workspace"
        )
        let features = PBInformationEqualRow(views: [sync, profiles, workspace])

        let column = pbInformationColumn([banner, features])
        column.stack.setCustomSpacing(16, after: banner)
        return column.host
    }

    // MARK: - Help

    func buildPreviewHelpPane() -> NSView {
        PBInformationHelpView()
    }


    // MARK: - Real actions

    @objc private func openPreviewChangelog() {
        guard let url = URL(string: "https://github.com/g-star1024/PinBar/releases") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openPreviewHelp() {
        showSettings(pane: "help")
    }

    @objc private func openPreviewPrivacy() {
        let alert = NSAlert()
        alert.messageText = L("about.privacy.title")
        alert.informativeText = L("about.privacy.message")
        alert.addButton(withTitle: L("about.privacy.open_settings"))
        alert.addButton(withTitle: L("about.license.view"))
        alert.addButton(withTitle: L("dialog.cancel"))

        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            switch response {
            case .alertFirstButtonReturn:
                self?.showSettings(pane: "privacy")
            case .alertSecondButtonReturn:
                guard let url = URL(string: "https://github.com/g-star1024/PinBar/blob/main/README.md") else { return }
                NSWorkspace.shared.open(url)
            default:
                break
            }
        }

        if let window {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    @objc private func openPreviewSpaces() {
        showSettings(pane: "spaces")
    }
}

// MARK: - Column layout

private func pbInformationColumn(_ views: [NSView]) -> (host: NSView, stack: NSStackView) {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 0
    stack.detachesHiddenViews = true
    stack.translatesAutoresizingMaskIntoConstraints = false

    let host = NSView()
    host.translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(stack)

    for view in views {
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: host.topAnchor),
        stack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        host.bottomAnchor.constraint(greaterThanOrEqualTo: stack.bottomAnchor)
    ])
    return (host, stack)
}

private final class PBInformationSection: NSStackView {
    init(title: String, content: NSView) {
        let label = NSTextField(labelWithString: title)
        label.font = Typography.body(.semibold)
        label.textColor = .secondaryLabelColor

        super.init(frame: .zero)
        addArrangedSubview(label)
        addArrangedSubview(content)
        orientation = .vertical
        alignment = .leading
        spacing = 7
        detachesHiddenViews = true
        translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        content.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class PBInformationEqualRow: NSStackView {
    init(views: [NSView]) {
        super.init(frame: .zero)
        views.forEach { addArrangedSubview($0) }
        orientation = .horizontal
        distribution = .fillEqually
        alignment = .top
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false
        if let first = views.first {
            for view in views.dropFirst() {
                view.heightAnchor.constraint(equalTo: first.heightAnchor).isActive = true
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private func pbInformationCardBackground(_ view: NSView, cornerRadius: CGFloat = SettingsMetrics.cardRadius) {
    view.wantsLayer = true
    view.layer?.cornerRadius = cornerRadius
    view.layer?.cornerCurve = .continuous
    view.layer?.borderWidth = 1
    view.layer?.shadowOpacity = 0
    view.layer?.shadowRadius = 0
    view.layer?.masksToBounds = true
}

private func pbInformationBorderColor() -> CGColor {
    PBPreviewAppearance.line.resolvedCGColor(for: .current)
}

// MARK: - About link cards

private final class PBInformationActionCard: NSControl {
    private let background = DynamicColorView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private var hovering = false

    init(symbol: String, title: String, detail: String, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.target = target
        self.action = action
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)

        background.dynamicBackgroundColor = .controlBackgroundColor
        background.dynamicBorderColor = PBPreviewAppearance.line
        pbInformationCardBackground(background, cornerRadius: 9)
        background.translatesAutoresizingMaskIntoConstraints = false
        addSubview(background)

        iconView.image = PBPreviewIcon.image(symbol)
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        iconView.contentTintColor = ThemeManager.accent
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = Typography.body(.semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        titleLabel.setContentHuggingPriority(.required, for: .vertical)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        detailLabel.stringValue = detail
        detailLabel.font = Typography.mini()
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 0
        detailLabel.preferredMaxLayoutWidth = 180
        detailLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        detailLabel.setContentHuggingPriority(.required, for: .vertical)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: topAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])

        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { self }

    override func layout() {
        super.layout()
        let width = max(80, bounds.width - 28)
        if abs(detailLabel.preferredMaxLayoutWidth - width) > 0.5 {
            detailLabel.preferredMaxLayoutWidth = width
            invalidateIntrinsicContentSize()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        background.dynamicBorderColor = ThemeManager.accent.withDynamicAlphaComponent(0.42)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        background.dynamicBorderColor = NSColor.separatorColor.withDynamicAlphaComponent(0.30)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), let action else { return }
        NSApp.sendAction(action, to: target, from: self)
    }

    override func keyDown(with event: NSEvent) {
        if event.specialKey == .carriageReturn || event.charactersIgnoringModifiers == " " {
            if let action { NSApp.sendAction(action, to: target, from: self) }
        } else {
            super.keyDown(with: event)
        }
    }
}

// MARK: - Pro banner and feature cards

private final class PBInformationGradientView: DynamicColorView {
    private let gradient = CAGradientLayer()
    private var themeToken: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        dynamicBackgroundColor = .clear
        dynamicBorderColor = NSColor(srgbRed: 99 / 255, green: 102 / 255, blue: 241 / 255, alpha: 1)
            .withDynamicAlphaComponent(0.18)
        layer?.masksToBounds = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.insertSublayer(gradient, at: 0)
        updateGradient()
        themeToken = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.updateGradient() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let themeToken { NotificationCenter.default.removeObserver(themeToken) }
    }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGradient()
    }

    private func updateGradient() {
        let accent = ThemeManager.accent
        gradient.colors = [
            accent.withDynamicAlphaComponent(0.12).resolvedCGColor(for: effectiveAppearance),
            NSColor.systemTeal.withDynamicAlphaComponent(0.07).resolvedCGColor(for: effectiveAppearance)
        ]
    }
}

private final class PBInformationFeatureCard: NSView {
    private let detailLabel = NSTextField(wrappingLabelWithString: "")

    init(symbol: String,
         title: String,
         detail: String,
         status: String,
         isAvailable: Bool = false,
         accessibilityID: String? = nil) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        if let accessibilityID {
            setAccessibilityIdentifier(accessibilityID)
        }
        wantsLayer = true
        layer?.cornerRadius = SettingsMetrics.cardRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = PBPreviewAppearance.line.resolvedCGColor(for: effectiveAppearance)
        layer?.backgroundColor = PBPreviewAppearance.surface.resolvedCGColor(for: effectiveAppearance)
        layer?.shadowOpacity = 0

        let icon = NSImageView()
        icon.image = PBPreviewIcon.image(symbol, size: 17)
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = ThemeManager.accent
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)

        let badge = SettingsBadge(text: status, tone: isAvailable ? .accent : .neutral)
        badge.setAccessibilityIdentifier("pinbar.pro.feature.status")
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = Typography.body(.semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        detailLabel.stringValue = detail
        detailLabel.font = Typography.mini()
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        detailLabel.setContentHuggingPriority(.required, for: .vertical)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 132),

            icon.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),

            badge.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            titleLabel.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 5),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let width = max(80, bounds.width - 28)
        if abs(detailLabel.preferredMaxLayoutWidth - width) > 0.5 {
            detailLabel.preferredMaxLayoutWidth = width
            invalidateIntrinsicContentSize()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = PBPreviewAppearance.surface.resolvedCGColor(for: effectiveAppearance)
        layer?.borderColor = PBPreviewAppearance.line.resolvedCGColor(for: effectiveAppearance)
    }
}

// MARK: - Help

private struct PBInformationFAQ {
    let question: String
    let answer: String
    let keywords: String
}

private final class PBInformationHelpView: NSView, NSSearchFieldDelegate {
    private let searchField = NSSearchField()
    private let faqStack = NSStackView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private var rows: [PBInformationFAQRow] = []
    private var guideWindow: NSWindow?

    private let faqs: [PBInformationFAQ] = [
        PBInformationFAQ(
            question: L("help.faq.pin.question"),
            answer: L("help.faq.pin.answer"),
            keywords: L("help.faq.pin.keywords")
        ),
        PBInformationFAQ(
            question: L("help.faq.scripts.question"),
            answer: L("help.faq.scripts.answer"),
            keywords: L("help.faq.scripts.keywords")
        ),
        PBInformationFAQ(
            question: L("help.faq.ai_key.question"),
            answer: L("help.faq.ai_key.answer"),
            keywords: L("help.faq.ai_key.keywords")
        )
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        let searchHost = NSView()
        searchHost.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = L("help.preview.search.placeholder")
        searchField.font = Typography.body()
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.sendsSearchStringImmediately = true
        searchField.setAccessibilityLabel(L("help.preview.search.accessibility"))
        searchField.setAccessibilityIdentifier("pinbar.help.search")
        emptyLabel.setAccessibilityIdentifier("pinbar.help.empty")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchHost.addSubview(searchField)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: searchHost.topAnchor),
            searchField.leadingAnchor.constraint(equalTo: searchHost.leadingAnchor),
            searchField.bottomAnchor.constraint(equalTo: searchHost.bottomAnchor),
            searchField.widthAnchor.constraint(equalToConstant: 420),
            searchField.heightAnchor.constraint(equalToConstant: 38),
            searchField.trailingAnchor.constraint(lessThanOrEqualTo: searchHost.trailingAnchor)
        ])

        let group = DynamicColorView()
        group.dynamicBackgroundColor = .controlBackgroundColor
        group.dynamicBorderColor = PBPreviewAppearance.line
        pbInformationCardBackground(group)
        group.translatesAutoresizingMaskIntoConstraints = false

        faqStack.orientation = .vertical
        faqStack.alignment = .leading
        faqStack.spacing = 0
        faqStack.detachesHiddenViews = true
        faqStack.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(faqStack)

        for (index, faq) in faqs.enumerated() {
            let row = PBInformationFAQRow(faq: faq, showsSeparator: index < faqs.count - 1)
            rows.append(row)
            faqStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: faqStack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            faqStack.topAnchor.constraint(equalTo: group.topAnchor),
            faqStack.leadingAnchor.constraint(equalTo: group.leadingAnchor),
            faqStack.trailingAnchor.constraint(equalTo: group.trailingAnchor),
            faqStack.bottomAnchor.constraint(equalTo: group.bottomAnchor)
        ])

        emptyLabel.font = Typography.caption()
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.stringValue = L("help.preview.empty")
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let topics = PBInformationSection(title: L("help.preview.topics"), content: group)
        let guide = NSButton(
            title: L("help.preview.full_guide"),
            target: self,
            action: #selector(openFullGuide)
        )
        let feedback = NSButton(
            title: L("support.feedback"),
            target: self,
            action: #selector(openFeedback)
        )
        let website = NSButton(
            title: L("support.website"),
            target: self,
            action: #selector(openSupportWebsite)
        )
        [guide, feedback, website].forEach {
            $0.applySubtleStyle()
            $0.translatesAutoresizingMaskIntoConstraints = false
        }
        let supportRow = NSStackView(views: [guide, feedback, website])
        supportRow.orientation = .horizontal
        supportRow.alignment = .centerY
        supportRow.spacing = 8
        supportRow.translatesAutoresizingMaskIntoConstraints = false

        let column = pbInformationColumn([searchHost, topics, emptyLabel, supportRow])
        column.stack.setCustomSpacing(16, after: searchHost)
        column.stack.setCustomSpacing(10, after: topics)
        column.stack.setCustomSpacing(12, after: emptyLabel)
        let stack = column.stack
        let host = column.host
        addSubview(host)

        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: topAnchor),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            emptyLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            supportRow.leadingAnchor.constraint(equalTo: stack.leadingAnchor)
        ])
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field === searchField else { return }
        applyFilter()
    }

    @objc private func searchChanged() {
        applyFilter()
    }

    @objc private func openFullGuide() {
        if let guideWindow {
            guideWindow.makeKeyAndOrderFront(nil)
            return
        }

        let guideView = HelpCenterPane.makeView()
        let viewController = NSViewController()
        viewController.view = guideView
        let window = NSWindow(contentViewController: viewController)
        window.title = LT("HelpCenter", "help.title")
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: 760, height: 560))
        window.minSize = NSSize(width: 560, height: 420)
        window.isReleasedWhenClosed = false
        guideWindow = window
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func openFeedback() {
        guard let url = URL(string: "mailto:itworker-001@out.com?subject=PinBar%20Feedback") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openSupportWebsite() {
        guard let url = URL(string: "https://g-star1024.github.io/PinBar/") else { return }
        NSWorkspace.shared.open(url)
    }

    private func applyFilter() {
        let query = searchField.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
        let terms = query.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        var visibleCount = 0

        for row in rows {
            let matches = terms.isEmpty || terms.allSatisfy { term in
                row.searchableText.contains(term)
            }
            row.isHidden = !matches
            if !terms.isEmpty && matches {
                row.setExpanded(true)
            }
            if matches { visibleCount += 1 }
        }
        emptyLabel.isHidden = visibleCount > 0
    }
}

private final class PBInformationFAQRow: NSView {
    let searchableText: String
    private let answerLabel = NSTextField(wrappingLabelWithString: "")
    private let chevron = NSImageView()
    private let separator = NSView()
    private let contentStack = NSStackView()
    private var expanded = true

    init(faq: PBInformationFAQ, showsSeparator: Bool) {
        searchableText = [faq.question, faq.answer, faq.keywords]
            .joined(separator: "\n")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(faq.question)
        setAccessibilityIdentifier("pinbar.help.faq")
        setAccessibilityValue(L("help.preview.expanded"))

        let question = NSTextField(wrappingLabelWithString: faq.question)
        question.font = Typography.body(.semibold)
        question.textColor = .labelColor
        question.translatesAutoresizingMaskIntoConstraints = false
        question.setContentCompressionResistancePriority(.required, for: .vertical)

        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(question)
        header.addSubview(chevron)

        answerLabel.stringValue = faq.answer
        answerLabel.font = Typography.micro()
        answerLabel.textColor = .secondaryLabelColor
        answerLabel.lineBreakMode = .byWordWrapping
        answerLabel.maximumNumberOfLines = 0
        answerLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        answerLabel.translatesAutoresizingMaskIntoConstraints = false
        answerLabel.isHidden = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 5
        contentStack.detachesHiddenViews = true
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(header)
        contentStack.addArrangedSubview(answerLabel)
        addSubview(contentStack)

        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.separatorColor.withDynamicAlphaComponent(0.20).cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.isHidden = !showsSeparator
        addSubview(separator)

        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),

            header.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            answerLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),

            question.topAnchor.constraint(equalTo: header.topAnchor),
            question.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            question.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            question.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -10),

            chevron.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            chevron.centerYAnchor.constraint(equalTo: question.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),
            chevron.heightAnchor.constraint(equalToConstant: 12),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { self }

    override func layout() {
        super.layout()
        let width = max(80, contentStack.bounds.width)
        if abs(answerLabel.preferredMaxLayoutWidth - width) > 0.5 {
            answerLabel.preferredMaxLayoutWidth = width
            contentStack.invalidateIntrinsicContentSize()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        setExpanded(!expanded)
    }

    override func keyDown(with event: NSEvent) {
        if event.specialKey == .carriageReturn || event.charactersIgnoringModifiers == " " {
            setExpanded(!expanded)
        } else {
            super.keyDown(with: event)
        }
    }

    @objc func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        expanded = value
        answerLabel.isHidden = !value
        chevron.image = NSImage(
            systemSymbolName: value ? "chevron.down" : "chevron.right",
            accessibilityDescription: nil
        )
        setAccessibilityValue(value ? L("help.preview.expanded") : L("help.preview.collapsed"))
        contentStack.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
        superview?.invalidateIntrinsicContentSize()
        superview?.needsLayout = true
    }
}
