import Cocoa

final class AdblockManagerWindowController: NSWindowController {
    static let shared = AdblockManagerWindowController()

    private let blocker = AdBlocker.shared
    private var subscriptionListStack: NSStackView!
    private var domainListStack: NSStackView!
    private var cssListStack: NSStackView!
    private var scriptletListStack: NSStackView!
    private var userRulesFailureRow: NSView!
    private var userRulesFailureLabel: NSTextField!
    private var scriptletNoteRow: NSView!
    private var updateAllButton: NSButton!
    private var updateAllStatusLabel: NSTextField!
    private var subscriptionURLField: NSTextField!
    private var domainField: NSTextField!
    private var cssDomainField: NSTextField!
    private var cssSelectorField: NSTextField!
    private var scriptletDomainField: NSTextField!
    private var scriptletNamePopup: NSPopUpButton!
    private var scriptletPathField: NSTextField!
    private var scriptletValueField: NSTextField!
    private var observers: [NSObjectProtocol] = []

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L("adblock.manager.title")
        window.minSize = NSSize(width: 680, height: 460)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .windowBackgroundColor
        window.center()
        super.init(window: window)
        buildContents()
        reloadAll()

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .adblockStoreDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reloadAll()
        })
        observers.append(center.addObserver(
            forName: .adblockListStatesDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reloadSubscriptions()
            self?.reloadUserRuleStatus()
        })
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func show() {
        reloadAll()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Layout

    private func buildContents() {
        guard let contentView = window?.contentView else { return }

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        contentView.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: contentView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        let documentView = AdblockFlippedContentView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView

        let rootStack = NSStackView()
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = Spacing.l
        documentView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            documentView.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),
            rootStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: Spacing.xl),
            rootStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: Spacing.xl),
            rootStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -Spacing.xl),
            rootStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -Spacing.xl)
        ])

        let subscriptionSection = buildSubscriptionSection()
        let domainSection = buildDomainSection()
        let cssSection = buildCSSSection()
        let scriptletSection = buildScriptletSection()
        for section in [subscriptionSection, domainSection, cssSection, scriptletSection] {
            rootStack.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }
    }

    private func buildSubscriptionSection() -> NSView {
        updateAllButton = NSButton(
            title: L("adblock.manager.update_all"),
            target: self,
            action: #selector(updateAllSubscriptions)
        )
        updateAllButton.applySubtleStyle(font: Typography.caption())
        updateAllButton.controlSize = .small

        updateAllStatusLabel = NSTextField(labelWithString: "")
        updateAllStatusLabel.font = Typography.micro()
        updateAllStatusLabel.textColor = .secondaryLabelColor
        updateAllStatusLabel.lineBreakMode = .byTruncatingTail
        updateAllStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let accessory = NSStackView(views: [updateAllStatusLabel, updateAllButton])
        accessory.orientation = .horizontal
        accessory.spacing = Spacing.m
        accessory.alignment = .centerY

        let card = makeCard()
        subscriptionListStack = card.content
        let outerStack = card.outer

        addSeparator(to: outerStack)

        let urlLabel = makeFieldLabel(L("adblock.manager.subscription_url"))
        subscriptionURLField = makeTextField(
            placeholder: L("adblock.manager.subscription_url.placeholder"),
            accessibilityLabel: L("adblock.manager.subscription_url")
        )
        subscriptionURLField.target = self
        subscriptionURLField.action = #selector(addCustomSubscription)

        let addButton = NSButton(
            title: L("adblock.manager.add_subscription"),
            target: self,
            action: #selector(addCustomSubscription)
        )
        addButton.applySubtleStyle(font: Typography.caption())
        addButton.controlSize = .small

        let form = makeFormRow(views: [urlLabel, subscriptionURLField, addButton])
        outerStack.addArrangedSubview(form)
        form.widthAnchor.constraint(equalTo: outerStack.widthAnchor).isActive = true

        return makeSection(
            title: L("adblock.manager.subscriptions"),
            accessory: accessory,
            card: card.card
        )
    }

    private func buildDomainSection() -> NSView {
        let card = makeCard()
        domainListStack = card.content

        addSeparator(to: card.outer)

        let domainLabel = makeFieldLabel(L("adblock.manager.domain"))
        domainField = makeTextField(
            placeholder: L("adblock.manager.domain.placeholder"),
            accessibilityLabel: L("adblock.manager.domain")
        )
        domainField.target = self
        domainField.action = #selector(addDomainRule)

        let addButton = NSButton(
            title: L("adblock.manager.add"),
            target: self,
            action: #selector(addDomainRule)
        )
        addButton.applySubtleStyle(font: Typography.caption())
        addButton.controlSize = .small

        let form = makeFormRow(views: [domainLabel, domainField, addButton])
        card.outer.addArrangedSubview(form)
        form.widthAnchor.constraint(equalTo: card.outer.widthAnchor).isActive = true

        return makeSection(title: L("adblock.manager.domain_rules"), card: card.card)
    }

    private func buildCSSSection() -> NSView {
        let card = makeCard()
        cssListStack = card.content

        addSeparator(to: card.outer)

        let domainLabel = makeFieldLabel(L("adblock.manager.domain"))
        cssDomainField = makeTextField(
            placeholder: L("adblock.manager.css_domain.placeholder"),
            accessibilityLabel: L("adblock.manager.domain")
        )
        cssDomainField.widthAnchor.constraint(equalToConstant: 160).isActive = true

        let selectorLabel = makeFieldLabel(L("adblock.manager.css_selector"))
        cssSelectorField = makeTextField(
            placeholder: L("adblock.manager.css_selector.placeholder"),
            accessibilityLabel: L("adblock.manager.css_selector")
        )
        cssSelectorField.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        cssSelectorField.target = self
        cssSelectorField.action = #selector(addCSSRule)

        let addButton = NSButton(
            title: L("adblock.manager.add"),
            target: self,
            action: #selector(addCSSRule)
        )
        addButton.applySubtleStyle(font: Typography.caption())
        addButton.controlSize = .small

        let form = makeFormRow(views: [
            domainLabel, cssDomainField, selectorLabel, cssSelectorField, addButton
        ])
        cssDomainField.target = self
        cssDomainField.action = #selector(addCSSRule)
        card.outer.addArrangedSubview(form)
        form.widthAnchor.constraint(equalTo: card.outer.widthAnchor).isActive = true

        userRulesFailureRow = NSView()
        userRulesFailureLabel = NSTextField(wrappingLabelWithString: "")
        userRulesFailureLabel.font = Typography.micro()
        userRulesFailureLabel.textColor = .systemRed
        userRulesFailureLabel.translatesAutoresizingMaskIntoConstraints = false
        userRulesFailureRow.addSubview(userRulesFailureLabel)
        NSLayoutConstraint.activate([
            userRulesFailureLabel.leadingAnchor.constraint(
                equalTo: userRulesFailureRow.leadingAnchor, constant: Spacing.l),
            userRulesFailureLabel.trailingAnchor.constraint(
                equalTo: userRulesFailureRow.trailingAnchor, constant: -Spacing.l),
            userRulesFailureLabel.topAnchor.constraint(
                equalTo: userRulesFailureRow.topAnchor, constant: Spacing.s),
            userRulesFailureLabel.bottomAnchor.constraint(
                equalTo: userRulesFailureRow.bottomAnchor, constant: -Spacing.m)
        ])
        card.outer.addArrangedSubview(userRulesFailureRow)
        userRulesFailureRow.widthAnchor.constraint(equalTo: card.outer.widthAnchor).isActive = true
        userRulesFailureRow.isHidden = true

        return makeSection(title: L("adblock.manager.css_rules"), card: card.card)
    }

    private func buildScriptletSection() -> NSView {
        let card = makeCard()
        scriptletListStack = card.content
        addSeparator(to: card.outer)

        let domainLabel = makeFieldLabel(L("adblock.manager.domain"))
        scriptletDomainField = makeTextField(
            placeholder: L("adblock.manager.css_domain.placeholder"),
            accessibilityLabel: L("adblock.manager.domain")
        )
        scriptletDomainField.widthAnchor.constraint(equalToConstant: 170).isActive = true

        scriptletNamePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        scriptletNamePopup.addItems(withTitles: ["abort-on-property-read", "set-constant"])
        scriptletNamePopup.controlSize = .small
        scriptletNamePopup.target = self
        scriptletNamePopup.action = #selector(scriptletTypeChanged)
        scriptletNamePopup.setAccessibilityLabel(L("adblock.manager.scriptlets"))

        let firstForm = makeFormRow(views: [domainLabel, scriptletDomainField, scriptletNamePopup])
        card.outer.addArrangedSubview(firstForm)
        firstForm.widthAnchor.constraint(equalTo: card.outer.widthAnchor).isActive = true

        scriptletPathField = makeTextField(
            placeholder: "window.property",
            accessibilityLabel: "property path"
        )
        scriptletPathField.widthAnchor.constraint(greaterThanOrEqualToConstant: 230).isActive = true
        scriptletPathField.target = self
        scriptletPathField.action = #selector(addScriptletRule)

        scriptletValueField = makeTextField(
            placeholder: "false / true / null / '' / 123",
            accessibilityLabel: "constant value"
        )
        scriptletValueField.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        scriptletValueField.target = self
        scriptletValueField.action = #selector(addScriptletRule)

        let addButton = NSButton(
            title: L("adblock.manager.add"),
            target: self,
            action: #selector(addScriptletRule)
        )
        addButton.applySubtleStyle(font: Typography.caption())
        addButton.controlSize = .small

        let secondForm = makeFormRow(views: [scriptletPathField, scriptletValueField, addButton])
        card.outer.addArrangedSubview(secondForm)
        secondForm.widthAnchor.constraint(equalTo: card.outer.widthAnchor).isActive = true

        scriptletNoteRow = NSView()
        let noteLabel = NSTextField(wrappingLabelWithString: L("adblock.manager.scriptlet.note"))
        noteLabel.font = Typography.caption()
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        scriptletNoteRow.addSubview(noteLabel)
        NSLayoutConstraint.activate([
            noteLabel.leadingAnchor.constraint(equalTo: scriptletNoteRow.leadingAnchor, constant: Spacing.l),
            noteLabel.trailingAnchor.constraint(equalTo: scriptletNoteRow.trailingAnchor, constant: -Spacing.l),
            noteLabel.topAnchor.constraint(equalTo: scriptletNoteRow.topAnchor, constant: Spacing.m),
            noteLabel.bottomAnchor.constraint(equalTo: scriptletNoteRow.bottomAnchor, constant: -Spacing.m)
        ])
        card.outer.addArrangedSubview(scriptletNoteRow)
        scriptletNoteRow.widthAnchor.constraint(equalTo: card.outer.widthAnchor).isActive = true
        scriptletTypeChanged()
        return makeSection(title: L("adblock.manager.scriptlets"), card: card.card)
    }

    private func makeSection(title: String, accessory: NSView? = nil, card: NSView) -> NSView {
        let header = NSView()
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = Typography.caption(.semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(titleLabel)

        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])

        if let accessory {
            accessory.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(accessory)
            NSLayoutConstraint.activate([
                accessory.trailingAnchor.constraint(equalTo: header.trailingAnchor),
                accessory.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -Spacing.m)
            ])
        } else {
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor).isActive = true
        }

        let section = NSStackView(views: [header, card])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = Spacing.s
        section.detachesHiddenViews = true
        header.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        header.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        card.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        return section
    }

    private func makeCard() -> (card: NSView, outer: NSStackView, content: NSStackView) {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        card.layer?.cornerRadius = Radius.card
        card.layer?.borderWidth = 0.5
        card.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.22).cgColor

        let outer = NSStackView()
        outer.translatesAutoresizingMaskIntoConstraints = false
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 0
        outer.detachesHiddenViews = true
        card.addSubview(outer)
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: card.topAnchor),
            outer.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            outer.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            outer.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        content.detachesHiddenViews = true
        outer.addArrangedSubview(content)
        content.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        return (card, outer, content)
    }

    private func makeFormRow(views: [NSView]) -> NSView {
        let row = NSView()
        let stack = NSStackView(views: views)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Spacing.s
        row.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Spacing.l),
            stack.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -Spacing.l),
            stack.topAnchor.constraint(equalTo: row.topAnchor, constant: Spacing.m),
            stack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -Spacing.m)
        ])
        return row
    }

    private func makeFieldLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = Typography.caption()
        label.textColor = .secondaryLabelColor
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }

    private func makeTextField(placeholder: String, accessibilityLabel: String) -> NSTextField {
        let field = NSTextField()
        field.font = Typography.body()
        field.placeholderString = placeholder
        PBTextFieldCellGeometry.install(on: field)
        field.setAccessibilityLabel(accessibilityLabel)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    private func addSeparator(to stack: NSStackView) {
        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.18).cgColor
        stack.addArrangedSubview(separator)
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        separator.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: Spacing.l).isActive = true
        separator.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -Spacing.l).isActive = true
    }

    // MARK: - Reload

    private func reloadAll() {
        reloadSubscriptions()
        reloadDomainRules()
        reloadCSSRules()
        reloadScriptletRules()
        reloadUserRuleStatus()
    }

    private func reloadUserRuleStatus() {
        guard let row = userRulesFailureRow, let label = userRulesFailureLabel else { return }
        if let reason = blocker.userRulesFailureReason {
            label.stringValue = L("adblock.manager.state.failure", reason)
            row.isHidden = false
        } else {
            label.stringValue = ""
            row.isHidden = true
        }
    }

    private func reloadSubscriptions() {
        guard let stack = subscriptionListStack else { return }
        removeAllArrangedSubviews(stack)
        let subscriptions = blocker.subscriptions
        guard !subscriptions.isEmpty else {
            addEmptyRow(L("adblock.manager.subscriptions.empty"), to: stack)
            return
        }

        for (index, subscription) in subscriptions.enumerated() {
            let row = SubscriptionRowView()
            row.configure(
                subscription: subscription,
                state: blocker.listState(forListID: subscription.id),
                dateFormatter: Self.dateFormatter
            )
            row.onToggle = { [weak self] enabled in
                self?.blocker.setSubscriptionEnabled(enabled, id: subscription.id)
            }
            row.onUpdate = { [weak self] in
                self?.updateSubscription(id: subscription.id)
            }
            row.onDelete = { [weak self] in
                self?.confirmDeleteSubscription(subscription)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if index < subscriptions.count - 1 {
                addRowSeparator(to: stack)
            }
        }
        refreshUpdateAllButton()
    }

    private func refreshUpdateAllButton() {
        let hasEnabledSubscription = blocker.subscriptions.contains { $0.isEnabled }
        let isUpdating = blocker.subscriptions.contains {
            blocker.listState(forListID: $0.id)?.isUpdating == true
        }
        updateAllButton.isEnabled = hasEnabledSubscription && !isUpdating
    }

    private func reloadDomainRules() {
        guard let stack = domainListStack else { return }
        removeAllArrangedSubviews(stack)
        let rules = blocker.userDomainRules
        guard !rules.isEmpty else {
            addEmptyRow(L("adblock.manager.domain_rules.empty"), to: stack)
            return
        }

        for (index, rule) in rules.enumerated() {
            let row = UserRuleRowView(showsSelector: false)
            row.configure(domain: rule.domain, selector: nil, enabled: rule.isEnabled)
            row.setAccessibilityLabels(
                toggle: L("adblock.manager.accessibility.domain_rule", rule.domain),
                delete: L("adblock.manager.accessibility.delete_domain", rule.domain)
            )
            row.onToggle = { [weak self] enabled in
                self?.blocker.setDomainRuleEnabled(enabled, id: rule.id)
            }
            row.onDelete = { [weak self] in
                self?.blocker.removeDomainRule(id: rule.id)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if index < rules.count - 1 {
                addRowSeparator(to: stack)
            }
        }
    }

    private func reloadCSSRules() {
        guard let stack = cssListStack else { return }
        removeAllArrangedSubviews(stack)
        let rules = blocker.userCSSRules
        guard !rules.isEmpty else {
            addEmptyRow(L("adblock.manager.css_rules.empty"), to: stack)
            return
        }

        for (index, rule) in rules.enumerated() {
            let row = UserRuleRowView(showsSelector: true)
            row.configure(domain: rule.domain, selector: rule.selector, enabled: rule.isEnabled)
            row.setAccessibilityLabels(
                toggle: L("adblock.manager.accessibility.css_rule", rule.domain, rule.selector),
                delete: L("adblock.manager.accessibility.delete_css", rule.domain, rule.selector)
            )
            row.onToggle = { [weak self] enabled in
                self?.blocker.setCSSRuleEnabled(enabled, id: rule.id)
            }
            row.onDelete = { [weak self] in
                self?.blocker.removeCSSRule(id: rule.id)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if index < rules.count - 1 {
                addRowSeparator(to: stack)
            }
        }
    }

    private func reloadScriptletRules() {
        guard let stack = scriptletListStack else { return }
        removeAllArrangedSubviews(stack)
        let rules = blocker.userScriptletRules
        if rules.isEmpty {
            addEmptyRow(L("adblock.manager.scriptlet.note"), to: stack)
            scriptletNoteRow.isHidden = true
            return
        }
        scriptletNoteRow.isHidden = false

        for (index, rule) in rules.enumerated() {
            let row = UserRuleRowView(showsSelector: true)
            let summary = "\(rule.name)(\(rule.arguments.joined(separator: ", ")))"
            row.configure(domain: rule.domain, selector: summary, enabled: rule.isEnabled)
            row.setAccessibilityLabels(
                toggle: L("adblock.manager.accessibility.domain_rule", "\(rule.domain) \(rule.name)"),
                delete: L("adblock.manager.accessibility.delete_domain", "\(rule.domain) \(rule.name)")
            )
            row.onToggle = { [weak self] enabled in
                self?.blocker.setScriptletRuleEnabled(enabled, id: rule.id)
            }
            row.onDelete = { [weak self] in
                self?.blocker.removeScriptletRule(id: rule.id)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if index < rules.count - 1 {
                addRowSeparator(to: stack)
            }
        }
    }

    @objc private func scriptletTypeChanged() {
        let isSetConstant = scriptletNamePopup.titleOfSelectedItem == "set-constant"
        scriptletValueField.isHidden = !isSetConstant
    }

    private func addEmptyRow(_ text: String, to stack: NSStackView) {
        let row = NSView()
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = Typography.caption()
        label.textColor = .tertiaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Spacing.l),
            label.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -Spacing.l),
            label.topAnchor.constraint(equalTo: row.topAnchor, constant: Spacing.m),
            label.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -Spacing.m)
        ])
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func addRowSeparator(to stack: NSStackView) {
        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.12).cgColor
        stack.addArrangedSubview(separator)
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        separator.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: Spacing.l).isActive = true
        separator.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -Spacing.l).isActive = true
    }

    private func removeAllArrangedSubviews(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    // MARK: - Actions

    @objc private func addCustomSubscription() {
        do {
            let subscription = try blocker.addCustomSubscription(
                urlString: subscriptionURLField.stringValue
            )
            subscriptionURLField.stringValue = ""
            reloadSubscriptions()
            updateSubscription(id: subscription.id)
        } catch {
            presentOperationError(error)
        }
    }

    @objc private func updateAllSubscriptions() {
        updateAllButton.isEnabled = false
        updateAllStatusLabel.stringValue = L("adblock.manager.updating_all")
        blocker.updateAllNow { [weak self] result in
            guard let self else { return }
            self.refreshUpdateAllButton()
            if result.failedIDs.isEmpty {
                self.updateAllStatusLabel.stringValue = result.updatedIDs.isEmpty
                    ? L("adblock.manager.update_all.empty")
                    : L("adblock.manager.update_all.success", result.updatedIDs.count)
            } else {
                self.updateAllStatusLabel.stringValue = L(
                    "adblock.manager.update_all.partial",
                    result.updatedIDs.count,
                    result.failedIDs.count
                )
            }
            self.reloadSubscriptions()
        }
    }

    private func updateSubscription(id: String) {
        blocker.updateSubscriptionNow(id: id) { _ in }
    }

    private func confirmDeleteSubscription(_ subscription: AdblockSubscription) {
        let alert = NSAlert()
        alert.messageText = L("adblock.manager.delete_subscription.title", subscription.name)
        alert.informativeText = L("adblock.manager.delete_subscription.message")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("adblock.manager.delete"))
        alert.addButton(withTitle: L("dialog.cancel"))

        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            do {
                try self?.blocker.removeCustomSubscription(id: subscription.id)
            } catch {
                self?.presentOperationError(error)
            }
        }
    }

    @objc private func addDomainRule() {
        do {
            _ = try blocker.addDomainRule(domainField.stringValue)
            domainField.stringValue = ""
            reloadDomainRules()
        } catch {
            presentOperationError(error)
        }
    }

    @objc private func addCSSRule() {
        do {
            _ = try blocker.addCSSRule(host: cssDomainField.stringValue, selector: cssSelectorField.stringValue)
            cssSelectorField.stringValue = ""
            window?.makeFirstResponder(cssSelectorField)
            reloadCSSRules()
        } catch {
            presentOperationError(error)
        }
    }

    @objc private func addScriptletRule() {
        guard let name = scriptletNamePopup.titleOfSelectedItem else { return }
        var arguments = [scriptletPathField.stringValue]
        if name == "set-constant" {
            arguments.append(scriptletValueField.stringValue)
        }
        do {
            _ = try blocker.addScriptletRule(
                domain: scriptletDomainField.stringValue,
                name: name,
                arguments: arguments
            )
            scriptletPathField.stringValue = ""
            scriptletValueField.stringValue = ""
            window?.makeFirstResponder(scriptletPathField)
            reloadScriptletRules()
        } catch {
            presentOperationError(error)
        }
    }

    private func presentOperationError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L("adblock.manager.error.title")
        alert.informativeText = localizedErrorMessage(error)
        alert.addButton(withTitle: L("dialog.ok"))
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func localizedErrorMessage(_ error: Error) -> String {
        if let error = error as? AdblockError {
            switch error {
            case .invalidURL:
                return L("adblock.manager.error.invalid_url")
            case .duplicateSubscription:
                return L("adblock.manager.error.duplicate_subscription")
            case .listNotFound:
                return L("adblock.manager.error.list_not_found")
            case .builtInCannotRemove:
                return L("adblock.manager.error.built_in_subscription")
            case .invalidDomain:
                return L("adblock.manager.error.invalid_domain")
            case .invalidSelector:
                return L("adblock.manager.error.invalid_selector")
            default:
                break
            }
        }
        return L("adblock.manager.error.generic", error.localizedDescription)
    }
}

private final class AdblockFlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

private final class SubscriptionRowView: NSView {
    var onToggle: ((Bool) -> Void)?
    var onUpdate: (() -> Void)?
    var onDelete: (() -> Void)?

    private let enableSwitch = NSSwitch()
    private let nameLabel = NSTextField(labelWithString: "")
    private let kindLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let updateButton = NSButton()
    private let deleteButton = NSButton()
    private let urlLabel = NSTextField(labelWithString: "")
    private let timesLabel = NSTextField(labelWithString: "")
    private let countsLabel = NSTextField(labelWithString: "")
    private let failureLabel = NSTextField(labelWithString: "")
    private var columnStack: NSStackView!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = Typography.body(.medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        kindLabel.font = Typography.mini()
        kindLabel.textColor = .secondaryLabelColor
        kindLabel.setContentHuggingPriority(.required, for: .horizontal)

        spinner.controlSize = .small
        spinner.style = .spinning
        spinner.isIndeterminate = true
        spinner.setContentHuggingPriority(.required, for: .horizontal)

        updateButton.title = L("adblock.manager.update")
        updateButton.applySubtleStyle(font: Typography.caption())
        updateButton.controlSize = .small
        updateButton.target = self
        updateButton.action = #selector(updateTapped)
        updateButton.setContentHuggingPriority(.required, for: .horizontal)

        deleteButton.title = L("adblock.manager.delete")
        deleteButton.applySubtleStyle(font: Typography.caption())
        deleteButton.controlSize = .small
        deleteButton.target = self
        deleteButton.action = #selector(deleteTapped)
        deleteButton.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let topStack = NSStackView(views: [
            enableSwitch, nameLabel, kindLabel, spacer, spinner, updateButton, deleteButton
        ])
        topStack.orientation = .horizontal
        topStack.alignment = .centerY
        topStack.spacing = Spacing.s
        topStack.detachesHiddenViews = true

        configureDetailLabel(urlLabel, size: 10.5, color: .secondaryLabelColor)
        urlLabel.lineBreakMode = .byTruncatingMiddle
        configureDetailLabel(timesLabel, size: 10.5, color: .secondaryLabelColor)
        configureDetailLabel(countsLabel, size: 10.5, color: .secondaryLabelColor)
        configureDetailLabel(failureLabel, size: 10.5, color: .systemRed)
        failureLabel.maximumNumberOfLines = 3
        failureLabel.lineBreakMode = .byTruncatingTail
        failureLabel.usesSingleLineMode = false
        failureLabel.cell?.wraps = true
        failureLabel.cell?.isScrollable = false
        failureLabel.cell?.truncatesLastVisibleLine = true
        failureLabel.isHidden = true

        columnStack = NSStackView(views: [
            topStack, urlLabel, timesLabel, countsLabel, failureLabel
        ])
        columnStack.translatesAutoresizingMaskIntoConstraints = false
        columnStack.orientation = .vertical
        columnStack.alignment = .leading
        columnStack.spacing = Spacing.xs
        columnStack.detachesHiddenViews = true
        addSubview(columnStack)

        NSLayoutConstraint.activate([
            columnStack.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.m),
            columnStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.l),
            columnStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.l),
            columnStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.m),
            topStack.widthAnchor.constraint(equalTo: columnStack.widthAnchor),
            urlLabel.widthAnchor.constraint(equalTo: columnStack.widthAnchor),
            timesLabel.widthAnchor.constraint(equalTo: columnStack.widthAnchor),
            countsLabel.widthAnchor.constraint(equalTo: columnStack.widthAnchor),
            failureLabel.widthAnchor.constraint(equalTo: columnStack.widthAnchor)
        ])

        enableSwitch.target = self
        enableSwitch.action = #selector(toggleEnabled)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureDetailLabel(_ label: NSTextField, size: CGFloat, color: NSColor) {
        label.font = .systemFont(ofSize: size)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func configure(subscription: AdblockSubscription, state: AdblockListState?, dateFormatter: DateFormatter) {
        nameLabel.stringValue = subscription.name
        nameLabel.toolTip = subscription.name
        kindLabel.stringValue = subscription.isBuiltIn
            ? L("adblock.manager.built_in")
            : L("adblock.manager.custom")
        urlLabel.stringValue = subscription.urlString
        urlLabel.toolTip = subscription.urlString
        enableSwitch.state = subscription.isEnabled ? .on : .off
        enableSwitch.setAccessibilityLabel(
            L("adblock.manager.accessibility.subscription", subscription.name)
        )
        updateButton.toolTip = L("adblock.manager.accessibility.update_subscription", subscription.name)
        deleteButton.toolTip = L("adblock.manager.accessibility.delete_subscription", subscription.name)
        deleteButton.isHidden = subscription.isBuiltIn

        let never = L("adblock.manager.never")
        let success = state?.lastSuccessAt.map { dateFormatter.string(from: $0) } ?? never
        let attempt = state?.lastAttemptAt.map { dateFormatter.string(from: $0) } ?? never
        timesLabel.stringValue = L("adblock.manager.state.times", success, attempt)
        timesLabel.toolTip = timesLabel.stringValue

        let ruleCount = state?.ruleCount.map(String.init) ?? L("adblock.manager.unknown")
        let version: String
        if let stateVersion = state?.version, !stateVersion.isEmpty {
            version = stateVersion
        } else {
            version = L("adblock.manager.none")
        }
        countsLabel.stringValue = L("adblock.manager.state.counts", ruleCount, version)
        countsLabel.toolTip = countsLabel.stringValue

        let failure = state?.lastFailureReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        failureLabel.isHidden = failure.isEmpty
        if !failure.isEmpty {
            failureLabel.stringValue = L("adblock.manager.state.failure", failure)
            failureLabel.toolTip = failure
        } else {
            failureLabel.stringValue = ""
            failureLabel.toolTip = nil
        }

        let isUpdating = state?.isUpdating == true
        updateButton.isEnabled = !isUpdating
        spinner.isHidden = !isUpdating
        if isUpdating {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
    }

    override func layout() {
        super.layout()
        let width = columnStack.bounds.width
        if failureLabel.preferredMaxLayoutWidth != width {
            failureLabel.preferredMaxLayoutWidth = width
        }
    }

    @objc private func toggleEnabled() {
        onToggle?(enableSwitch.state == .on)
    }

    @objc private func updateTapped() {
        onUpdate?()
    }

    @objc private func deleteTapped() {
        onDelete?()
    }
}

private final class UserRuleRowView: NSView {
    var onToggle: ((Bool) -> Void)?
    var onDelete: (() -> Void)?

    private let enableSwitch = NSSwitch()
    private let titleLabel = NSTextField(labelWithString: "")
    private let selectorLabel = NSTextField(labelWithString: "")
    private let deleteButton = NSButton()

    init(showsSelector: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 11.5)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        selectorLabel.font = .monospacedSystemFont(ofSize: Typography.micro, weight: .regular)
        selectorLabel.textColor = .secondaryLabelColor
        selectorLabel.lineBreakMode = .byTruncatingMiddle
        selectorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        selectorLabel.isHidden = !showsSelector

        deleteButton.title = L("adblock.manager.delete")
        deleteButton.applySubtleStyle(font: Typography.caption())
        deleteButton.controlSize = .small
        deleteButton.target = self
        deleteButton.action = #selector(deleteTapped)
        deleteButton.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let topStack = NSStackView(views: [enableSwitch, titleLabel, spacer, deleteButton])
        topStack.orientation = .horizontal
        topStack.alignment = .centerY
        topStack.spacing = Spacing.s

        let column = NSStackView(views: [topStack, selectorLabel])
        column.translatesAutoresizingMaskIntoConstraints = false
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Spacing.xs
        column.detachesHiddenViews = true
        addSubview(column)

        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.s),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.l),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.l),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.s),
            topStack.widthAnchor.constraint(equalTo: column.widthAnchor),
            selectorLabel.widthAnchor.constraint(equalTo: column.widthAnchor)
        ])

        enableSwitch.target = self
        enableSwitch.action = #selector(toggleEnabled)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(domain: String, selector: String?, enabled: Bool) {
        titleLabel.stringValue = domain
        titleLabel.toolTip = domain
        selectorLabel.stringValue = selector ?? ""
        selectorLabel.toolTip = selector
        enableSwitch.state = enabled ? .on : .off
    }

    func setAccessibilityLabels(toggle: String, delete: String) {
        enableSwitch.setAccessibilityLabel(toggle)
        deleteButton.setAccessibilityLabel(delete)
        deleteButton.toolTip = delete
    }

    @objc private func toggleEnabled() {
        onToggle?(enableSwitch.state == .on)
    }

    @objc private func deleteTapped() {
        onDelete?()
    }
}

extension SettingsWindowController {
    @objc func showAdblockManager() {
        AdblockManagerWindowController.shared.show()
    }
}
