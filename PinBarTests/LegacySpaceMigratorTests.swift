import XCTest
@testable import PinBar

final class LegacySpaceMigratorTests: XCTestCase {
    private var temporaryRoot: URL!
    private var pinBarRoot: URL!
    private var backupRoot: URL!
    private var fileManager: FileManager!

    override func setUpWithError() throws {
        fileManager = .default
        temporaryRoot = fileManager.temporaryDirectory
            .appendingPathComponent("LegacySpaceMigratorTests-\(UUID().uuidString)",
                                    isDirectory: true)
        pinBarRoot = temporaryRoot.appendingPathComponent("PinBar", isDirectory: true)
        backupRoot = temporaryRoot.appendingPathComponent("pre-migration-backup",
                                                          isDirectory: true)
        try fileManager.createDirectory(at: pinBarRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryRoot {
            try? fileManager.removeItem(at: temporaryRoot)
        }
        temporaryRoot = nil
        pinBarRoot = nil
        backupRoot = nil
        fileManager = nil
    }

    func testMigratesRealLegacyPathsWithHashesAndIsRepeatable() throws {
        let fixtures = try makeLegacyFixtures()
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        let migrator = try LegacySpaceMigrator(registry: registry)
        let defaults: [String: Any] = [
            "pinbar.homeURL": "https://example.com",
            "pinbar.bookmarks.v1": Data("bookmarks".utf8),
            "pinbar.tabs.v1": Data("tabs".utf8),
            "pinbar.tabIndex": 2,
            "pinbar.siteOverrides": Data("overrides".utf8)
        ]

        var options = LegacyMigrationOptions()
        options.copiesAssetsIntoDefaultLayout = true
        let first = try migrator.migrateIfNeeded(defaultsSnapshot: defaults,
                                                 backupDirectoryURL: backupRoot,
                                                 options: options)
        XCTAssertFalse(first.reusedExistingMarker)
        XCTAssertFalse(first.reusedVerifiedBackup)
        XCTAssertGreaterThan(first.copiedFileCount, 0)
        XCTAssertEqual(first.space.id, "default")
        XCTAssertEqual(registry.currentSpaceID, "default")

        // 非破坏迁移：所有旧文件仍在原路径且字节不变。
        for (relative, expectedHash) in fixtures {
            let source = pinBarRoot.appendingPathComponent(relative)
            XCTAssertEqual(try hash(source), expectedHash, "source changed: \(relative)")
            let backup = backupRoot.appendingPathComponent("files/\(relative)")
            XCTAssertEqual(try hash(backup), expectedHash, "backup mismatch: \(relative)")
        }

        let expectedCopies: [String: String] = [
            "scripts.json": "Assets/Scripts/scripts.json",
            "scripts/76.user.js": "Assets/Scripts/76.user.js",
            "script-assets/script-1/resource.js": "Assets/Scripts/script-assets/script-1/resource.js",
            "gm-storage/script-1/values.json": "Assets/Scripts/gm-storage/script-1/values.json",
            "Skills/demo/SKILL.md": "Assets/Skills/demo/SKILL.md",
            "AI/config.json": "Assets/AI/config.json",
            "Agent/mcp.json": "Assets/MCP/mcp.json",
            "AI/conversations/conversation-1.json":
                "Assets/Conversations/conversation-1.json",
            "adblock-enhancements.json": "adblock-enhancements.json"
        ]
        for (sourceRelative, destinationRelative) in expectedCopies {
            XCTAssertEqual(try hash(pinBarRoot.appendingPathComponent(sourceRelative)),
                           try hash(pinBarRoot.appendingPathComponent(destinationRelative)),
                           "copy mismatch: \(destinationRelative)")
        }

        let defaultsCopy = pinBarRoot
            .appendingPathComponent("Data/Preferences/LegacyUserDefaults.plist")
        let restored = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: defaultsCopy), options: [], format: nil)
            as? [String: Any]
        XCTAssertEqual(restored?["pinbar.homeURL"] as? String, "https://example.com")
        XCTAssertEqual(restored?["pinbar.tabIndex"] as? Int, 2)

        let markerURL = SpacePaths.migrationMarkerURL(pinBarRootURL: pinBarRoot)
        let markerData = try Data(contentsOf: markerURL)
        let marker = try JSONDecoder().decode(LegacySpaceMigrator.Marker.self, from: markerData)
        XCTAssertEqual(marker.spaceID, "default")
        XCTAssertEqual(marker.schemaVersion, 1)
        XCTAssertFalse(marker.defaultsSHA256.isEmpty)
        XCTAssertEqual(marker.backupManifestSHA256,
                       LegacySpaceMigrator.sha256(
                        try Data(contentsOf: backupRoot
                            .appendingPathComponent("backup-manifest.json"))))

        // 重复启动：直接复用 marker，不要求再次提供相同 defaults，也不改变任何文件。
        let markerBefore = markerData
        let second = try migrator.migrateIfNeeded(defaultsSnapshot: [:],
                                                  backupDirectoryURL: backupRoot)
        XCTAssertTrue(second.reusedExistingMarker)
        XCTAssertEqual(second.copiedFileCount, marker.copiedFileCount)
        XCTAssertEqual(try Data(contentsOf: markerURL), markerBefore)
        for (relative, expectedHash) in fixtures {
            XCTAssertEqual(try hash(pinBarRoot.appendingPathComponent(relative)), expectedHash)
        }
    }

    func testCompatibleLegacyAliasesAreBackedUpAndMapped() throws {
        try write("ai_config.json", contents: "legacy-ai")
        try write("mcp.json", contents: "legacy-mcp")
        try write("conversations/old.json", contents: "legacy-conversation")
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        let migrator = try LegacySpaceMigrator(registry: registry)

        var options = LegacyMigrationOptions()
        options.copiesAssetsIntoDefaultLayout = true
        let result = try migrator.migrateIfNeeded(defaultsSnapshot: [:],
                                                  backupDirectoryURL: backupRoot,
                                                  options: options)
        XCTAssertFalse(result.reusedExistingMarker)
        XCTAssertEqual(try read("Assets/AI/config.json"), "legacy-ai")
        XCTAssertEqual(try read("Assets/MCP/mcp.json"), "legacy-mcp")
        XCTAssertEqual(try read("Assets/Conversations/old.json"), "legacy-conversation")
        XCTAssertEqual(try read("ai_config.json"), "legacy-ai")
        XCTAssertEqual(try read("mcp.json"), "legacy-mcp")
    }

    func testExistingDifferentDefaultDataBlocksWithoutOverwriteOrMarkerAndCanRetry() throws {
        try makeLegacyFixtures()
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        let migrator = try LegacySpaceMigrator(registry: registry)
        let conflict = pinBarRoot.appendingPathComponent("Assets/MCP/mcp.json")
        try fileManager.createDirectory(at: conflict.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
        try Data("local-newer-mcp".utf8).write(to: conflict)
        let originalConflict = try Data(contentsOf: conflict)
        let markerURL = SpacePaths.migrationMarkerURL(pinBarRootURL: pinBarRoot)
        var options = LegacyMigrationOptions()
        options.copiesAssetsIntoDefaultLayout = true

        XCTAssertThrowsError(try migrator.migrateIfNeeded(defaultsSnapshot: [:],
                                                          backupDirectoryURL: backupRoot,
                                                          options: options)) { error in
            XCTAssertEqual(error as? LegacyMigrationError,
                           .destinationAlreadyExists(conflict.standardizedFileURL))
        }
        XCTAssertFalse(fileManager.fileExists(atPath: markerURL.path))
        XCTAssertEqual(try Data(contentsOf: conflict), originalConflict)
        XCTAssertTrue(fileManager.fileExists(
            atPath: backupRoot.appendingPathComponent("backup-manifest.json").path))
        let sourceScriptsHash = try hash(pinBarRoot.appendingPathComponent("scripts.json"))

        // 用户确认保留现有 MCP 后，移除冲突文件即可从已校验备份重试；不覆盖现有数据。
        try fileManager.removeItem(at: conflict)
        let retry = try migrator.migrateIfNeeded(defaultsSnapshot: [:],
                                                 backupDirectoryURL: backupRoot,
                                                 options: options)
        XCTAssertFalse(retry.reusedExistingMarker)
        XCTAssertTrue(retry.reusedVerifiedBackup)
        XCTAssertEqual(try read("Assets/MCP/mcp.json"), "mcp-secret-free-configuration")
        XCTAssertEqual(try hash(pinBarRoot.appendingPathComponent("scripts.json")),
                       sourceScriptsHash)
        XCTAssertTrue(fileManager.fileExists(atPath: markerURL.path))
    }

    func testChangedSourceAfterBackupIsRejectedWithoutMarker() throws {
        try write("scripts.json", contents: "old-scripts")
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        let migrator = try LegacySpaceMigrator(registry: registry)
        var options = LegacyMigrationOptions()
        options.copiesAssetsIntoDefaultLayout = true
        _ = try migrator.migrateIfNeeded(defaultsSnapshot: [:],
                                          backupDirectoryURL: backupRoot,
                                          options: options)

        // 删除 marker 模拟上次未提交；备份后源发生变化，旧快照不可继续使用。
        try fileManager.removeItem(at: SpacePaths.migrationMarkerURL(pinBarRootURL: pinBarRoot))
        try write("scripts.json", contents: "new-scripts")
        let newBackup = temporaryRoot.appendingPathComponent("new-backup", isDirectory: true)
        XCTAssertThrowsError(try migrator.migrateIfNeeded(defaultsSnapshot: [:],
                                                          backupDirectoryURL: backupRoot,
                                                          options: options)) { error in
            guard case .sourceChangedSinceBackup("scripts.json")? = error as? LegacyMigrationError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(fileManager.fileExists(
            atPath: SpacePaths.migrationMarkerURL(pinBarRootURL: pinBarRoot).path))

        // 新备份也不能覆盖已经复制的不同 default 目标；必须先由主流程解决冲突。
        XCTAssertThrowsError(try migrator.migrateIfNeeded(defaultsSnapshot: [:],
                                                          backupDirectoryURL: newBackup,
                                                          options: options))
        XCTAssertFalse(fileManager.fileExists(
            atPath: SpacePaths.migrationMarkerURL(pinBarRootURL: pinBarRoot).path))
        XCTAssertEqual(try read("scripts.json"), "new-scripts")
    }

    func testCorruptBackupFailsAndSourceRemainsUntouched() throws {
        try write("AI/config.json", contents: "ai-config")
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        let migrator = try LegacySpaceMigrator(registry: registry)
        _ = try migrator.migrateIfNeeded(defaultsSnapshot: [:],
                                         backupDirectoryURL: backupRoot)
        try fileManager.removeItem(at: SpacePaths.migrationMarkerURL(pinBarRootURL: pinBarRoot))
        let backupFile = backupRoot.appendingPathComponent("files/AI/config.json")
        try Data("tampered".utf8).write(to: backupFile)

        XCTAssertThrowsError(try migrator.migrateIfNeeded(defaultsSnapshot: [:],
                                                          backupDirectoryURL: backupRoot)) { error in
            XCTAssertEqual(error as? LegacyMigrationError,
                           .backupVerificationFailed("AI/config.json"))
        }
        XCTAssertEqual(try read("AI/config.json"), "ai-config")
        XCTAssertFalse(fileManager.fileExists(
            atPath: SpacePaths.migrationMarkerURL(pinBarRootURL: pinBarRoot).path))
    }

    // MARK: - Fixtures

    @discardableResult
    private func makeLegacyFixtures() throws -> [String: String] {
        let files: [String: String] = [
            "scripts.json": "scripts-json-payload",
            "scripts/76.user.js": "// ==UserScript==\n// @name 76\n// ==/UserScript==\n",
            "script-assets/script-1/resource.js": "resource",
            "gm-storage/script-1/values.json": "{\"count\":76}",
            "Skills/demo/SKILL.md": "---\nname: demo\ndescription: Demo\n---\n",
            "AI/config.json": "ai-provider-configuration",
            "Agent/mcp.json": "mcp-secret-free-configuration",
            "AI/conversations/conversation-1.json": "{\"messages\":[]}",
            "adblock-enhancements.json": "adblock",
            "downloads.json": "downloads"
        ]
        for (path, contents) in files {
            try write(path, contents: contents)
        }
        return try files.reduce(into: [:]) { result, pair in
            result[pair.key] = try hash(pinBarRoot.appendingPathComponent(pair.key))
        }
    }

    private func write(_ relativePath: String, contents: String) throws {
        let url = pinBarRoot.appendingPathComponent(relativePath)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private func read(_ relativePath: String) throws -> String {
        String(decoding: try Data(contentsOf: pinBarRoot.appendingPathComponent(relativePath)),
               as: UTF8.self)
    }

    private func hash(_ url: URL) throws -> String {
        LegacySpaceMigrator.sha256(try Data(contentsOf: url))
    }
}
