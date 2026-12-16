import XCTest
@testable import PinBar

final class BackupVaultTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var global: UserDefaults!
    private var suite: String!
    private var globalSuite: String!
    private var keychain: InMemoryMCPSecretStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PBVault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "PBVaultTests.\(UUID().uuidString)"
        globalSuite = suite + ".global"
        defaults = UserDefaults(suiteName: suite)
        global = UserDefaults(suiteName: globalSuite)
        defaults.removePersistentDomain(forName: suite)
        global.removePersistentDomain(forName: globalSuite)
        keychain = InMemoryMCPSecretStore()
        MockWebDAVServer.reset()
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        global.removePersistentDomain(forName: globalSuite)
        try? FileManager.default.removeItem(at: root)
        MockWebDAVServer.reset()
    }

    private func makeVault(id: String = "default",
                           coreExporter: (() throws -> Data)? = nil,
                           coreImporter: ((Data, Bool) -> Bool)? = nil,
                           webDAVClientFactory: (() throws -> PBWebDAVClient)? = nil) -> BackupVault {
        BackupVault(dataDirectory: root,
                    defaults: defaults,
                    globalDefaults: global,
                    spaceID: id,
                    registryRootURL: root,
                    iterations: 10_000,
                    keychain: keychain,
                    coreExporter: coreExporter,
                    coreImporter: coreImporter,
                    webDAVClientFactory: webDAVClientFactory)
    }

    private func importCoreIntoTestDefaults(_ data: Data, replace: Bool) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let encoded = object["preferences"] as? String,
              let plist = Data(base64Encoded: encoded),
              (try? PropertyListSerialization.propertyList(from: plist, format: nil)) != nil else {
            return false
        }
        var formatValue = PropertyListSerialization.PropertyListFormat.binary
        guard let values = try? PropertyListSerialization.propertyList(from: plist, options: [], format: &formatValue) as? [String: Any] else {
            return false
        }
        if replace { defaults.removePersistentDomain(forName: suite) }
        for (key, value) in values { defaults.set(value, forKey: key) }
        defaults.synchronize()
        return true
    }

    private func coreData() throws -> Data {
        let values: [String: Any] = [
            "pinbar.homeURL": "https://example.com",
            "pinbar.location.siteOverrides.v1": Data("{}".utf8),
            "proxyPassword": "must-not-be-backed-up",
            "pinbar.proxyPassword": "must-not-be-backed-up",
            "pinbar.mcp.token": "must-not-be-backed-up"
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        let object: [String: Any] = [
            "format": "PinBarBackup", "version": 1,
            "categories": ["preferences"],
            "preferences": plist.base64EncodedString(),
            "unexpectedSecret": "top-level-must-not-survive"
        ]
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testCreateListVerifyWrongPasswordAndTamperDetection() throws {
        let vault = makeVault()
        let snapshot = try vault.createSnapshot(password: "correct horse", coreDataOverride: coreData())
        XCTAssertEqual(try vault.listSnapshots().count, 1)
        XCTAssertNoThrow(try vault.verify(snapshot))
        XCTAssertNoThrow(try vault.verify(snapshot, password: "correct horse"))
        XCTAssertThrowsError(try vault.verify(snapshot, password: "wrong")) {
            guard case PBBackupCryptoError.wrongPassword = $0 else {
                return XCTFail("Unexpected error \($0)")
            }
        }

        var data = try Data(contentsOf: snapshot.archiveURL)
        data[data.count - 20] ^= 0xFF
        try data.write(to: snapshot.archiveURL)
        XCTAssertThrowsError(try vault.verify(snapshot))
    }

    func testRestorePreviewAndRetentionProtectSafetySnapshot() throws {
        let vault = makeVault()
        let first = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        let second = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        let preview = try vault.restorePreview(second, password: "pw")
        XCTAssertFalse(preview.categories.isEmpty)
        XCTAssertGreaterThan(preview.assetCount, 0)
        XCTAssertTrue(preview.canOverwriteCurrentSpace)

        let protectedDeleted = try vault.applyRetention(keeping: 1, excluding: [first.manifest.id])
        XCTAssertTrue(protectedDeleted.isEmpty, "保护快照不占用保留配额，因此另保留最新一份")
        XCTAssertEqual(Set(try vault.listSnapshots().map(\.manifest.id)),
                       Set([first.manifest.id, second.manifest.id]))

        let unprotectedDeleted = try vault.applyRetention(keeping: 1)
        XCTAssertEqual(unprotectedDeleted.map(\.manifest.id), [first.manifest.id],
                       "应删除较旧的 first，保留最新的 second")
        XCTAssertEqual(Set(try vault.listSnapshots().map(\.manifest.id)), [second.manifest.id])
    }

    func testAISecretsAndMCPSecretsAreNeverCollected() throws {
        let ai = root.appendingPathComponent("AI", isDirectory: true)
        let agent = root.appendingPathComponent("Agent", isDirectory: true)
        try FileManager.default.createDirectory(at: ai, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agent, withIntermediateDirectories: true)
        let aiConfig = """
        {"profiles":[{"id":"p","apiKey":"sk-secret","bearerToken":"bearer-secret",
                      "x-api-key":"x-api-secret","privateKey":"private-key-secret",
                      "baseURL":"https://alice:url-secret@example.com/v1?api_key=query-secret&region=cn"}],
         "apiKey":"top-secret","maxTokens":4096}
        """
        try aiConfig.write(to: ai.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        let server = MCPServerConfig(
            name: "remote", transport: .stdio, command: "npx",
            arguments: ["--token", "argument-secret", "--api-key=equals-secret",
                        "--header", "Authorization: Bearer header-secret",
                        "--header", "X-API-Key: plain-header-secret",
                        "--header=X-Auth-Token: equals-header-secret"],
            url: "https://example.com/mcp"
        )
        let store = MCPConfigStore(directoryURL: agent)
        let mcpData = try store.exportData([server])
        try mcpData.write(to: agent.appendingPathComponent("mcp.json"))
        let conversations = ai.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        try Data("conversation-body-保留正文".utf8).write(
            to: conversations.appendingPathComponent("conversation.json")
        )
        let gm = root.appendingPathComponent("gm-storage", isDirectory: true)
        try FileManager.default.createDirectory(at: gm, withIntermediateDirectories: true)
        try Data("must-not-be-backed-up".utf8).write(to: gm.appendingPathComponent("secret.db"))

        let vault = makeVault()
        let snapshot = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        let preview = try vault.restorePreview(snapshot, password: "pw")
        XCTAssertGreaterThan(preview.assetCount, 0)
        // Decrypting through the internal test hook verifies exact archived bytes.
        let allText = try vault.decryptedAssetTextForTesting(snapshot, password: "pw")
        for secret in ["sk-secret", "top-secret", "bearer-secret", "x-api-secret",
                       "private-key-secret", "url-secret", "query-secret",
                       "argument-secret", "equals-secret", "header-secret",
                       "plain-header-secret", "equals-header-secret"] {
            XCTAssertFalse(allText.contains(secret), "备份不得包含 \(secret)")
        }
        XCTAssertTrue(allText.contains("4096"), "非敏感模型参数不应被误删")
        XCTAssertFalse(allText.contains("mcp-secret"))
        XCTAssertFalse(allText.contains("must-not-be-backed-up"))
        XCTAssertTrue(allText.contains("conversation-body-保留正文"), "会话正文属于允许备份的用户数据")
    }

    func testRestoreWritesTestSpaceAndCreatesPreRestoreSnapshot() throws {
        let vault = makeVault(coreExporter: { try self.coreData() },
                              coreImporter: { data, replace in self.importCoreIntoTestDefaults(data, replace: replace) })
        let snapshot = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        defaults.set("old-value", forKey: "pinbar.homeURL")
        let result = try vault.restore(snapshot, password: "pw")
        XCTAssertTrue(result.restartRequired)
        XCTAssertNotNil(result.safetySnapshot)
        XCTAssertEqual(defaults.string(forKey: "pinbar.homeURL"), "https://example.com")
        XCTAssertTrue(vault.requiresRestartAfterRestore)
        vault.clearRestartMarker()
        XCTAssertFalse(vault.requiresRestartAfterRestore)
    }

    func testFailedCoreImportRollsBackDefaultsAndReplacedFiles() throws {
        let workspaces = root.appendingPathComponent("Workspaces", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaces, withIntermediateDirectories: true)
        let oldWorkspace = Data("old-workspace".utf8)
        try oldWorkspace.write(to: workspaces.appendingPathComponent("workspaces.json"))
        let vault = makeVault(coreImporter: { data, replace in
            _ = self.importCoreIntoTestDefaults(data, replace: replace)
            self.defaults.set("temporary-new-value", forKey: "pinbar.homeURL")
            self.defaults.set(true, forKey: "pinbar.adBlockEnabled")
            return false
        })
        let snapshot = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        defaults.set("old-value", forKey: "pinbar.homeURL")
        defaults.removeObject(forKey: "pinbar.adBlockEnabled")
        try Data("current-workspace".utf8).write(to: workspaces.appendingPathComponent("workspaces.json"))

        XCTAssertThrowsError(try vault.restore(snapshot, password: "pw"))
        XCTAssertEqual(defaults.string(forKey: "pinbar.homeURL"), "old-value")
        XCTAssertNil(defaults.object(forKey: "pinbar.adBlockEnabled"))
        let restored = try String(contentsOf: workspaces.appendingPathComponent("workspaces.json"))
        XCTAssertEqual(restored, "current-workspace", "失败后应恢复恢复前的当前文件，而非归档旧文件")
        XCTAssertFalse(vault.requiresRestartAfterRestore)
    }

    func testDiskMoveFailureKeepsExistingWorkspaceAndDefaults() throws {
        let workspaces = root.appendingPathComponent("Workspaces", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaces, withIntermediateDirectories: true)
        let currentFile = workspaces.appendingPathComponent("workspaces.json")
        try Data("current-workspace".utf8).write(to: currentFile)
        let failing = FailingWorkspaceMoveFileManager()
        let vault = BackupVault(dataDirectory: root, defaults: defaults, globalDefaults: global,
                                spaceID: "default", registryRootURL: root, iterations: 10_000,
                                keychain: keychain, fileManager: failing)
        // 快照包含当前 Workspaces；随后改变当前文件，使恢复失败时必须还原新内容。
        let snapshot = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        try Data("before-failure".utf8).write(to: currentFile)
        defaults.set("old-value", forKey: "pinbar.homeURL")

        XCTAssertThrowsError(try vault.restore(snapshot, password: "pw"))
        XCTAssertEqual(try String(contentsOf: currentFile), "before-failure")
        XCTAssertEqual(defaults.string(forKey: "pinbar.homeURL"), "old-value")
        XCTAssertFalse(vault.requiresRestartAfterRestore)
    }

    func testMergeAsNewSpaceUsesIndependentSuiteAndDoesNotSwitchCurrent() throws {
        let vault = makeVault()
        let snapshot = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        let newID = try vault.mergeAsNewSpace(snapshot, password: "pw", name: "Restored")
        XCTAssertNotEqual(newID, "default")
        let newDefaults = try XCTUnwrap(UserDefaults(suiteName: SpaceContext.suiteName(for: newID)))
        XCTAssertEqual(newDefaults.string(forKey: "pinbar.homeURL"), "https://example.com")
        XCTAssertEqual(vault.spaceID, "default")
        let registry = try SpaceRegistry(pinBarRootURL: root)
        XCTAssertNotNil(registry.space(id: newID))
        XCTAssertEqual(registry.currentSpaceID, "default")
        newDefaults.removePersistentDomain(forName: SpaceContext.suiteName(for: newID))
    }

    func testMergeRestoresBookmarksSitesSessionsScriptsAndAdblockData() throws {
        let vault = makeVault()
        let preferences = try PropertyListSerialization.data(
            fromPropertyList: ["pinbar.homeURL": "https://merged.example"],
            format: .binary, options: 0
        )
        let adblock = Data("{\"subscriptions\":[]}".utf8)
        var core: [String: Any] = [
            "format": "PinBarBackup", "version": 2, "categories": ["preferences", "bookmarks"],
            "preferences": preferences.base64EncodedString(),
            "bookmarks": [["id": "b1", "title": "Example", "url": "https://example.com"]],
            "siteOverrides": ["example.com": ["zoom": 1.2]],
            "adWhitelist": ["allowed.example"],
            "adblockEnhancements": adblock.base64EncodedString(),
            "tabSession": ["tabs": [["url": "https://tab.example"]], "activeIndex": 0]
        ]
        let scriptID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let script = UserScript(id: scriptID, name: "Script")
        core["scripts"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([script]))
        let coreData = try JSONSerialization.data(withJSONObject: core)
        let snapshot = try vault.createSnapshot(password: "pw", coreDataOverride: coreData)
        let newID = try vault.mergeAsNewSpace(snapshot, password: "pw", name: "Full merge")
        defer {
            UserDefaults(suiteName: SpaceContext.suiteName(for: newID))?
                .removePersistentDomain(forName: SpaceContext.suiteName(for: newID))
        }
        let newDefaults = try XCTUnwrap(UserDefaults(suiteName: SpaceContext.suiteName(for: newID)))
        func json(_ key: String) -> Any? {
            guard let data = newDefaults.data(forKey: key) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }
        XCTAssertNotNil(json("pinbar.bookmarks.v1"))
        XCTAssertNotNil(json("pinbar.siteOverrides"))
        XCTAssertEqual(newDefaults.stringArray(forKey: "pinbar.adBlockWhitelist"), ["allowed.example"])
        XCTAssertNotNil(json("pinbar.tabs.v1"))
        XCTAssertTrue(newDefaults.bool(forKey: "pinbar.tabSession.importPending"))
        let targetRoot = root.appendingPathComponent("Spaces/\(newID)", isDirectory: true)
        let scriptStore = ScriptStore(fileURL: targetRoot.appendingPathComponent("scripts.json"))
        XCTAssertEqual(scriptStore.scripts.count, 1)
        XCTAssertEqual(scriptStore.scripts.first?.id, UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        XCTAssertEqual(try Data(contentsOf: targetRoot.appendingPathComponent("adblock-enhancements.json")),
                       adblock)
    }

    @MainActor
    func testWebDAVDownloadWithoutSidecarVerifiesPlaintextHashAndRejectsTampering() async throws {
        let source = makeVault()
        let snapshot = try source.createSnapshot(password: "pw", coreDataOverride: coreData())
        let archiveURL = root.appendingPathComponent("Backups")
            .appendingPathComponent(snapshot.manifest.archiveFile)
        let archive = try Data(contentsOf: archiveURL)
        let remotePath = "archives/v1/default/r00000000000000000001-test.pbc"

        func client() throws -> PBWebDAVClient {
            let configuration = MockWebDAVServer.configuration()
            return try PBWebDAVClient(
                baseURL: URL(string: "https://dav.example/remote.php/dav/files/alice")!,
                directory: "backups",
                sessionConfiguration: configuration
            )
        }
        var downloaded = archive
        MockWebDAVServer.handler = { request in
            if request.method == "GET", request.path.hasSuffix(".pbc.json") {
                return .response(status: 404, body: Data())
            }
            if request.method == "GET", request.path.hasSuffix(".pbc") {
                return .response(status: 200, body: downloaded)
            }
            return .response(status: 500, body: Data())
        }
        let vault = makeVault(webDAVClientFactory: { try client() })
        let remote = BackupVault.WebDAVRemoteSnapshot(
            path: remotePath, fileName: (remotePath as NSString).lastPathComponent,
            revision: 1, size: Int64(archive.count), lastModified: nil, manifest: nil
        )
        let restored = try await vault.downloadRemote(remote, password: "pw")
        XCTAssertEqual(restored.manifest.plaintextSHA256, snapshot.manifest.plaintextSHA256)
        XCTAssertEqual(restored.manifest.revision, 1)

        downloaded[downloaded.count / 2] ^= 0xFF
        do {
            _ = try await vault.downloadRemote(remote, password: "pw")
            XCTFail("篡改密文必须失败")
        } catch {
            XCTAssertTrue(error is PBBackupCryptoError || error is BackupVault.VaultError,
                           "应报告解密或完整性错误，实际 \(error)")
        }
    }

    @MainActor
    func testRemoteVersionsIncludeOtherDevicesAndRejectCiphertextMismatch() async throws {
        let vault = makeVault()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let contentHash = String(repeating: "a", count: 64)
        let expectedCipherHash = String(repeating: "b", count: 64)
        let cloud = try PBCloudArchiveManifest(
            spaceID: "default",
            archiveID: "other-device",
            deviceID: "other-mac",
            revision: 7,
            updatedAt: now,
            contentHash: contentHash,
            ciphertextHash: expectedCipherHash,
            encryptedByteCount: 123
        )
        let manifestData = try JSONEncoder().encode(cloud)
        let manifestHref = "/remote/dav/backups/manifests/v1/default/other-device.json"

        func client() throws -> PBWebDAVClient {
            let configuration = MockWebDAVServer.configuration()
            return try PBWebDAVClient(
                baseURL: URL(string: "https://dav.example/remote/dav/files/alice")!,
                directory: "backups",
                sessionConfiguration: configuration
            )
        }

        MockWebDAVServer.handler = { request in
            if request.method == "PROPFIND", request.path.contains("/manifests/v1/default") {
                return .response(status: 207, body: Data("""
                <?xml version="1.0" encoding="utf-8"?>
                <d:multistatus xmlns:d="DAV:">
                  <d:response>
                    <d:href>\(manifestHref)</d:href>
                    <d:propstat><d:prop>
                      <d:getcontentlength>456</d:getcontentlength>
                      <d:resourcetype/>
                    </d:prop></d:propstat>
                  </d:response>
                </d:multistatus>
                """.utf8))
            }
            if request.method == "GET", request.path.hasSuffix("/other-device.json") {
                return .response(status: 200, body: manifestData)
            }
            // 本机历史目录在该测试中不存在；其他设备的 current manifest 仍应保留。
            return .response(status: 404, body: Data())
        }

        let remoteVault = makeVault(webDAVClientFactory: { try client() })
        let versions = try await remoteVault.listRemoteSnapshots()
        let remote = try XCTUnwrap(versions.first { $0.cloudManifest?.archiveID == "other-device" })
        XCTAssertEqual(remote.revision, 7)
        XCTAssertTrue(remote.path.contains("archives/v1/default/other-device/"))
        XCTAssertEqual(remote.size, 123)

        let snapshot = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        let archiveURL = root.appendingPathComponent("Backups")
            .appendingPathComponent(snapshot.manifest.archiveFile)
        let archive = try Data(contentsOf: archiveURL)
        MockWebDAVServer.handler = { request in
            if request.method == "GET", request.path == remote.path || request.path.hasSuffix(".pbc") {
                return .response(status: 200, body: archive)
            }
            return .response(status: 404, body: Data())
        }
        do {
            _ = try await remoteVault.downloadRemote(remote, password: "pw")
            XCTFail("云端 ciphertext hash 不符时必须拒绝")
        } catch let error as BackupVault.VaultError {
            guard case .checksumMismatch = error else {
                return XCTFail("应为 checksumMismatch，实际 \(error)")
            }
        }
    }

    func testCoreOverrideAlsoFiltersPreferencesAndCreatesEmptyDirectories() throws {
        let skills = root.appendingPathComponent("Skills", isDirectory: true)
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        let vault = makeVault()
        let snapshot = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        let text = try vault.decryptedAssetTextForTesting(snapshot, password: "pw")
        XCTAssertFalse(text.contains("must-not-be-backed-up"))
        XCTAssertFalse(text.contains("top-level-must-not-survive"))

        let newID = try vault.mergeAsNewSpace(snapshot, password: "pw", name: "Empty dirs")
        defer {
            UserDefaults(suiteName: SpaceContext.suiteName(for: newID))?
                .removePersistentDomain(forName: SpaceContext.suiteName(for: newID))
        }
        let target = root.appendingPathComponent("Spaces/\(newID)/Skills", isDirectory: true)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testLowKDFArchiveIsRejectedByProductionPolicyWithoutTestInjection() throws {
        let testingVault = makeVault()
        let snapshot = try testingVault.createSnapshot(password: "pw", coreDataOverride: coreData())
        let productionLike = BackupVault(
            dataDirectory: root, defaults: defaults, globalDefaults: global,
            spaceID: "default", registryRootURL: root, iterations: nil,
            keychain: keychain
        )
        XCTAssertThrowsError(try productionLike.verify(snapshot, password: "pw")) { error in
            guard case BackupVault.VaultError.invalidPayload = error else {
                return XCTFail("应拒绝低 KDF 档案，实际 \(error)")
            }
        }
    }

    @MainActor
    func testReadOnlyRemoteSpaceCannotDeleteAtAPIBoundary() async throws {
        let vault = makeVault()
        vault.remoteSpaceIDOverride = "other-space"
        let remote = BackupVault.WebDAVRemoteSnapshot(
            path: "archives/v1/other-space/other/r1.pbc",
            fileName: "r1.pbc", revision: 1, size: 1, lastModified: nil, manifest: nil
        )
        do {
            try await vault.deleteRemote(remote)
            XCTFail("只读浏览其他空间时不得删除")
        } catch let error as BackupVault.VaultError {
            guard case .readOnlyRemoteSpace = error else {
                return XCTFail("应为 readOnlyRemoteSpace，实际 \(error)")
            }
        }
    }

    @MainActor
    func testDeleteRejectsForeignSpacePathBeforeNetworkOrManifestMutation() async throws {
        let vault = makeVault(id: "space-a")
        let foreignPath = "archives/v1/space-b/full-v1/r00000000000000000001-b.pbc"
        var deleteRequests = 0
        MockWebDAVServer.handler = { request in
            if request.method == "DELETE" { deleteRequests += 1 }
            return .response(status: 204, body: Data())
        }
        let remote = BackupVault.WebDAVRemoteSnapshot(
            path: foreignPath, fileName: "b.pbc", revision: 1,
            size: 1, lastModified: nil, manifest: nil
        )

        do {
            try await vault.deleteRemote(remote, expectedSpaceID: "space-a")
            XCTFail("必须拒绝跨空间 archive")
        } catch let error as BackupVault.VaultError {
            guard case .spaceMismatch(let expected, let actual) = error else {
                return XCTFail("应为 spaceMismatch，实际 \(error)")
            }
            XCTAssertEqual(expected, "space-a")
            XCTAssertEqual(actual, foreignPath)
        }
        XCTAssertEqual(deleteRequests, 0)
        XCTAssertFalse(MockWebDAVServer.requests.contains { $0.method == "DELETE" })
    }

    @MainActor
    func testDeleteRejectsCloudManifestFromAnotherSpaceEvenWithMatchingPath() async throws {
        let vault = makeVault(id: "space-a")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let foreign = try PBCloudArchiveManifest(
            spaceID: "space-b", archiveID: "full-v1", deviceID: "mac-b",
            revision: 1, updatedAt: date, contentHash: String(repeating: "a", count: 64)
        )
        let layout = try PBCloudArchiveLayout(spaceID: "space-a")
        let path = try layout.archiveDirectory(archiveID: foreign.archiveID)
            + "/r00000000000000000001-\(String(foreign.contentHash.prefix(16))).pbc"
        let remote = BackupVault.WebDAVRemoteSnapshot(
            path: path, fileName: (path as NSString).lastPathComponent,
            revision: 1, size: 1, lastModified: date,
            manifest: nil, cloudManifest: foreign
        )

        do {
            try await vault.deleteRemote(remote, expectedSpaceID: "space-a")
            XCTFail("manifest spaceID 与路径不一致时必须拒绝")
        } catch let error as BackupVault.VaultError {
            guard case .spaceMismatch = error else {
                return XCTFail("应为 spaceMismatch，实际 \(error)")
            }
        }
        XCTAssertFalse(MockWebDAVServer.requests.contains { $0.method == "DELETE" })
    }

    @MainActor
    func testDeleteCurrentManifestPreconditionFailureStopsBeforeArchiveDeletion() async throws {
        let vault = makeVault()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let cloud = try PBCloudArchiveManifest(
            spaceID: "default", archiveID: "full-v1", deviceID: "mac-a",
            revision: 7, updatedAt: date, contentHash: String(repeating: "b", count: 64),
            ciphertextHash: String(repeating: "c", count: 64), encryptedByteCount: 42
        )
        let layout = try PBCloudArchiveLayout(spaceID: "default")
        let archivePath = try layout.archivePath(for: cloud)
        let manifestData = try JSONEncoder().encode(cloud)
        var archiveDeleteCount = 0
        MockWebDAVServer.handler = { request in
            switch request.method {
            case "GET" where request.path.contains("/manifests/"):
                return .response(status: 200, headers: ["ETag": "\"current-etag-7\""],
                                 body: manifestData)
            case "DELETE" where request.path.contains("/manifests/"):
                XCTAssertEqual(request.ifMatch, "\"current-etag-7\"")
                return .response(status: 412)
            case "DELETE":
                archiveDeleteCount += 1
                return .response(status: 204)
            default:
                return .response(status: 500)
            }
        }
        let clientVault = makeVault(webDAVClientFactory: {
            try PBWebDAVClient(
                baseURL: URL(string: "https://dav.example/remote.php/dav/files/me")!,
                directory: "backups",
                sessionConfiguration: MockWebDAVServer.configuration()
            )
        })
        let remote = BackupVault.WebDAVRemoteSnapshot(
            path: archivePath, fileName: (archivePath as NSString).lastPathComponent,
            revision: 7, size: 42, lastModified: date, manifest: nil, cloudManifest: cloud
        )
        do {
            try await clientVault.deleteRemote(remote)
            XCTFail("412 必须中止删除")
        } catch let error as BackupVault.VaultError {
            guard case .remoteManifestChanged = error else {
                return XCTFail("应为 remoteManifestChanged，实际 \(error)")
            }
        }
        XCTAssertEqual(archiveDeleteCount, 0)
        XCTAssertFalse(MockWebDAVServer.requests.contains {
            $0.method == "DELETE" && !$0.path.contains("/manifests/")
        })
    }

    @MainActor
    func testRemoteSpaceSwitchDropsDelayedOldGenerationFromUI() async throws {
        let registry = try SpaceRegistry(pinBarRootURL: root)
        let spaceA = try XCTUnwrap(registry.space(id: SpaceID.defaultSpaceID))
        let spaceB = try registry.createSpace(name: "B")
        let vault = makeVault(id: spaceA.id, webDAVClientFactory: {
            try PBWebDAVClient(
                baseURL: URL(string: "https://dav.example/remote.php/dav/files/me")!,
                directory: "backups",
                sessionConfiguration: MockWebDAVServer.configuration()
            )
        })
        try vault.saveWebDAVConfiguration(BackupVault.WebDAVConfiguration(
            baseURL: "https://dav.example/remote.php/dav/files/me",
            directory: "backups"
        ))
        let settings = BackupSettingsSection(vault: vault, registry: registry)
        _ = settings.makeView()
        MockWebDAVServer.handler = nil
        await settings.testing_waitForRemoteListGeneration()

        let hasStartedB = XCTestExpectation(description: "B request started")
        let hasStartedA = XCTestExpectation(description: "A request started")
        MockWebDAVServer.handler = { request in
            guard request.method == "PROPFIND" else {
                return .response(status: 404, body: Data())
            }
            if request.path.contains("/manifests/v1/\(spaceB.id)") {
                hasStartedB.fulfill()
                Thread.sleep(forTimeInterval: 0.25)
                let href = "/remote/dav/backups/manifests/v1/\(spaceB.id)/full-v1.json"
                return .response(status: 207, body: Data("""
                <?xml version="1.0" encoding="utf-8"?>
                <d:multistatus xmlns:d="DAV:"><d:response>
                  <d:href>\(href)</d:href><d:propstat><d:prop>
                  <d:getcontentlength>1</d:getcontentlength><d:resourcetype/>
                  </d:prop></d:propstat>
                </d:response></d:multistatus>
                """.utf8))
            }
            if request.path.contains("/manifests/v1/\(spaceA.id)") {
                hasStartedA.fulfill()
            }
            return .response(status: 404, body: Data())
        }

        settings.testing_selectRemoteSpace(id: spaceB.id)
        await fulfillment(of: [hasStartedB], timeout: 2)
        settings.testing_selectRemoteSpace(id: spaceA.id)
        await fulfillment(of: [hasStartedA], timeout: 2)
        try await Task.sleep(nanoseconds: 400_000_000)
        await settings.testing_waitForRemoteListGeneration()
        XCTAssertTrue(settings.testing_remoteSnapshotPaths.isEmpty,
                      "过期 B 响应不得在切回 A 后进入 A 的可删除列表")
        XCTAssertEqual(vault.remoteSpaceIDOverride, nil)
    }

    func testScheduleAdvancesAfterSuccessFailureAndOff() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(BackupVault.Schedule.daily.nextScheduledDate(after: now, succeeded: true),
                       now.addingTimeInterval(86_400))
        XCTAssertEqual(BackupVault.Schedule.weekly.nextScheduledDate(after: now, succeeded: true),
                       now.addingTimeInterval(7 * 86_400))
        XCTAssertEqual(BackupVault.Schedule.daily.nextScheduledDate(after: now, succeeded: false),
                       now.addingTimeInterval(15 * 60))
        XCTAssertNil(BackupVault.Schedule.off.nextScheduledDate(after: now, succeeded: true))
    }

    @MainActor
    func testUploadUsesETagFromSameManifestGETWithoutPROPFIND() async throws {
        let vault = makeVault()
        let first = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        let second = try vault.createSnapshot(password: "pw", coreDataOverride: coreData())
        XCTAssertEqual(second.revision, first.revision + 1)
        let remote = try PBCloudArchiveManifest(
            spaceID: "default", archiveID: "full-v1", deviceID: "other-mac",
            revision: first.revision, updatedAt: first.createdAt,
            contentHash: first.manifest.plaintextSHA256,
            ciphertextHash: first.manifest.sha256,
            encryptedByteCount: first.manifest.byteCount
        )
        let remoteData = try JSONEncoder().encode(remote)
        var manifestIfMatch: String?
        MockWebDAVServer.handler = { request in
            switch request.method {
            case "GET" where request.path.contains("/manifests/"):
                return .response(status: 200, headers: ["ETag": "\"get-etag-1\""], body: remoteData)
            case "PUT":
                if request.path.contains("/manifests/") { manifestIfMatch = request.ifMatch }
                return .response(status: 204, body: Data())
            case "MKCOL":
                return .response(status: 201, body: Data())
            default:
                return .response(status: 500, body: Data())
            }
        }
        defaults.set(first.revision, forKey: "pinbar.backup.webdav.baseRevision.v1")
        let clientVault = makeVault(webDAVClientFactory: {
            try PBWebDAVClient(
                baseURL: URL(string: "https://dav.example/remote.php/dav/files/me")!,
                directory: "backups",
                sessionConfiguration: MockWebDAVServer.configuration()
            )
        })
        if case .uploaded = try await clientVault.upload(second, password: "pw") {
            // Expected.
        } else {
            XCTFail("应完成基于 r1 的上传")
        }
        XCTAssertEqual(manifestIfMatch, "\"get-etag-1\"")
        XCTAssertFalse(MockWebDAVServer.requests.contains { $0.method == "PROPFIND" })
    }

    func testConcurrentVaultInstancesAllocateUniqueRevisionsAndRetainNewestSnapshot() throws {
        // 每个实例使用独立 UserDefaults suite，强制 revision 只能由磁盘 sidecar
        // 与跨实例文件锁协调，避免共享 defaults 掩盖竞态。
        let count = 6
        let start = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        let lock = NSLock()
        var snapshots: [BackupVault.Snapshot] = []
        var errors: [Error] = []

        for index in 0..<count {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                start.wait()
                let suite = "\(self.suite!).worker.\(index)"
                let defaults = UserDefaults(suiteName: suite)!
                defer { defaults.removePersistentDomain(forName: suite) }
                let vault = BackupVault(
                    dataDirectory: self.root,
                    defaults: defaults,
                    globalDefaults: self.global,
                    spaceID: "default",
                    registryRootURL: self.root,
                    iterations: 10_000,
                    keychain: self.keychain,
                    coreExporter: { try self.coreData() },
                    coreImporter: { _, _ in true }
                )
                do {
                    let snapshot = try vault.createSnapshot(password: "pw",
                                                            coreDataOverride: self.coreData())
                    lock.lock()
                    snapshots.append(snapshot)
                    lock.unlock()
                } catch {
                    lock.lock()
                    errors.append(error)
                    lock.unlock()
                }
            }
        }
        for _ in 0..<count { start.signal() }
        XCTAssertEqual(group.wait(timeout: .now() + 90), .success)
        XCTAssertTrue(errors.isEmpty, "并发创建失败：\(errors)")
        let revisions = snapshots.map(\.revision).sorted()
        XCTAssertEqual(revisions, Array(1...UInt64(count)))

        let vault = makeVault(coreExporter: { try self.coreData() },
                              coreImporter: { data, replace in
            self.importCoreIntoTestDefaults(data, replace: replace)
        })
        let listed = try vault.listSnapshots()
        XCTAssertEqual(listed.count, count)
        XCTAssertEqual(Set(listed.map(\.revision)).count, count)
        let newest = try XCTUnwrap(listed.first)
        let retentionGroup = DispatchGroup()
        let retentionLock = NSLock()
        var retentionErrors: [Error] = []
        var removedCount = 0
        for _ in 0..<3 {
            retentionGroup.enter()
            DispatchQueue.global().async {
                defer { retentionGroup.leave() }
                do {
                    let removed = try vault.applyRetention(keeping: 2)
                    retentionLock.lock()
                    removedCount += removed.count
                    retentionLock.unlock()
                } catch {
                    retentionLock.lock()
                    retentionErrors.append(error)
                    retentionLock.unlock()
                }
            }
        }
        XCTAssertEqual(retentionGroup.wait(timeout: .now() + 30), .success)
        XCTAssertTrue(retentionErrors.isEmpty)
        XCTAssertEqual(removedCount, count - 2)
        XCTAssertEqual(try vault.listSnapshots().count, 2)

        let removed = try vault.applyRetention(keeping: 1)
        XCTAssertEqual(removed.count, 1)
        XCTAssertEqual(try vault.listSnapshots().map(\.id), [newest.id])

        // 两个跨实例恢复串行执行，各自的 preRestore 安全快照都必须保留。
        let safety = try vault.createSnapshot(password: "pw", kind: .manual,
                                              coreDataOverride: coreData())
        let restoreVault = makeVault(coreImporter: { _, _ in true })
        let restoreGroup = DispatchGroup()
        let restoreLock = NSLock()
        var restoreResults: [BackupVault.RestoreResult] = []
        var restoreErrors: [Error] = []
        for _ in 0..<2 {
            restoreGroup.enter()
            DispatchQueue.global().async {
                defer { restoreGroup.leave() }
                do {
                    let result = try restoreVault.restore(newest, password: "pw")
                    restoreLock.lock()
                    restoreResults.append(result)
                    restoreLock.unlock()
                } catch {
                    restoreLock.lock()
                    restoreErrors.append(error)
                    restoreLock.unlock()
                }
            }
        }
        XCTAssertEqual(restoreGroup.wait(timeout: .now() + 60), .success)
        XCTAssertTrue(restoreErrors.isEmpty, "并发恢复失败：\(restoreErrors)")
        XCTAssertEqual(restoreResults.count, 2)
        for result in restoreResults {
            let safetySnapshot = try XCTUnwrap(result.safetySnapshot)
            XCTAssertTrue(FileManager.default.fileExists(atPath: safetySnapshot.archiveURL.path))
            XCTAssertNoThrow(try vault.verify(safetySnapshot))
        }
        XCTAssertNoThrow(try vault.verify(safety))
    }

    func testProductionKDFPolicyRemainsStrong() {
        XCTAssertGreaterThanOrEqual(PBBackupCrypto.productionIterations, 600_000)
    }
}



private final class FailingWorkspaceMoveFileManager: FileManager {
    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        if dstURL.path.hasSuffix("/Workspaces"),
           srcURL.path.contains(".restore-") == false,
           dstURL.path.contains("/old/replaced/") == false {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                          userInfo: [NSLocalizedDescriptionKey: "injected disk failure"])
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }
}
