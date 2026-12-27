import XCTest
@testable import PinBar

final class ScriptBatchStoreTests: XCTestCase {
    private var directoryURL: URL!
    private var fileURL: URL!

    override func setUpWithError() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScriptBatchStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        fileURL = directoryURL.appendingPathComponent("scripts.json")
    }

    override func tearDownWithError() throws {
        if let directoryURL {
            try? FileManager.default.removeItem(at: directoryURL)
        }
        directoryURL = nil
        fileURL = nil
    }

    func testBatchDisableUpdatesOnlyExistingIDsAndPersists() throws {
        let first = UserScript(name: "First", enabled: true)
        let second = UserScript(name: "Second", enabled: true)
        let untouched = UserScript(name: "Untouched", enabled: true)
        let store = try makeStore([first, second, untouched])
        let missingID = UUID()

        let notificationCount = countConfigNotifications {
            store.setEnabled(false, for: Set([first.id, first.id, second.id, missingID]))
        }

        XCTAssertEqual(notificationCount, 1)
        XCTAssertEqual(store.scripts.count, 3)
        XCTAssertFalse(store.scripts[0].enabled)
        XCTAssertFalse(store.scripts[1].enabled)
        XCTAssertTrue(store.scripts[2].enabled)

        let reloaded = ScriptStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.scripts.count, 3)
        XCTAssertFalse(reloaded.scripts[0].enabled)
        XCTAssertFalse(reloaded.scripts[1].enabled)
        XCTAssertTrue(reloaded.scripts[2].enabled)
    }

    func testBatchEnableUpdatesRequestedIDsAndPersists() throws {
        let first = UserScript(name: "First", enabled: false)
        let second = UserScript(name: "Second", enabled: false)
        let untouched = UserScript(name: "Untouched", enabled: false)
        let store = try makeStore([first, second, untouched])
        let missingID = UUID()

        let notificationCount = countConfigNotifications {
            store.setEnabled(true, for: Set([first.id, second.id, first.id, missingID]))
        }

        XCTAssertEqual(notificationCount, 1)
        XCTAssertTrue(store.scripts[0].enabled)
        XCTAssertTrue(store.scripts[1].enabled)
        XCTAssertFalse(store.scripts[2].enabled)

        let reloaded = ScriptStore(fileURL: fileURL)
        XCTAssertTrue(reloaded.scripts[0].enabled)
        XCTAssertTrue(reloaded.scripts[1].enabled)
        XCTAssertFalse(reloaded.scripts[2].enabled)
    }

    func testBatchRemoveDeletesOnlyRequestedIDsPersistsAndNotifiesOnce() throws {
        let first = UserScript(name: "First")
        let second = UserScript(name: "Second")
        let remaining = UserScript(name: "Remaining")
        let store = try makeStore([first, second, remaining])
        let missingID = UUID()

        let notificationCount = countConfigNotifications {
            store.remove(Set([first.id, first.id, second.id, missingID]))
        }

        XCTAssertEqual(notificationCount, 1)
        XCTAssertEqual(store.scripts.map(\.id), [remaining.id])

        let reloaded = ScriptStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.scripts.map(\.id), [remaining.id])

        let singleRemoveNotificationCount = countConfigNotifications {
            reloaded.remove(remaining.id)
        }
        XCTAssertEqual(singleRemoveNotificationCount, 1)
        XCTAssertTrue(reloaded.scripts.isEmpty)
        XCTAssertTrue(ScriptStore(fileURL: fileURL).scripts.isEmpty)
    }

    // MARK: - document-end 一次性迁移

    func testMigrationTransformFlipsAllStartScriptsToEnd() {
        var scripts = [
            UserScript(name: "A", runAtStart: true),
            UserScript(name: "B", runAtStart: false),
            UserScript(name: "C", runAtStart: true)
        ]
        XCTAssertTrue(ScriptStore.migrateToDocumentEndByDefault(&scripts))
        XCTAssertTrue(scripts.allSatisfy { !$0.runAtStart })
        // 幂等：第二次没有可迁移项。
        XCTAssertFalse(ScriptStore.migrateToDocumentEndByDefault(&scripts))
    }

    func testLoadMigratesStartScriptsOnceAndPersists() throws {
        let startScript = UserScript(name: "Legacy Start", runAtStart: true)
        let endScript = UserScript(name: "Legacy End", runAtStart: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode([startScript, endScript]).write(to: fileURL)

        let store = ScriptStore(fileURL: fileURL)
        XCTAssertEqual(store.scripts.count, 2)
        XCTAssertTrue(store.scripts.allSatisfy { !$0.runAtStart })

        // 已落盘：重新从磁盘加载仍是 end。
        let reloaded = ScriptStore(fileURL: fileURL)
        XCTAssertTrue(reloaded.scripts.allSatisfy { !$0.runAtStart })

        // 一次性：迁移标记写入后，即使用户/外部把脚本改回 start，
        // 再次加载也不得覆盖用户的显式选择。
        try encoder.encode([
            UserScript(id: startScript.id, name: "Legacy Start", runAtStart: true),
            endScript
        ]).write(to: fileURL)
        let optedBackIn = ScriptStore(fileURL: fileURL)
        XCTAssertEqual(optedBackIn.scripts.first?.runAtStart, true)
    }

    private func makeStore(_ scripts: [UserScript]) throws -> ScriptStore {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(scripts).write(to: fileURL)
        return ScriptStore(fileURL: fileURL)
    }

    private func countConfigNotifications(while operation: () -> Void) -> Int {
        var count = 0
        let center = NotificationCenter.default
        let observer = center.addObserver(
            forName: ScriptStore.configChangedNotification,
            object: nil,
            queue: nil
        ) { _ in
            count += 1
        }
        operation()
        center.removeObserver(observer)
        return count
    }
}
