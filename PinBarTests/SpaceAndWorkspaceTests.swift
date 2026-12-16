import XCTest
@testable import PinBar

final class SpaceAndWorkspaceTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarSpaceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "PinBarTests.Spaces.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    func testDefaultSpaceProtectionCreateSwitchAndDeleteRules() throws {
        let registry = try SpaceRegistry(pinBarRootURL: root)
        XCTAssertEqual(registry.currentSpaceID, "default")
        XCTAssertThrowsError(try registry.deleteSpace(id: "default"))
        let space = try registry.createSpace(name: " Work ")
        XCTAssertEqual(space.name, "Work")
        try registry.requestSwitch(to: space.id)
        XCTAssertThrowsError(try registry.deleteSpace(id: space.id), "当前空间即使不是 default 也不能删除")
        let reopened = try SpaceRegistry(pinBarRootURL: root)
        XCTAssertEqual(reopened.currentSpaceID, space.id)
        XCTAssertEqual(reopened.space(id: space.id)?.websiteDataStoreIdentifier,
                       space.websiteDataStoreIdentifier)
        XCTAssertNotEqual(SpaceContext.suiteName(for: space.id), SpaceContext.suiteName(for: "default"))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("Spaces/\(space.id)").path
        ))
        XCTAssertThrowsError(try reopened.deleteSpace(id: "default"))
        try reopened.requestSwitch(to: "default")
        try reopened.deleteSpace(id: space.id)
        XCTAssertNil(reopened.space(id: space.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Spaces/\(space.id)").path))
    }

    func testCorruptRegistryDoesNotSilentlyReset() throws {
        _ = try SpaceRegistry(pinBarRootURL: root)
        let url = SpacePaths.registryURL(pinBarRootURL: root)
        try Data("{not-json".utf8).write(to: url)
        XCTAssertThrowsError(try SpaceRegistry(pinBarRootURL: root)) {
            XCTAssertEqual($0 as? SpaceError, .registryCorrupted)
        }
    }

    func testWorkspaceCRUDValidationAndInvalidURLReport() throws {
        let store = WorkspaceStore(directoryURL: root.appendingPathComponent("Workspaces"))
        let tabs = [TabInfo(url: "https://example.com", title: "Example"),
                    TabInfo(url: "javascript:alert(1)", title: "Bad")]
        let toggles = ["pinbar.adBlockEnabled": false, "pinbar.locationOverride": true]
        let workspace = try store.create(name: " Research ", tabs: tabs, activeTabIndex: 0,
                                         panelWidth: 420, panelHeight: 560,
                                         moduleToggles: toggles)
        XCTAssertEqual(workspace.name, "Research")
        XCTAssertEqual(workspace.moduleToggles, toggles)
        XCTAssertEqual(store.workspaces.count, 1)
        let report = workspace.validatedTabs()
        XCTAssertEqual(report.valid.count, 1)
        XCTAssertEqual(report.invalid, ["javascript:alert(1)"])

        try store.rename(id: workspace.id, to: "Research 2")
        XCTAssertEqual(store.workspace(id: workspace.id)?.name, "Research 2")
        let reopened = WorkspaceStore(directoryURL: root.appendingPathComponent("Workspaces"))
        XCTAssertEqual(reopened.workspaces.count, 1)
        XCTAssertEqual(reopened.workspaces.first?.moduleToggles, toggles)
        try reopened.delete(id: workspace.id)
        XCTAssertTrue(reopened.workspaces.isEmpty)
    }

    func testDamagedWorkspaceIndexIsNotResetOrOverwritten() throws {
        let directory = root.appendingPathComponent("Workspaces")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let indexURL = directory.appendingPathComponent("workspaces.json")
        let tabs = [TabInfo(url: "https://example.com", title: "Example")]
        let initial = WorkspaceStore(directoryURL: directory)
        let existing = try initial.create(name: "Existing", tabs: tabs, activeTabIndex: 0,
                                          panelWidth: 400, panelHeight: 500)
        let damaged = Data("{ this is not valid json".utf8)
        try damaged.write(to: indexURL)

        let store = WorkspaceStore(directoryURL: directory)
        XCTAssertEqual(store.indexError, .indexUnavailable)
        XCTAssertThrowsError(try store.create(name: "Must not overwrite", tabs: tabs,
                                              activeTabIndex: 0, panelWidth: 400,
                                              panelHeight: 500))
        XCTAssertThrowsError(try store.rename(id: existing.id, to: "Nope")) {
            XCTAssertEqual($0 as? WorkspaceError, .indexUnavailable)
        }
        XCTAssertThrowsError(try store.delete(id: existing.id)) {
            XCTAssertEqual($0 as? WorkspaceError, .indexUnavailable)
        }
        XCTAssertEqual(try Data(contentsOf: indexURL), damaged)

        let valid = try PinBarWorkspace(name: "Recovered", tabs: tabs, activeTabIndex: 0,
                                        panelWidth: 400, panelHeight: 500)
        let recoveryEncoder = JSONEncoder()
        recoveryEncoder.dateEncodingStrategy = .iso8601
        let encoded = try recoveryEncoder.encode([valid])
        try encoded.write(to: indexURL)
        store.reload()
        XCTAssertNil(store.indexError)
        XCTAssertEqual(store.workspaces.map(\.id), [valid.id])
        try store.rename(id: valid.id, to: "Recovered 2")
        XCTAssertEqual(store.workspace(id: valid.id)?.name, "Recovered 2")
    }

    func testWorkspaceRejectsEmptyTabsAndBadActiveIndex() throws {
        XCTAssertThrowsError(try PinBarWorkspace(name: "Empty", tabs: [], activeTabIndex: 0,
                                                  panelWidth: 400, panelHeight: 500))
        let tab = TabInfo(url: "https://example.com", title: "")
        XCTAssertThrowsError(try PinBarWorkspace(name: "Bad index", tabs: [tab], activeTabIndex: 2,
                                                  panelWidth: 400, panelHeight: 500))
    }

    func testLegacyMigrationBackupDoesNotMoveOrOverwriteSource() throws {
        try Data("scripts".utf8).write(to: root.appendingPathComponent("scripts.json"))
        var options = LegacyMigrationOptions()
        options.copiesAssetsIntoDefaultLayout = false
        let registry = try SpaceRegistry(pinBarRootURL: root)
        let migrator = try LegacySpaceMigrator(registry: registry, legacyRootURL: root)
        let backup = root.appendingPathComponent("migration-backup", isDirectory: true)
        let result = try migrator.migrateIfNeeded(defaultsSnapshot: ["pinbar.homeURL": "https://example.com"],
                                                  backupDirectoryURL: backup,
                                                  options: options)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("scripts.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.backupDirectoryURL.path))
        let marker = SpacePaths.migrationMarkerURL(pinBarRootURL: root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        let again = try migrator.migrateIfNeeded(defaultsSnapshot: ["pinbar.homeURL": "https://example.com"],
                                                 backupDirectoryURL: backup,
                                                 options: options)
        XCTAssertTrue(again.reusedExistingMarker)
    }
}
