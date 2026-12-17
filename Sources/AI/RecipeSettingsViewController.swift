import AppKit

final class RecipeSettingsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onReplay: ((AIRecipe) -> Void)?

    private let store: AIRecipeStore
    private let checkpointStore: AICheckpointStore
    private let scheduleStore: AIRecipeScheduleStore
    private var recipes: [AIRecipe] = []
    private let tableView = NSTableView()
    private let statusLabel = NSTextField(labelWithString: "")

    init(store: AIRecipeStore = .shared, checkpointStore: AICheckpointStore = .shared,
         scheduleStore: AIRecipeScheduleStore = .shared) {
        self.store = store
        self.checkpointStore = checkpointStore
        self.scheduleStore = scheduleStore
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 560))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("ai.recipe.settings.title")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -20)
        ])
        stack.addArrangedSubview(label(L("ai.recipe.settings.hint"), secondary: true))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("recipe"))
        column.width = 680
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 58
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.widthAnchor.constraint(equalToConstant: 700).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 330).isActive = true
        stack.addArrangedSubview(scroll)

        let close = button(L("ai.recipe.close"), action: #selector(closeToolWindow))
        close.keyEquivalent = "\u{1b}"
        close.setAccessibilityIdentifier("ai.recipe.close")
        stack.addArrangedSubview(row(
            button(L("ai.recipe.new"), action: #selector(newRecipe)),
            button(L("ai.recipe.replay"), action: #selector(replaySelected)),
            button(L("ai.recipe.schedule"), action: #selector(scheduleSelected)),
            button(L("ai.recipe.checkpoints"), action: #selector(showCheckpoints)),
            button(L("ai.recipe.delete"), action: #selector(deleteSelected)),
            close
        ))
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(statusLabel)
        reload()
    }

    @objc private func closeToolWindow() {
        AIToolWindowPresenter.dismiss(self)
    }

    private func reload() {
        recipes = store.all()
        tableView.reloadData()
        statusLabel.stringValue = String(format: L("ai.recipe.count"), recipes.count)
    }

    private func selectedRecipe() -> AIRecipe? {
        let row = tableView.selectedRow
        guard recipes.indices.contains(row) else { return nil }
        return recipes[row]
    }

    func numberOfRows(in tableView: NSTableView) -> Int { recipes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("recipe-cell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 680, height: 56))
            cell.identifier = id
            let title = NSTextField(labelWithString: "")
            title.font = .boldSystemFont(ofSize: 13)
            let detail = NSTextField(wrappingLabelWithString: "")
            detail.font = .systemFont(ofSize: 10)
            detail.textColor = .secondaryLabelColor
            let stack = NSStackView(views: [title, detail])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 3
            stack.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            cell.textField = title
        }
        let recipe = recipes[row]
        cell.textField?.stringValue = recipe.title
        if let stack = cell.subviews.first(where: { $0 is NSStackView }) as? NSStackView,
           stack.arrangedSubviews.count > 1,
           let detail = stack.arrangedSubviews[1] as? NSTextField {
            detail.stringValue = String(format: L("ai.recipe.detail"),
                                        recipe.steps.count,
                                        recipe.allowedDomains.sorted().joined(separator: ", "),
                                        recipe.allowedTools.sorted().joined(separator: ", "))
        }
        return cell
    }

    @objc private func newRecipe() {
        beginNewRecipe()
    }

    func beginNewRecipe(goal: String = "", domains: Set<String> = [], tools: Set<String> = []) {
        let editor = RecipeEditorViewController(goal: goal, domains: domains, tools: tools) { [weak self] draft, editor in
            guard let self else { return }
            do {
                try self.store.save(draft)
                editor.dismiss(nil)
                self.reload()
            } catch {
                editor.showSaveError(error.localizedDescription)
            }
        }
        presentAsSheet(editor)
    }

    @objc private func replaySelected() {
        guard let recipe = selectedRecipe() else { return }
        let alert = NSAlert()
        alert.messageText = L("ai.recipe.replay_confirm_title")
        alert.informativeText = L("ai.recipe.replay_confirm_message")
        alert.addButton(withTitle: L("ai.recipe.replay_start"))
        alert.addButton(withTitle: L("ai.recipe.cancel"))
        alert.beginSheetModal(for: view.window!) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.onReplay?(recipe)
            self?.closeToolWindow()
        }
    }

    @objc private func deleteSelected() {
        guard let recipe = selectedRecipe() else { return }
        try? scheduleStore.disable(recipeID: recipe.id)
        try? store.delete(id: recipe.id)
        reload()
    }

    @objc private func scheduleSelected() {
        guard let recipe = selectedRecipe() else { return }
        let alert = NSAlert()
        alert.messageText = L("ai.recipe.schedule.title")
        alert.informativeText = L("ai.recipe.schedule.message")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        let existing = scheduleStore.schedule(for: recipe.id)
        for minutes in AIRecipeScheduleStore.allowedIntervals {
            popup.addItem(withTitle: String(format: L("ai.recipe.schedule.interval"), minutes))
            popup.lastItem?.tag = minutes
        }
        if let existing { popup.selectItem(withTag: existing.intervalMinutes) }
        alert.accessoryView = popup
        alert.addButton(withTitle: L("ai.recipe.schedule.enable"))
        alert.addButton(withTitle: L("ai.recipe.schedule.disable"))
        alert.addButton(withTitle: L("ai.recipe.cancel"))
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            let minutes = popup.selectedTag()
            do {
                try scheduleStore.setSchedule(recipeID: recipe.id, intervalMinutes: minutes, enabled: true)
                statusLabel.stringValue = L("ai.recipe.schedule.enabled")
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        } else if response == .alertSecondButtonReturn {
            try? scheduleStore.disable(recipeID: recipe.id)
            statusLabel.stringValue = L("ai.recipe.schedule.disabled")
        }
    }

    @objc private func showCheckpoints() {
        let items = checkpointStore.recent()
        let text = items.prefix(80).map {
            "\($0.date) · \($0.toolName ?? $0.title) · \($0.outcome) · round \($0.stepIndex)"
        }.joined(separator: "\n")
        let alert = NSAlert()
        alert.messageText = L("ai.recipe.checkpoints.title")
        alert.informativeText = text.isEmpty ? L("ai.recipe.checkpoints.empty") : text
        alert.addButton(withTitle: L("ai.recipe.close"))
        alert.runModal()
    }

    private func label(_ text: String, secondary: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.preferredMaxLayoutWidth = 700
        return field
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    private func row(_ views: NSView...) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 8
        return stack
    }
}

final class ModelRoutingViewController: NSViewController {
    private let profiles: [AIProviderProfile]
    private let economy = NSPopUpButton()
    private let strong = NSPopUpButton()
    private let vision = NSPopUpButton()
    private let rounds = NSTextField()
    private let seconds = NSTextField()
    private let inputTokens = NSTextField()
    private let outputTokens = NSTextField()
    private let pricingProfile = NSPopUpButton()
    private let inputPrice = NSTextField()
    private let outputPrice = NSTextField()
    private let costCap = NSTextField()

    init(profiles: [AIProviderProfile]) {
        self.profiles = profiles
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 560)) }

    override func viewDidLoad() {
        super.viewDidLoad()
        let policy = AIModelRoutingStore.load()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.documentView = stack
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor, constant: -20),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            footer.heightAnchor.constraint(equalToConstant: 24)
        ])
        let hint = NSTextField(wrappingLabelWithString: L("ai.routing.hint"))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 470
        stack.addArrangedSubview(hint)
        configure(economy, selected: policy.economyProfileID)
        configure(strong, selected: policy.strongProfileID)
        configure(vision, selected: policy.visionProfileID)
        stack.addArrangedSubview(row(L("ai.routing.economy"), economy))
        stack.addArrangedSubview(row(L("ai.routing.strong"), strong))
        stack.addArrangedSubview(row(L("ai.routing.vision"), vision))

        let budget = AITaskBudgetStore.load()
        let budgetTitle = NSTextField(labelWithString: L("ai.budget.settings.title"))
        budgetTitle.font = .boldSystemFont(ofSize: 12)
        stack.addArrangedSubview(budgetTitle)
        rounds.stringValue = String(budget.maxRounds)
        seconds.stringValue = String(Int(budget.maxSeconds))
        inputTokens.stringValue = String(budget.maxInputTokens)
        outputTokens.stringValue = String(budget.maxOutputTokens)
        stack.addArrangedSubview(row(L("ai.budget.settings.rounds"), rounds))
        stack.addArrangedSubview(row(L("ai.budget.settings.seconds"), seconds))
        stack.addArrangedSubview(row(L("ai.budget.settings.input"), inputTokens))
        stack.addArrangedSubview(row(L("ai.budget.settings.output"), outputTokens))
        let budgetHint = NSTextField(wrappingLabelWithString: L("ai.budget.settings.hint"))
        budgetHint.font = .systemFont(ofSize: 10)
        budgetHint.textColor = .secondaryLabelColor
        budgetHint.preferredMaxLayoutWidth = 480
        stack.addArrangedSubview(budgetHint)

        let pricingTitle = NSTextField(labelWithString: L("ai.budget.pricing.title"))
        pricingTitle.font = .boldSystemFont(ofSize: 12)
        stack.addArrangedSubview(pricingTitle)
        configure(pricingProfile, selected: nil)
        pricingProfile.removeItem(at: 0)
        pricingProfile.target = self
        pricingProfile.action = #selector(pricingProfileChanged)
        stack.addArrangedSubview(row(L("ai.budget.pricing.profile"), pricingProfile))
        let prices = AIModelPricingStore.load()
        if let profile = profiles.first {
            pricingProfile.selectItem(at: 0)
            let price = prices[profile.id.uuidString]
            inputPrice.stringValue = price.map { String($0.inputPerMillion) } ?? ""
            outputPrice.stringValue = price.map { String($0.outputPerMillion) } ?? ""
        }
        inputPrice.placeholderString = "0.00"
        outputPrice.placeholderString = "0.00"
        costCap.placeholderString = L("ai.budget.pricing.cost_placeholder")
        costCap.stringValue = budget.maxEstimatedCost.map { String($0) } ?? ""
        stack.addArrangedSubview(row(L("ai.budget.pricing.input"), inputPrice))
        stack.addArrangedSubview(row(L("ai.budget.pricing.output"), outputPrice))
        stack.addArrangedSubview(row(L("ai.budget.pricing.cap"), costCap))

        let cancel = NSButton(title: L("ai.recipe.cancel"), target: self,
                              action: #selector(cancelEditing))
        cancel.keyEquivalent = "\u{1b}"
        cancel.setAccessibilityIdentifier("ai.routing.cancel")
        let save = NSButton(title: L("ai.routing.save"), target: self, action: #selector(save))
        footer.addArrangedSubview(cancel)
        footer.addArrangedSubview(save)
    }

    private func configure(_ button: NSPopUpButton, selected: UUID?) {
        button.addItem(withTitle: L("ai.routing.fallback"))
        for profile in profiles {
            button.addItem(withTitle: "\(profile.name) · \(profile.model)")
            button.lastItem?.representedObject = profile.id.uuidString
            if profile.id == selected { button.select(button.lastItem!) }
        }
        button.widthAnchor.constraint(equalToConstant: 340).isActive = true
    }

    private func selectedID(_ button: NSPopUpButton) -> UUID? {
        guard let value = button.selectedItem?.representedObject as? String else { return nil }
        return UUID(uuidString: value)
    }

    @objc private func pricingProfileChanged() {
        guard let id = selectedID(pricingProfile),
              let price = AIModelPricingStore.load()[id.uuidString] else {
            inputPrice.stringValue = ""
            outputPrice.stringValue = ""
            return
        }
        inputPrice.stringValue = String(price.inputPerMillion)
        outputPrice.stringValue = String(price.outputPerMillion)
    }

    @objc private func save() {
        AIModelRoutingStore.save(AIModelRoutingPolicy(economyProfileID: selectedID(economy),
                                                      strongProfileID: selectedID(strong),
                                                      visionProfileID: selectedID(vision)))
        let cap = Double(costCap.stringValue.replacingOccurrences(of: ",", with: "."))
        AITaskBudgetStore.save(AITaskBudget(maxRounds: Int(rounds.stringValue) ?? 12,
                                            maxSeconds: TimeInterval(seconds.stringValue) ?? 300,
                                            maxInputTokens: Int(inputTokens.stringValue) ?? 250_000,
                                            maxOutputTokens: Int(outputTokens.stringValue) ?? 40_000,
                                            maxEstimatedCost: cap))
        var prices = AIModelPricingStore.load()
        if let id = selectedID(pricingProfile) {
            let input = Double(inputPrice.stringValue.replacingOccurrences(of: ",", with: "."))
            let output = Double(outputPrice.stringValue.replacingOccurrences(of: ",", with: "."))
            if let input, let output, input >= 0, output >= 0,
               input.isFinite, output.isFinite {
                prices[id.uuidString] = AIModelPricing(inputPerMillion: input, outputPerMillion: output)
            } else {
                prices.removeValue(forKey: id.uuidString)
            }
            AIModelPricingStore.save(prices)
        }
        AIToolWindowPresenter.dismiss(self)
    }

    @objc private func cancelEditing() {
        AIToolWindowPresenter.dismiss(self)
    }

    private func row(_ title: String, _ button: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 100).isActive = true
        return NSStackView(views: [label, button])
    }
}

private final class RecipeEditorViewController: NSViewController {
    private let initialGoal: String
    private let initialDomains: Set<String>
    private let initialTools: Set<String>
    private let titleField = NSTextField()
    private let domainsField = NSTextField()
    private let toolsField = NSTextField()
    private let goalView = NSTextView()
    private let stepsView = NSTextView()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let completion: (AIRecipe, RecipeEditorViewController) -> Void

    init(goal: String = "", domains: Set<String> = [], tools: Set<String> = [],
         completion: @escaping (AIRecipe, RecipeEditorViewController) -> Void) {
        initialGoal = goal
        initialDomains = domains
        initialTools = tools
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 540)) }

    override func viewDidLoad() {
        super.viewDidLoad()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18)
        ])
        titleField.placeholderString = L("ai.recipe.editor.title")
        domainsField.placeholderString = "example.com, docs.example.com"
        toolsField.placeholderString = "browser_snapshot, browser_read_page, browser_act"
        for field in [titleField, domainsField, toolsField] {
            field.widthAnchor.constraint(equalToConstant: 570).isActive = true
            stack.addArrangedSubview(field)
        }
        domainsField.stringValue = initialDomains.sorted().joined(separator: ", ")
        toolsField.stringValue = initialTools.sorted().joined(separator: ", ")
        goalView.string = initialGoal
        stepsView.string = ""
        for (text, height) in [(goalView, CGFloat(70)), (stepsView, CGFloat(220))] {
            let scroll = NSScrollView()
            scroll.documentView = text
            scroll.hasVerticalScroller = true
            scroll.widthAnchor.constraint(equalToConstant: 570).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
            text.isVerticallyResizable = true
            text.isHorizontallyResizable = false
            text.font = .systemFont(ofSize: 12)
            stack.addArrangedSubview(scroll)
        }
        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.preferredMaxLayoutWidth = 570
        errorLabel.isHidden = true
        stack.addArrangedSubview(errorLabel)
        let save = NSButton(title: L("ai.recipe.save"), target: self, action: #selector(save))
        let cancel = NSButton(title: L("ai.recipe.cancel"), target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        cancel.setAccessibilityIdentifier("ai.recipe.editor.cancel")
        stack.addArrangedSubview(NSStackView(views: [save, cancel]))
    }

    @objc private func save() {
        let now = Date()
        let steps = stepsView.string.split(separator: "\n").enumerated().map { index, line in
            AIRecipeStep(id: UUID(), title: String(format: L("ai.recipe.step_number"), index + 1),
                         toolName: nil, instruction: String(line), requiresApproval: true,
                         verification: nil)
        }
        let tools = Set(toolsField.stringValue.split { $0 == "," || $0 == " " }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let domains = Set(domainsField.stringValue.split { $0 == "," || $0 == " " }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })
        let recipe = AIRecipe(id: UUID(), title: titleField.stringValue, goal: goalView.string,
                              allowedDomains: domains,
                              allowedTools: tools, steps: steps, createdAt: now, updatedAt: now, version: 1)
        guard !titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !goalView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !steps.isEmpty else {
            errorLabel.stringValue = L("ai.recipe.editor.required")
            errorLabel.isHidden = false
            return
        }
        if AIMemoryStore.looksSecret([titleField.stringValue, goalView.string, stepsView.string].joined(separator: "\n")) {
            errorLabel.stringValue = AIRecipeError.secretLikeContent.localizedDescription
            errorLabel.isHidden = false
            return
        }
        completion(recipe, self)
    }

    func showSaveError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
    }

    @objc private func cancel() { dismiss(nil) }
}
