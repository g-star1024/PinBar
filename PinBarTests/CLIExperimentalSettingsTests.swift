import XCTest
import AppKit
@testable import PinBar

@MainActor
final class CLIExperimentalSettingsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var access: CLIExperimentalAccess!
    private var controller: CLIExperimentalSettingsViewController!
    private var window: NSWindow!

    override func setUpWithError() throws {
        suite = "pinbar.cli-ui-tests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        access = CLIExperimentalAccess(defaults: defaults)
        controller = CLIExperimentalSettingsViewController(access: access)
        window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        window.makeKeyAndOrderFront(nil)
        _ = controller.view
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        if ProcessInfo.processInfo.environment["PINBAR_CAPTURE_CLI_UI"] == "1",
           let image = CGWindowListCreateImage(.null, .optionIncludingWindow,
                                                CGWindowID(window.windowNumber),
                                                [.boundsIgnoreFraming, .bestResolution]),
           let data = NSBitmapImageRep(cgImage: image)
            .representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(atPath: "/tmp/pinbar-snapshots",
                                                      withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: "/tmp/pinbar-snapshots/cli-batch-empty.png"))
        }
    }

    override func tearDown() {
        window.orderOut(nil)
        window = nil
        controller = nil
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
        access = nil
        suite = nil
    }

    private func descendant(_ identifier: String) -> NSView? {
        func walk(_ view: NSView) -> NSView? {
            if view.accessibilityIdentifier() == identifier { return view }
            for child in view.subviews {
                if let found = walk(child) { return found }
            }
            return nil
        }
        return walk(controller.view)
    }

    func testNoSelectionHidesSingleEntryButtonsAndShowsMeaningfulHint() throws {
        let enable = try XCTUnwrap(descendant("cli.experimental.enable") as? NSButton)
        let executable = try XCTUnwrap(descendant("cli.experimental.executable") as? NSButton)
        let remove = try XCTUnwrap(descendant("cli.experimental.remove") as? NSButton)
        XCTAssertTrue(enable.isHidden)
        XCTAssertTrue(executable.isHidden)
        XCTAssertTrue(remove.isHidden)
        XCTAssertFalse(enable.title.isEmpty)
    }

    func testCatalogLoadsClosedByDefaultAndSearchIsAccessible() throws {
        let table = try XCTUnwrap(descendant("cli.experimental.entries") as? NSTableView)
        XCTAssertEqual(table.numberOfRows, 107)
        let search = try XCTUnwrap(descendant("cli.experimental.search") as? NSSearchField)
        XCTAssertFalse(search.accessibilityLabel()?.isEmpty ?? true)
        XCTAssertEqual(search.placeholderString, search.accessibilityLabel())

        search.stringValue = "minimax-cli"
        search.target?.perform(search.action, with: search)
        window.layoutIfNeeded()
        XCTAssertEqual(table.numberOfRows, 1)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.delegate?.tableViewSelectionDidChange?(Notification(name: NSTableView.selectionDidChangeNotification, object: table))

        let button = try XCTUnwrap(descendant("cli.experimental.enable") as? NSButton)
        XCTAssertFalse(button.isEnabled, "商业排除项不能启用")
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.title, LT("CLI", "settings.enable"))
        let remove = try XCTUnwrap(descendant("cli.experimental.remove") as? NSButton)
        XCTAssertTrue(remove.isEnabled, "禁止项也必须能从本地列表移除")
    }

    func testSearchDownArrowSelectsFirstResultAndMovesFocusToTable() throws {
        let table = try XCTUnwrap(descendant("cli.experimental.entries") as? NSTableView)
        let search = try XCTUnwrap(descendant("cli.experimental.search") as? NSSearchField)
        search.stringValue = "minimax-cli"
        search.target?.perform(search.action, with: search)
        window.makeFirstResponder(search)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        let handled = controller.control(
            search,
            textView: try XCTUnwrap(search.currentEditor() as? NSTextView),
            doCommandBy: #selector(NSResponder.moveDown(_:))
        )
        XCTAssertTrue(handled)
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertEqual(table.selectedRow, 0)
        XCTAssertEqual(window.firstResponder, table)

        let button = try XCTUnwrap(descendant("cli.experimental.enable") as? NSButton)
        XCTAssertFalse(button.isEnabled)
    }

    func testCloseButtonEndsAttachedSheetWithoutChangingAuthorization() throws {
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        parent.makeKeyAndOrderFront(nil)
        defer { parent.orderOut(nil) }
        parent.beginSheet(window)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNotNil(window.sheetParent)

        let close = try XCTUnwrap(descendant("cli.experimental.close") as? NSButton)
        XCTAssertEqual(close.title, LT("CLI", "settings.manager.close"))
        XCTAssertTrue(close.isEnabled)
        close.target?.perform(close.action, with: close)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNil(window.sheetParent)
        XCTAssertFalse(access.isMasterEnabled())
        XCTAssertTrue(access.enabledIDs().isEmpty)
    }

    func testBundledCandidateCanBeEnabledWithoutPanelAndThenDisabled() throws {
        let table = try XCTUnwrap(descendant("cli.experimental.entries") as? NSTableView)
        let entry = try XCTUnwrap(CLIAnythingCatalog.entries.first { $0.id == "hkuds:mermaid" })
        let search = try XCTUnwrap(descendant("cli.experimental.search") as? NSSearchField)
        search.stringValue = "hkuds:mermaid"
        search.target?.perform(search.action, with: search)
        XCTAssertEqual(table.numberOfRows, 1)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.delegate?.tableViewSelectionDidChange?(Notification(name: NSTableView.selectionDidChangeNotification, object: table))
        let button = try XCTUnwrap(descendant("cli.experimental.enable") as? NSButton)
        XCTAssertTrue(button.isEnabled)
        XCTAssertFalse(access.isEnabled(for: entry))

        // 不直接点击会弹出 NSAlert 的按钮；确认逻辑由策略测试覆盖。
        access.setMasterEnabled(true)
        access.setEnabled(true, for: entry)
        controller.reload()
        XCTAssertTrue(access.isEnabled(for: entry))
        access.setEnabled(false, for: entry)
        controller.reload()
        XCTAssertFalse(access.isEnabled(for: entry))
    }

    func testEnableUsesBundledByDefaultAndExplicitExternalSelectionKeepsPath() throws {
        let entry = try XCTUnwrap(CLIAnythingCatalog.entries.first {
            CLIExperimentalAccess.hasBundledExecutionCandidate($0)
        })
        let executable = "/bin/echo"
        access.setMasterEnabled(true)
        access.setExecutablePath(executable, for: entry)
        access.setEnabled(true, for: entry)
        XCTAssertNil(access.executablePath(for: entry),
                      "普通启用有内置候选时应清除旧外部路径")
        XCTAssertTrue(access.executionAuthorizationToken(for: entry)?.contains(":bundled:") ?? false)

        access.setExecutablePath(executable, for: entry)
        access.setEnabled(true, for: entry, useBundledCandidate: false)
        XCTAssertEqual(access.executablePath(for: entry), executable)
        XCTAssertTrue(access.executionAuthorizationToken(for: entry)?.contains(":external:") ?? false)
    }

    func testBlockedAndAllEntriesCanBeHiddenAndRestoredWithoutChangingPolicy() throws {
        let blocked = try XCTUnwrap(CLIAnythingCatalog.entries.first {
            !CLIExperimentalAccess.isUserSelectable($0)
        })
        access.setMasterEnabled(true)
        access.setHidden(true, for: blocked)
        controller.reload()
        XCTAssertTrue(access.isHidden(blocked))
        XCTAssertFalse(access.isEnabled(for: blocked))
        XCTAssertNil(access.executablePath(for: blocked))
        XCTAssertEqual(controller.numberOfRows(in: try XCTUnwrap(
            descendant("cli.experimental.entries") as? NSTableView
        )), 106)

        access.setHidden(false, for: blocked)
        XCTAssertFalse(access.isHidden(blocked))
        XCTAssertFalse(access.isEnabled(for: blocked), "恢复后仍必须默认禁用")
        XCTAssertFalse(CLIExperimentalAccess.isUserSelectable(blocked),
                       "隐藏/恢复不能改变禁止执行策略")
    }

    func testBatchEnableSkipsBlockedAndMissingSourcesAndDisableClearsAuthorization() throws {
        let bundled = try XCTUnwrap(CLIAnythingCatalog.entries.first {
            CLIExperimentalAccess.hasBundledExecutionCandidate($0)
        })
        let blocked = try XCTUnwrap(CLIAnythingCatalog.entries.first {
            !CLIExperimentalAccess.isUserSelectable($0)
        })
        let missing = try XCTUnwrap(CLIAnythingCatalog.entries.first {
            CLIExperimentalAccess.isUserSelectable($0)
                && !CLIExperimentalAccess.hasBundledExecutionCandidate($0)
                && $0.id != bundled.id
        })
        access.setMasterEnabled(true)
        let changed = access.setEnabledBatch(true, for: [bundled, blocked, missing])
        XCTAssertEqual(changed.map(\.id), [bundled.id])
        XCTAssertTrue(access.isEnabled(for: bundled))
        XCTAssertFalse(access.isEnabled(for: blocked))
        XCTAssertFalse(access.isEnabled(for: missing))

        let disabled = access.setEnabledBatch(false, for: [bundled])
        XCTAssertEqual(disabled.count, 1)
        XCTAssertFalse(access.isEnabled(for: bundled))
        XCTAssertNil(access.executionAuthorizationToken(for: bundled))
    }
}
