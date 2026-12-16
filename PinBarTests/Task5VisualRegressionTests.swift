import XCTest
@testable import PinBar

/// Task 5 已由截图确认的文案与几何回归。
final class Task5VisualRegressionTests: XCTestCase {

    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarTask5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory,
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    func testLocationManagementAndNewCopyHaveBothLocalizations() throws {
        for language in ["zh-Hans", "en"] {
            let bundle = try XCTUnwrap(languageBundle(language))
            let keys = [
                "location.manage",
                "location.manage.accessibility",
                "settings.adblock.switch.on",
                "settings.adblock.switch.off",
                "settings.adblock.switch.label",
                "settings.adblock.rules.disabled",
                "settings.adblock.rules.pending",
                "pro.feature.profiles.title",
                "pro.feature.workspace.title",
                "pro.available",
                "skills.copy_path",
                "skills.directory.bundled",
                "script.search.empty",
                "script.load.error"
            ]
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: nil, table: nil)
                XCTAssertFalse(value.isEmpty, "\(language) missing \(key)")
                XCTAssertNotEqual(value, key, "\(language) exposes bare key \(key)")
            }

            let ai = bundle.localizedString(forKey: "settings.unsaved_changes",
                                            value: nil, table: "AI")
            XCTAssertNotEqual(ai, "settings.unsaved_changes")
            XCTAssertFalse(ai.isEmpty)
        }
    }

    @MainActor
    func testAdblockSwitchAndRuleReadinessAreSeparate() throws {
        let status = PreviewStatusView()
        status.update(loadedRules: 0, totalRules: 4)
        let switchStatus = try XCTUnwrap(status.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.privacy.adblock.switch_status"
        } as? NSTextField)
        let rulesStatus = try XCTUnwrap(status.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.privacy.adblock.rules_status"
        } as? NSTextField)
        XCTAssertEqual(switchStatus.stringValue, L("settings.adblock.switch.label"))
        XCTAssertEqual(rulesStatus.stringValue, L("settings.adblock.rules.pending"))
        XCTAssertNotEqual(switchStatus.stringValue, L("status.enabled"))

        status.update(loadedRules: 4, totalRules: 4)
        XCTAssertEqual(switchStatus.stringValue, L("settings.adblock.switch.label"))
        XCTAssertEqual(rulesStatus.stringValue, L("settings.adblock.rules.ready", 4, 4))
    }

    @MainActor
    func testPrivacyStatusNeverDuplicatesStaleSwitchState() throws {
        let controller = SettingsWindowController()
        let privacy = controller.buildPreviewPrivacyPane()
        makeHost(privacy, size: NSSize(width: 760, height: 560))
        controller.adblockSwitch.state = .on
        controller.syncState()
        controller.adblockSwitch.state = .off
        privacy.removeFromSuperview()
        makeHost(privacy, size: NSSize(width: 760, height: 560))

        let status = try XCTUnwrap(privacy.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.privacy.adblock.switch_status"
        } as? NSTextField)
        let rules = try XCTUnwrap(privacy.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.privacy.adblock.rules_status"
        } as? NSTextField)
        XCTAssertEqual(controller.adblockSwitch.state, .off)
        XCTAssertEqual(status.stringValue, L("settings.adblock.switch.label"))
        XCTAssertFalse(status.stringValue.contains(L("settings.adblock.switch.on")))
        XCTAssertFalse(rules.stringValue.isEmpty)
    }

    func testMonogramPrefersContentAndFallsBackToHost() {
        XCTAssertEqual(SiteMonogram.letter(for: "  Apple", url: "https://apple.com"), "A")
        XCTAssertEqual(SiteMonogram.letter(for: "···", url: "https://example.com/path"), "E")
        XCTAssertEqual(SiteMonogram.letter(for: "", url: "https://www.example.com"), "W")
        XCTAssertEqual(SiteMonogram.letter(for: "!!!", url: "not a url"), "?")
    }

    func testSkillDirectoryUsesFriendlyLabelsWithoutLeakingFullPath() {
        let home = "/Users/tester"
        let userSkill = URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support/PinBar/Skills/demo")
        let userLabel = SkillsSettingsViewController.displayDirectory(
            userSkill, isBundled: false, homeDirectory: home)
        XCTAssertFalse(userLabel.contains("/Users/tester"))
        XCTAssertEqual(userLabel, L("skills.directory.user_named", "demo"))

        let bundled = SkillsSettingsViewController.displayDirectory(
            URL(fileURLWithPath: "/Applications/PinBar.app/Contents/Resources/Skills/pdf"),
            isBundled: true, homeDirectory: home)
        XCTAssertFalse(bundled.contains("/Applications"))
        XCTAssertEqual(bundled, L("skills.directory.bundled"))

        let external = SkillsSettingsViewController.displayDirectory(
            URL(fileURLWithPath: "/Volumes/Secret/team/demo"),
            isBundled: false, homeDirectory: home)
        XCTAssertFalse(external.contains("/Volumes/Secret"))
    }

    func testAgentWorkingDirectoryIsCompactButKeepsDiagnosticPath() {
        let url = URL(fileURLWithPath: "/Users/tester/very/long/project/path")
        let display = AIAssistantWindowController.compactWorkingDirectory(url, maxComponents: 2)
        XCTAssertEqual(display, "…/project/path")
        XCTAssertFalse(display.contains("very/long"))
        XCTAssertEqual(url.path, "/Users/tester/very/long/project/path")
    }

    @MainActor
    func testSkillDetailKeepsHeaderCompactAndBodyVisible() throws {
        let controller = SkillsSettingsViewController()
        let host = makeHost(controller.view, size: NSSize(width: 760, height: 560))
        defer { host.removeFromSuperview() }
        controller.view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        controller.view.layoutSubtreeIfNeeded()

        let header = try XCTUnwrap(controller.view.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.skills.detail_header"
        })
        let body = try XCTUnwrap(controller.view.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.skills.detail_body"
        })
        let directory = try XCTUnwrap(controller.view.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.skills.directory_value"
        } as? NSTextField)
        let copyButton = try XCTUnwrap(controller.view.descendants().compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "pinbar.skills.copy_path" })

        XCTAssertLessThanOrEqual(header.frame.height, 112,
                                  "Long summary should not expand the whole header: \(header.frame)")
        XCTAssertGreaterThan(body.frame.height, 200,
                             "Skill preview should retain visible space: \(body.frame)")
        XCTAssertFalse(directory.stringValue.contains("/Users/"))
        XCTAssertFalse(directory.stringValue.contains("/Applications/"))
        XCTAssertFalse(copyButton.isHidden)
    }

    func testScriptSummaryUsesActualEnabledAndFilteredCounts() {
        let enabled = makeScript(name: "on", enabled: true, sourceURL: "https://example.com/a.user.js")
        let disabled = makeScript(name: "off", enabled: false)
        let all = [enabled, disabled]

        let summary = ScriptEditorWindowController.sidebarSummary(
            all: all, visible: all, query: "")
        XCTAssertEqual(summary, L("script.sidebar.enabled_count", 1, 2))

        let filtered = ScriptEditorWindowController.sidebarSummary(
            all: all, visible: [enabled], query: "example")
        XCTAssertEqual(filtered, L("script.sidebar.filtered_count", 1, 2, 1))
        XCTAssertFalse(filtered.contains("异常"))
    }

    @MainActor
    func testScriptSidebarSummaryAndEmptySearchAreVisible() throws {
        let controller = ScriptEditorWindowController()
        let root = controller.settingsContentView
        let host = makeHost(root, size: NSSize(width: 780, height: 560))
        defer { host.removeFromSuperview() }
        root.layoutSubtreeIfNeeded()

        let summary = try XCTUnwrap(controller.settingsContentView.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.scripts.sidebar_summary"
        } as? NSTextField)
        XCTAssertFalse(summary.isHidden)
        XCTAssertFalse(summary.stringValue.isEmpty)
        XCTAssertEqual(summary.frame.height, 20, accuracy: 0.5)

        let search = try XCTUnwrap(controller.settingsContentView.descendants().compactMap {
            $0 as? NSSearchField
        }.first)
        search.stringValue = "task5-no-such-script-\(UUID().uuidString)"
        XCTAssertTrue(search.sendAction(search.action, to: search.target))
        controller.settingsContentView.layoutSubtreeIfNeeded()

        let empty = try XCTUnwrap(controller.settingsContentView.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.scripts.list_empty"
        } as? NSTextField)
        XCTAssertFalse(empty.isHidden)
        XCTAssertEqual(empty.stringValue, L("script.search.empty"))
        XCTAssertFalse(summary.stringValue.isEmpty)
    }

    func testMissingScriptFileIsEmptyButMalformedDataIsLoadError() throws {
        let missing = temporaryDirectory.appendingPathComponent("missing.json")
        let emptyStore = ScriptStore(fileURL: missing)
        XCTAssertTrue(emptyStore.scripts.isEmpty)
        XCTAssertNil(emptyStore.lastLoadError)

        let broken = temporaryDirectory.appendingPathComponent("broken.json")
        try Data("{not-json".utf8).write(to: broken)
        let brokenStore = ScriptStore(fileURL: broken)
        XCTAssertTrue(brokenStore.scripts.isEmpty)
        XCTAssertNotNil(brokenStore.lastLoadError)
    }

    @MainActor
    func testAISettingsShowsDirtyStateAndStatusInFooterWithoutFormPlaceholder() throws {
        let directory = temporaryDirectory.appendingPathComponent("AI", isDirectory: true)
        let store = AIConfigStore(directoryURL: directory)
        let profile = AIProviderProfile(name: "Test", kind: .openAICompatible,
                                        baseURL: "https://example.com/v1", model: "model")
        try store.save([profile])
        let client = Task5AIClient()
        let controller = AISettingsViewController(configStore: store,
                                                  keychain: Task5Keychain(),
                                                  client: client)
        layout(controller.view)

        let status = try XCTUnwrap(controller.view.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.ai.settings.connection_status"
        } as? NSTextField)
        XCTAssertEqual(status.stringValue, LT("AI", "settings.all_changes_saved"))

        let nameField = try XCTUnwrap(controller.view.descendants().first {
            $0.accessibilityLabel() == LT("AI", "settings.name")
        } as? NSTextField)
        nameField.stringValue = "Changed"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,
                                                     object: nameField))
        XCTAssertEqual(status.stringValue, LT("AI", "settings.unsaved_changes"))

        let testButton = try XCTUnwrap(controller.view.descendants().compactMap { $0 as? NSButton }
            .first { $0.title == LT("AI", "settings.test") })
        testButton.performClick(nil)
        XCTAssertEqual(status.stringValue, LT("AI", "settings.testing"))
        client.complete(.success(AIResponse(text: "pong")))
        XCTAssertEqual(status.stringValue, LT("AI", "settings.test_success"))

        let footer = try XCTUnwrap(status.superview?.superview)
        XCTAssertTrue(footer is NSStackView)
        let row = try XCTUnwrap(footer as? NSStackView)
        XCTAssertTrue(row.arrangedSubviews.contains(status.superview!))
        XCTAssertFalse(row.arrangedSubviews.isEmpty)

        let form = try XCTUnwrap(controller.view.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.ai.settings.form_stack"
        } as? NSStackView)
        XCTAssertFalse(form.arrangedSubviews.contains(status.superview!))
        XCTAssertLessThan(form.frame.maxY, controller.view.bounds.height)
    }

    private func languageBundle(_ language: String) throws -> Bundle? {
        let bundleDirectory = temporaryDirectory.appendingPathComponent("Resources.bundle")
        try FileManager.default.createDirectory(at: bundleDirectory, withIntermediateDirectories: true)
        let languageDirectory = bundleDirectory.appendingPathComponent("\(language).lproj")
        try FileManager.default.createDirectory(at: languageDirectory, withIntermediateDirectories: true)
        for table in ["Localizable", "AI"] {
            let source = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/\(language).lproj/\(table).strings")
            let destination = languageDirectory.appendingPathComponent("\(table).strings")
            try FileManager.default.copyItem(at: source, to: destination)
        }
        return Bundle(path: bundleDirectory.path)
    }

    private func makeScript(name: String, enabled: Bool, sourceURL: String? = nil) -> UserScript {
        UserScript(name: name,
                   js: "console.log('task5')",
                   enabled: enabled,
                   matchPatterns: ["*://example.com/*"],
                   sourceURL: sourceURL)
    }

    @discardableResult
    private func makeHost(_ view: NSView, size: NSSize) -> NSView {
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func layout(_ view: NSView) {
        makeHost(view, size: NSSize(width: 760, height: 560))
        view.layoutSubtreeIfNeeded()
    }
}

private final class Task5Keychain: KeychainStoring {
    func apiKey(for providerID: UUID) throws -> String? { nil }
    func setAPIKey(_ apiKey: String?, for providerID: UUID) throws {}
    func deleteAPIKey(for providerID: UUID) throws {}
}

private final class Task5AIClient: AISettingsTesting {
    private var completion: ((Result<AIResponse, AIError>) -> Void)?

    func testConnection(profile: AIProviderProfile,
                        apiKey: String?,
                        completion: @escaping (Result<AIResponse, AIError>) -> Void) {
        self.completion = completion
    }

    func complete(_ result: Result<AIResponse, AIError>) {
        completion?(result)
        completion = nil
    }
}

private extension NSView {
    func descendants() -> [NSView] {
        subviews.flatMap { [$0] + $0.descendants() }
    }
}
