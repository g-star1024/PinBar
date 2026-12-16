import XCTest
@testable import PinBar

final class SpaceRegistryTests: XCTestCase {
    private var temporaryRoot: URL!
    private var pinBarRoot: URL!
    private var fileManager: FileManager!

    override func setUpWithError() throws {
        fileManager = .default
        temporaryRoot = fileManager.temporaryDirectory
            .appendingPathComponent("SpaceRegistryTests-\(UUID().uuidString)", isDirectory: true)
        pinBarRoot = temporaryRoot.appendingPathComponent("PinBar", isDirectory: true)
        try fileManager.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryRoot {
            try? fileManager.removeItem(at: temporaryRoot)
        }
        temporaryRoot = nil
        pinBarRoot = nil
        fileManager = nil
    }

    func testBootstrapCreatesStableDefaultRegistryAndDirectoryLayout() throws {
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        XCTAssertEqual(registry.spaces.count, 1)
        XCTAssertEqual(registry.defaultSpace.id, "default")
        XCTAssertEqual(registry.currentSpaceID, "default")
        XCTAssertEqual(registry.currentSpace.id, "default")
        XCTAssertEqual(registry.defaultSpace.userDefaultsSuiteName, "com.pinbar.app")
        XCTAssertTrue(registry.defaultSpace.usesLegacyStandardUserDefaults)
        XCTAssertEqual(try registry.rootURL(for: "default").standardizedFileURL,
                       pinBarRoot.standardizedFileURL)

        // 重新加载后 ID、创建时间和 website data store identifier 必须保持不变。
        let original = registry.defaultSpace
        let reloaded = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        XCTAssertEqual(reloaded.defaultSpace.id, original.id)
        XCTAssertEqual(reloaded.defaultSpace.name, original.name)
        XCTAssertLessThan(abs(reloaded.defaultSpace.createdAt.timeIntervalSince(original.createdAt)), 0.000001)
        XCTAssertEqual(reloaded.defaultSpace.websiteDataStoreIdentifier, original.websiteDataStoreIdentifier)
        XCTAssertEqual(reloaded.registryURL,
                       pinBarRoot.appendingPathComponent("Spaces/registry.json"))

        let data = try Data(contentsOf: reloaded.registryURL)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(object?["schemaVersion"] as? Int, 1)
        XCTAssertEqual(object?["currentSpaceID"] as? String, "default")

        for relative in PinBarSpace.relativeDirectoryPaths {
            var isDirectory: ObjCBool = false
            let url = pinBarRoot.appendingPathComponent(relative, isDirectory: true)
            XCTAssertTrue(fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
                          "Missing \(relative)")
            XCTAssertTrue(isDirectory.boolValue)
        }
    }

    func testCreateSwitchRenameReloadAndDeleteRules() throws {
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        let alpha = try registry.createSpace(name: "  Alpha  ")
        let beta = try registry.createSpace(name: "Beta")

        XCTAssertEqual(alpha.name, "Alpha")
        XCTAssertNotEqual(alpha.id, "default")
        XCTAssertEqual(alpha.id, alpha.id.lowercased())
        XCTAssertNotEqual(alpha.websiteDataStoreIdentifier,
                          beta.websiteDataStoreIdentifier)
        XCTAssertNotEqual(alpha.userDefaultsSuiteName, "com.pinbar.app")
        XCTAssertEqual(alpha.userDefaultsSuiteName,
                       "com.pinbar.app.space.\(alpha.id)")
        XCTAssertEqual(alpha.rootURL(pinBarRootURL: pinBarRoot),
                       pinBarRoot.appendingPathComponent("Spaces/\(alpha.id)", isDirectory: true))
        XCTAssertTrue(fileManager.spaceDirectoryExists(
            at: alpha.rootURL(pinBarRootURL: pinBarRoot)
                .appendingPathComponent("Assets/Scripts", isDirectory: true)))

        assertSpaceError(.defaultSpaceCannotBeDeleted) {
            try registry.deleteSpace(id: "default")
        }
        assertSpaceError(.defaultSpaceCannotBeDeleted) {
            try registry.requestSwitch(to: alpha.id)
            try registry.deleteSpace(id: "default")
        }
        assertSpaceError(.currentSpaceCannotBeDeleted) {
            try registry.deleteSpace(id: alpha.id)
        }

        try registry.renameSpace(id: alpha.id, to: "Alpha Renamed")
        try registry.requestSwitch(to: beta.id)
        XCTAssertEqual(registry.currentSpaceID, beta.id)

        let reloaded = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        XCTAssertEqual(reloaded.currentSpaceID, beta.id)
        XCTAssertEqual(reloaded.space(id: alpha.id)?.name, "Alpha Renamed")

        try reloaded.requestSwitch(to: "default")
        try reloaded.deleteSpace(id: alpha.id)
        XCTAssertNil(reloaded.space(id: alpha.id))
        XCTAssertFalse(fileManager.fileExists(
            atPath: alpha.rootURL(pinBarRootURL: pinBarRoot).path))
        XCTAssertNotNil(reloaded.space(id: beta.id))
        XCTAssertTrue(fileManager.fileExists(
            atPath: beta.rootURL(pinBarRootURL: pinBarRoot).path))
        XCTAssertEqual(reloaded.spaces.count, 2)

        let afterDelete = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        XCTAssertNil(afterDelete.space(id: alpha.id))
        XCTAssertEqual(afterDelete.currentSpaceID, "default")
    }

    func testDeletePreservingDirectoryMovesDataOutOfActiveNamespace() throws {
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        let workspace = try registry.createSpace(name: "Keep Browsing Data")
        try registry.requestSwitch(to: workspace.id)
        assertSpaceError(.currentSpaceCannotBeDeleted) {
            _ = try registry.deleteSpacePreservingDirectory(id: workspace.id)
        }

        try registry.requestSwitch(to: "default")
        let archive = try registry.deleteSpacePreservingDirectory(id: workspace.id)
        XCTAssertFalse(fileManager.fileExists(
            atPath: workspace.rootURL(pinBarRootURL: pinBarRoot).path))
        XCTAssertTrue(fileManager.spaceDirectoryExists(at: archive))
        XCTAssertNil(registry.space(id: workspace.id))
        XCTAssertEqual(registry.currentSpaceID, "default")
    }

    func testExistingSpaceDirectoryBlocksRegistrationAndLeavesRegistryUnchanged() throws {
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        let id = UUID().uuidString.lowercased()
        let existing = pinBarRoot.appendingPathComponent("Spaces/\(id)", isDirectory: true)
        try fileManager.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: existing.appendingPathComponent("marker.txt"))

        assertSpaceError(.pathAlreadyExists(existing.standardizedFileURL)) {
            _ = try registry.createSpace(name: "Conflict", id: id)
        }
        XCTAssertNil(registry.space(id: id))
        XCTAssertEqual(registry.spaces.count, 1)
        XCTAssertEqual(try String(contentsOf: existing.appendingPathComponent("marker.txt")),
                       "keep")
    }

    func testRejectsInvalidIDNameAndMissingSwitchTarget() throws {
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        assertSpaceError(.invalidSpaceID("Default")) {
            _ = try PinBarSpace(id: "Default", name: "Invalid")
        }
        assertSpaceError(.invalidName) {
            _ = try registry.createSpace(name: "   ")
        }
        assertSpaceError(.spaceNotFound("missing")) {
            try registry.requestSwitch(to: "missing")
        }
        assertSpaceError(.spaceNotFound("missing")) {
            try registry.renameSpace(id: "missing", to: "Missing")
        }
        assertSpaceError(.spaceNotFound("missing")) {
            try registry.deleteSpace(id: "missing")
        }
    }

    func testDirectoryDeletionFailureKeepsRetryableRegistrationAndReloadState() throws {
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot)
        let alpha = try registry.createSpace(name: "Retry Delete")
        let failing = DeleteSpaceFileManager()
        failing.failRemoval = true
        let retryRegistry = try SpaceRegistry(pinBarRootURL: pinBarRoot,
                                              fileManager: failing,
                                              secretCleanup: { _ in [] })
        let result = try retryRegistry.deleteSpace(id: alpha.id)
        XCTAssertTrue(result.pending)
        XCTAssertNotNil(result.errorDescription)
        XCTAssertNotNil(retryRegistry.space(id: alpha.id), "目录未删掉前不能丢失重试入口")
        XCTAssertEqual(retryRegistry.pendingDeletions.first?.space.id, alpha.id)
        XCTAssertTrue(fileManager.fileExists(atPath: alpha.rootURL(pinBarRootURL: pinBarRoot).path))

        let reloaded = try SpaceRegistry(pinBarRootURL: pinBarRoot,
                                         secretCleanup: { _ in [] })
        XCTAssertNotNil(reloaded.space(id: alpha.id))
        XCTAssertEqual(reloaded.pendingDeletions.count, 1)

        failing.failRemoval = false
        let completed = try reloaded.deleteSpace(id: alpha.id)
        XCTAssertFalse(completed.pending)
        XCTAssertNil(reloaded.space(id: alpha.id))
        XCTAssertTrue(reloaded.pendingDeletions.isEmpty)
        XCTAssertFalse(fileManager.fileExists(atPath: alpha.rootURL(pinBarRootURL: pinBarRoot).path))
    }

    func testKeychainPartialFailureLeavesOrphanPendingRecordAndAllowsRetry() throws {
        var failedServices = ["com.pinbar.app.space.service"]
        let registry = try SpaceRegistry(pinBarRootURL: pinBarRoot,
                                         secretCleanup: { _ in failedServices })
        let beta = try registry.createSpace(name: "Keychain Retry")
        let result = try registry.deleteSpace(id: beta.id)
        XCTAssertTrue(result.pending)
        XCTAssertEqual(result.remainingKeychainServices, failedServices)
        XCTAssertNil(registry.space(id: beta.id), "目录已删，活动列表不应继续显示")
        XCTAssertEqual(registry.pendingDeletions.first?.space.id, beta.id)
        XCTAssertTrue(registry.pendingDeletions.first?.keychainCleanupPending == true)

        // 即使 registry 已移除活动空间，也不能用同名 ID 绕过待清理状态。
        assertSpaceError(.deletionPending(beta.id)) {
            _ = try registry.createSpace(name: "Reuse", id: beta.id)
        }
        let reloaded = try SpaceRegistry(pinBarRootURL: pinBarRoot,
                                         secretCleanup: { _ in [] })
        XCTAssertNil(reloaded.space(id: beta.id))
        XCTAssertEqual(reloaded.pendingDeletions.count, 1)
        let completed = try reloaded.deleteSpace(id: beta.id)
        XCTAssertFalse(completed.pending)
        XCTAssertTrue(reloaded.pendingDeletions.isEmpty)
    }

    private func assertSpaceError(_ expected: SpaceError,
                                  file: StaticString = #filePath,
                                  line: UInt = #line,
                                  body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(error as? SpaceError, expected, file: file, line: line)
        }
    }
}

private final class DeleteSpaceFileManager: FileManager {
    var failRemoval = false

    override func removeItem(at URL: URL) throws {
        if failRemoval, URL.path.contains("/Spaces/") {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                          userInfo: [NSLocalizedDescriptionKey: "injected directory deletion failure"])
        }
        try super.removeItem(at: URL)
    }
}
