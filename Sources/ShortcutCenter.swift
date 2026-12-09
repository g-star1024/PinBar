import Cocoa
import Carbon.HIToolbox

struct AppShortcut: Codable, Equatable {
    var keyCode: UInt16
    var keyLabel: String
    var modifiers: UInt

    static func == (lhs: AppShortcut, rhs: AppShortcut) -> Bool {
        lhs.keyCode == rhs.keyCode && lhs.modifierFlags == rhs.modifierFlags
    }

    static let defaultGlobal = AppShortcut(keyCode: 7, keyLabel: "X", modifiers: NSEvent.ModifierFlags.control.rawValue)

    var modifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiers)
            .intersection([.command, .option, .control, .shift])
    }

    var displayString: String {
        var result = ""
        let flags = modifierFlags
        if flags.contains(.control) { result += "⌃" }
        if flags.contains(.option) { result += "⌥" }
        if flags.contains(.shift) { result += "⇧" }
        if flags.contains(.command) { result += "⌘" }
        return result + keyLabel.uppercased()
    }

    var carbonModifiers: UInt32 {
        var result: UInt32 = 0
        let flags = modifierFlags
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    var normalized: AppShortcut {
        AppShortcut(keyCode: keyCode, keyLabel: keyLabel,
                    modifiers: modifierFlags.rawValue)
    }

    var hasRequiredModifier: Bool {
        !keyLabel.isEmpty && keyCode != 53
            && !modifierFlags.intersection([.command, .option, .control]).isEmpty
    }

    init(keyCode: UInt16, keyLabel: String, modifiers: UInt) {
        self.keyCode = keyCode
        self.keyLabel = keyLabel
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.contains(.command) || flags.contains(.option) || flags.contains(.control) else {
            return nil
        }
        let specialLabels: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "Esc",
            123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"
        ]
        let label = specialLabels[event.keyCode]
            ?? event.charactersIgnoringModifiers?.uppercased()
            ?? ""
        guard !label.isEmpty, label != "\u{1B}" else { return nil }
        self.init(keyCode: event.keyCode, keyLabel: label, modifiers: flags.rawValue)
    }
}

struct FixedCommandShortcut {
    let title: String
    let shortcut: String
    let signature: AppShortcut?
}

final class ShortcutCenter {
    static let shared = ShortcutCenter()

    private let globalKey = "pinbar.shortcut.global.v1"
    private let sitesKey = "pinbar.shortcut.sites.v1"
    private let defaults = UserDefaults.standard

    private(set) var global: AppShortcut = .defaultGlobal
    private(set) var siteShortcuts: [UUID: AppShortcut] = [:]
    private var actionIDs: [UInt32: Action] = [:]

    enum Action {
        case toggleMain
        case toggleSite(UUID)
    }

    private init() {
        loadFromDefaults()
        NotificationCenter.default.addObserver(
            forName: .pinbarBookmarksChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.registerAll()
        }
        NotificationCenter.default.addObserver(
            forName: .pinbarPreferencesDidImport, object: nil, queue: .main
        ) { [weak self] _ in
            self?.reloadFromDefaults()
        }
    }

    /// 偏好导入后原子替换内存表；数据损坏时保留当前可用配置。
    func reloadFromDefaults() {
        loadFromDefaults()
        _ = registerAll()
    }

    private func loadFromDefaults() {
        var nextGlobal = AppShortcut.defaultGlobal
        if let data = defaults.data(forKey: globalKey) {
            guard let decoded = try? JSONDecoder().decode(AppShortcut.self, from: data),
                  decoded.hasRequiredModifier else { return }
            nextGlobal = decoded.normalized
        }

        var nextSites: [UUID: AppShortcut] = [:]
        if let data = defaults.data(forKey: sitesKey) {
            guard let decoded = try? JSONDecoder().decode([String: AppShortcut].self, from: data) else {
                return
            }
            for (key, value) in decoded {
                guard let id = UUID(uuidString: key), value.hasRequiredModifier else { continue }
                nextSites[id] = value.normalized
            }
        }
        global = nextGlobal
        siteShortcuts = nextSites
    }

    private func fixedCommand(_ titleKey: String, _ display: String,
                              _ keyCode: UInt16, _ keyLabel: String,
                              _ modifiers: NSEvent.ModifierFlags) -> FixedCommandShortcut {
        FixedCommandShortcut(
            title: L(titleKey), shortcut: display,
            signature: AppShortcut(keyCode: keyCode, keyLabel: keyLabel,
                                    modifiers: modifiers.rawValue)
        )
    }

    var fixedCommands: [FixedCommandShortcut] {
        [
            fixedCommand("shortcuts.command.new_panel", "⌘N", 45, "N", .command),
            fixedCommand("shortcuts.command.new_internal", "⌥⌘N", 45, "N", [.option, .command]),
            fixedCommand("shortcuts.command.close_panel", "Esc", 53, "Esc", []),
            fixedCommand("shortcuts.command.close_tab", "⇧⌘W", 13, "W", [.shift, .command]),
            fixedCommand("shortcuts.command.next_tab", "⌃⇥ / ⌘⇧]", 48, "⇥", .control),
            fixedCommand("shortcuts.command.previous_tab", "⌃⇧⇥ / ⌘⇧[", 48, "⇥", [.control, .shift]),
            fixedCommand("shortcuts.command.tab_number", "⌘1–9", 18, "1", .command),
            fixedCommand("shortcuts.command.focus_address", "⌘L", 37, "L", .command),
            fixedCommand("shortcuts.command.detach", "⇧⌘D", 2, "D", [.shift, .command]),
            fixedCommand("shortcuts.command.pin", "⇧⌘P", 35, "P", [.shift, .command]),
            fixedCommand("shortcuts.command.reload", "⌘R / ⇧⌘R", 15, "R", .command),
            fixedCommand("shortcuts.command.home", "⇧⌘H", 4, "H", [.shift, .command]),
            fixedCommand("toolbar.back", "⌘[ / ⌘←", 33, "[", .command),
            fixedCommand("toolbar.forward", "⌘] / ⌘→", 30, "]", .command),
            fixedCommand("menu.hide_urlbar", "⇧⌘B", 11, "B", [.shift, .command]),
            fixedCommand("menu.mute_media", "⇧⌘M", 46, "M", [.shift, .command]),
            fixedCommand("menu.open_in_browser", "⇧⌘O", 31, "O", [.shift, .command]),
            fixedCommand("menu.zoom_in", "⌘= / ⇧⌘+", 24, "=", .command),
            fixedCommand("menu.zoom_out", "⌘-", 27, "-", .command),
            fixedCommand("menu.zoom_reset", "⌘0", 29, "0", .command),
            fixedCommand("menu.settings", "⌘,", 43, ",", .command),
            fixedCommand("script.save", "⌘S", 1, "S", .command),
            fixedCommand("menu.quit", "⌘Q", 12, "Q", .command)
        ]
    }

    /// 同一命令的备选键和 ⌘1–9 也参与全局/站点热键冲突检测。
    private var reservedShortcuts: [(shortcut: AppShortcut, command: String)] {
        var result: [(AppShortcut, String)] = fixedCommands.compactMap { command in
            guard let signature = command.signature else { return nil }
            return (signature, command.title)
        }
        let nextTitle = L("shortcuts.command.next_tab")
        let previousTitle = L("shortcuts.command.previous_tab")
        let reloadTitle = L("shortcuts.command.reload")
        let numberTitle = L("shortcuts.command.tab_number")
        let backTitle = L("toolbar.back")
        let forwardTitle = L("toolbar.forward")
        let zoomInTitle = L("menu.zoom_in")
        result.append((AppShortcut(keyCode: 30, keyLabel: "]",
                                   modifiers: NSEvent.ModifierFlags([.shift, .command]).rawValue), nextTitle))
        result.append((AppShortcut(keyCode: 33, keyLabel: "[",
                                   modifiers: NSEvent.ModifierFlags([.shift, .command]).rawValue), previousTitle))
        result.append((AppShortcut(keyCode: 15, keyLabel: "R",
                                   modifiers: NSEvent.ModifierFlags([.shift, .command]).rawValue), reloadTitle))
        result.append((AppShortcut(keyCode: 24, keyLabel: "=",
                                   modifiers: NSEvent.ModifierFlags([.shift, .command]).rawValue), zoomInTitle))
        result.append((AppShortcut(keyCode: 123, keyLabel: "←",
                                   modifiers: NSEvent.ModifierFlags.command.rawValue), backTitle))
        result.append((AppShortcut(keyCode: 124, keyLabel: "→",
                                   modifiers: NSEvent.ModifierFlags.command.rawValue), forwardTitle))
        let numberCodes: [(UInt16, String)] = [
            (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"),
            (22, "6"), (26, "7"), (28, "8"), (25, "9")
        ]
        for (code, label) in numberCodes {
            result.append((AppShortcut(keyCode: code, keyLabel: label,
                                       modifiers: NSEvent.ModifierFlags.command.rawValue), numberTitle))
        }
        let keypadNumberCodes: [(UInt16, String)] = [
            (83, "1"), (84, "2"), (85, "3"), (86, "4"),
            (87, "5"), (88, "6"), (89, "7"), (91, "8"), (92, "9")
        ]
        for (code, label) in keypadNumberCodes {
            result.append((AppShortcut(keyCode: code, keyLabel: label,
                                       modifiers: NSEvent.ModifierFlags.command.rawValue), numberTitle))
        }
        let zoomResetTitle = L("menu.zoom_reset")
        result.append((AppShortcut(keyCode: 78, keyLabel: "-",
                                   modifiers: NSEvent.ModifierFlags.command.rawValue), L("menu.zoom_out")))
        result.append((AppShortcut(keyCode: 81, keyLabel: "=",
                                   modifiers: NSEvent.ModifierFlags.command.rawValue), zoomInTitle))
        result.append((AppShortcut(keyCode: 69, keyLabel: "+",
                                   modifiers: NSEvent.ModifierFlags.command.rawValue), zoomInTitle))
        result.append((AppShortcut(keyCode: 69, keyLabel: "+",
                                   modifiers: NSEvent.ModifierFlags([.shift, .command]).rawValue), zoomInTitle))
        result.append((AppShortcut(keyCode: 82, keyLabel: "0",
                                   modifiers: NSEvent.ModifierFlags.command.rawValue), zoomResetTitle))
        return result
    }

    @discardableResult
    func registerAll() -> [AppShortcut] {
        pruneDeletedBookmarks()
        var registrations: [(id: UInt32, shortcut: AppShortcut)] = []
        actionIDs = [1: .toggleMain]
        registrations.append((1, global))

        let bookmarks = BookmarkManager.shared.bookmarks
        var nextID: UInt32 = 2
        for bookmark in bookmarks {
            guard let shortcut = siteShortcuts[bookmark.id] else { continue }
            actionIDs[nextID] = .toggleSite(bookmark.id)
            registrations.append((nextID, shortcut))
            nextID += 1
        }
        let failedIDs = GlobalHotKey.replaceRegistrations(registrations) { [weak self] id in
            guard let action = self?.actionIDs[id] else { return }
            switch action {
            case .toggleMain:
                PanelManager.shared.mainPanel?.toggleMainPanelFromHotKey()
            case .toggleSite(let id):
                PanelManager.shared.performSiteHotkey(id: id)
            }
        }
        return failedIDs.compactMap { id in
            if id == 1 { return global }
            guard case .toggleSite(let siteID)? = actionIDs[id] else { return nil }
            return siteShortcuts[siteID]
        }
    }

    /// 返回冲突项名称；nil 表示可用。global 仅表示正在编辑全局快捷键。
    func conflict(for candidate: AppShortcut, excludingSite: UUID? = nil, global: Bool = false) -> String? {
        if global, candidate == self.global { return nil }
        if !global, let excludingSite, siteShortcuts[excludingSite] == candidate { return nil }
        if candidate == self.global { return L("shortcuts.global") }
        for (id, shortcut) in siteShortcuts where id != excludingSite {
            if shortcut == candidate {
                return BookmarkManager.shared.bookmarks.first(where: { $0.id == id })?.title
                    ?? L("shortcuts.other_site")
            }
        }
        for reserved in reservedShortcuts where reserved.shortcut == candidate {
            return reserved.command
        }
        return nil
    }

    func setGlobal(_ shortcut: AppShortcut) -> Bool {
        if let conflict = conflict(for: shortcut, global: true) {
            showConflict(conflict)
            return false
        }
        let previous = global
        global = shortcut
        saveGlobal()
        if registerAll().contains(shortcut) {
            global = previous
            saveGlobal()
            _ = registerAll()
            showRegistrationFailure(L("shortcuts.global"))
            return false
        }
        return true
    }

    func setSite(_ shortcut: AppShortcut?, for id: UUID) -> Bool {
        if let shortcut, let conflict = conflict(for: shortcut, excludingSite: id) {
            showConflict(conflict)
            return false
        }
        let previous = siteShortcuts[id]
        siteShortcuts[id] = shortcut
        saveSites()
        let failed = registerAll()
        if let shortcut, failed.contains(shortcut) {
            siteShortcuts[id] = previous
            saveSites()
            _ = registerAll()
            let name = BookmarkManager.shared.bookmarks.first(where: { $0.id == id })?.title
                ?? L("shortcuts.other_site")
            showRegistrationFailure(name)
            return false
        }
        return true
    }

    func resetGlobal() {
        _ = setGlobal(.defaultGlobal)
    }

    private func saveGlobal() {
        if let data = try? JSONEncoder().encode(global) {
            defaults.set(data, forKey: globalKey)
        }
    }

    private func saveSites() {
        var raw: [String: AppShortcut] = [:]
        for (id, shortcut) in siteShortcuts { raw[id.uuidString] = shortcut }
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: sitesKey)
        }
    }

    private func pruneDeletedBookmarks() {
        let valid = Set(BookmarkManager.shared.bookmarks.map(\.id))
        let oldCount = siteShortcuts.count
        siteShortcuts = siteShortcuts.filter { valid.contains($0.key) }
        if siteShortcuts.count != oldCount { saveSites() }
    }

    private func showConflict(_ name: String) {
        let alert = NSAlert()
        alert.messageText = L("shortcuts.conflict_title")
        alert.informativeText = String(format: L("shortcuts.conflict_message"), name)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("common.ok"))
        alert.runModal()
    }

    private func showRegistrationFailure(_ name: String) {
        let alert = NSAlert()
        alert.messageText = L("shortcuts.registration_failed_title")
        alert.informativeText = String(format: L("shortcuts.registration_failed_message"), name)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("common.ok"))
        alert.runModal()
    }
}

extension SettingsWindowController {
    @objc func showShortcuts() {
        ShortcutsWindowController.shared.show()
    }
}

final class ShortcutsWindowController: NSWindowController {
    static let shared = ShortcutsWindowController()

    private var stack: NSStackView!
    private var recordingIndex: Int?
    private var eventMonitor: Any?

    private struct ConfigurableRow {
        let title: String
        let siteID: UUID?
        let shortcut: AppShortcut?
    }
    private var configurableRows: [ConfigurableRow] = []

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 580),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = L("shortcuts.title")
        window.minSize = NSSize(width: 560, height: 440)
        super.init(window: window)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        rebuild()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func build() {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let document = ShortcutFlippedContentView()
        scroll.documentView = document
        stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        window?.contentView?.addSubview(scroll)

        let reset = NSButton(title: L("shortcuts.reset_global"), target: self,
                             action: #selector(resetGlobal))
        reset.bezelStyle = .rounded
        reset.translatesAutoresizingMaskIntoConstraints = false
        window?.contentView?.addSubview(reset)

        guard let content = window?.contentView else { return }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scroll.bottomAnchor.constraint(equalTo: reset.topAnchor, constant: -12),
            reset.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            reset.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
    }

    private func rebuild() {
        if let monitor = eventMonitor { NSEvent.removeMonitor(monitor); eventMonitor = nil }
        recordingIndex = nil
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        configurableRows = [
            ConfigurableRow(title: L("shortcuts.global"), siteID: nil,
                            shortcut: ShortcutCenter.shared.global)
        ]
        configurableRows += BookmarkManager.shared.bookmarks.map { bookmark in
            ConfigurableRow(title: bookmark.title, siteID: bookmark.id,
                            shortcut: ShortcutCenter.shared.siteShortcuts[bookmark.id])
        }

        stack.addArrangedSubview(sectionLabel(L("shortcuts.configurable")))
        for (index, row) in configurableRows.enumerated() {
            stack.addArrangedSubview(makeShortcutRow(row, index: index))
        }
        stack.addArrangedSubview(sectionLabel(L("shortcuts.commands")))
        for command in ShortcutCenter.shared.fixedCommands {
            stack.addArrangedSubview(makeFixedRow(command))
        }
    }

    private func sectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.caption(.semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func makeShortcutRow(_ row: ConfigurableRow, index: Int) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: row.title)
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false
        let record = NSButton(title: row.shortcut?.displayString ?? L("shortcuts.record"),
                              target: self, action: #selector(recordShortcut(_:)))
        record.tag = index
        record.bezelStyle = .rounded
        record.translatesAutoresizingMaskIntoConstraints = false
        let clear = NSButton(title: L("shortcuts.clear"), target: self,
                             action: #selector(clearShortcut(_:)))
        clear.tag = index
        clear.bezelStyle = .inline
        clear.isEnabled = row.siteID != nil && row.shortcut != nil
        clear.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(title)
        container.addSubview(record)
        container.addSubview(clear)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 34),
            title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: record.leadingAnchor, constant: -12),
            clear.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            clear.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            record.trailingAnchor.constraint(equalTo: clear.leadingAnchor, constant: -8),
            record.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            record.widthAnchor.constraint(greaterThanOrEqualToConstant: 92)
        ])
        container.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return container
    }

    private func makeFixedRow(_ command: FixedCommandShortcut) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: command.title)
        title.translatesAutoresizingMaskIntoConstraints = false
        let shortcut = NSTextField(labelWithString: command.shortcut)
        shortcut.font = .monospacedDigitSystemFont(ofSize: Typography.caption, weight: .medium)
        shortcut.textColor = .secondaryLabelColor
        shortcut.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(title)
        container.addSubview(shortcut)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 28),
            title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            shortcut.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            shortcut.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        container.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return container
    }

    @objc private func recordShortcut(_ sender: NSButton) {
        let index = sender.tag
        guard configurableRows.indices.contains(index) else { return }
        if let monitor = eventMonitor { NSEvent.removeMonitor(monitor) }
        recordingIndex = index
        sender.title = L("shortcuts.press")
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleRecordedEvent(event)
            return nil
        }
    }

    private func handleRecordedEvent(_ event: NSEvent) {
        if event.keyCode == 53 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            finishRecording()
            return
        }
        guard let shortcut = AppShortcut(event: event), let index = recordingIndex else {
            finishRecording()
            return
        }
        let row = configurableRows[index]
        let accepted: Bool
        if let siteID = row.siteID {
            accepted = ShortcutCenter.shared.setSite(shortcut, for: siteID)
        } else {
            accepted = ShortcutCenter.shared.setGlobal(shortcut)
        }
        _ = accepted
        finishRecording()
    }

    private func finishRecording() {
        if let monitor = eventMonitor { NSEvent.removeMonitor(monitor); eventMonitor = nil }
        rebuild()
    }

    @objc private func clearShortcut(_ sender: NSButton) {
        guard configurableRows.indices.contains(sender.tag) else { return }
        let row = configurableRows[sender.tag]
        guard let siteID = row.siteID else { return }
        _ = ShortcutCenter.shared.setSite(nil, for: siteID)
        rebuild()
    }

    @objc private func resetGlobal() {
        ShortcutCenter.shared.resetGlobal()
        rebuild()
    }
}

private final class ShortcutFlippedContentView: NSView {
    override var isFlipped: Bool { true }
}
