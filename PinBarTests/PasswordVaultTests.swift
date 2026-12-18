import XCTest
import CryptoKit
@testable import PinBar

final class MockPasswordVaultKeychain: PasswordVaultKeychainStoring {
    var value: Data?
    var autofillValue: Data?
    var saveCount = 0
    var autofillSaveCount = 0
    var deleteCount = 0
    var loadError: Error?
    var biometricAuthenticated = true
    var biometricError: Error?
    var deviceAuthenticated = false
    var deviceFallbackError: Error?
    var domainState: Data?
    private(set) var biometricCount = 0
    private(set) var fallbackCount = 0
    private(set) var loadCount = 0
    private(set) var autofillLoadCount = 0

    func biometryDomainState() -> Data? { domainState }

    func authenticateForBiometrics(reason: String) async throws -> Bool {
        biometricCount += 1
        if let biometricError { throw biometricError }
        return biometricAuthenticated
    }

    func authenticateForDeviceFallback(reason: String) async throws -> Bool {
        fallbackCount += 1
        if let deviceFallbackError { throw deviceFallbackError }
        return deviceAuthenticated
    }

    func hasBiometricKey() throws -> Bool { value != nil }

    func loadBiometricKey() throws -> Data? {
        loadCount += 1
        if let loadError { throw loadError }
        return value
    }

    func saveBiometricKey(_ data: Data) throws {
        saveCount += 1
        value = data
    }

    func deleteBiometricKey() throws {
        deleteCount += 1
        value = nil
    }

    func loadAutofillKey() throws -> Data? {
        autofillLoadCount += 1
        return autofillValue
    }

    func saveAutofillKey(_ data: Data) throws {
        autofillSaveCount += 1
        autofillValue = data
    }
}

@MainActor
final class PasswordVaultTests: XCTestCase {
    private var directory: URL!
    private var keychain: MockPasswordVaultKeychain!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasswordVaultTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directory = directory.appendingPathComponent("vault", isDirectory: true)
        keychain = MockPasswordVaultKeychain()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
        keychain = nil
    }

    private func makeStore(iterations: Int = 10_000) -> PasswordVaultStore {
        PasswordVaultStore(directoryURL: directory, keychain: keychain, iterations: iterations)
    }

    func testSetupEncryptsEntriesAndWrongPasswordCannotUnlock() throws {
        let store = makeStore()
        XCTAssertEqual(store.state, .notSetup)
        let recovery = try store.setup(masterPassword: "correct horse battery")
        XCTAssertFalse(recovery.isEmpty)
        let entry = PasswordEntry(title: "Example", username: "alice@example.com",
                                  password: "super-secret-password", website: "https://example.com",
                                  notes: "very secret note")
        try store.add(entry)

        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        XCTAssertEqual(directoryAttributes[.posixPermissions] as? NSNumber, 0o700)
        let files = try FileManager.default.contentsOfDirectory(at: directory,
                                                                includingPropertiesForKeys: nil)
        for file in files {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o600)
        }
        let data = try files.reduce(Data()) { $0 + (try Data(contentsOf: $1)) }
        XCTAssertNil(data.range(of: "super-secret-password".data(using: .utf8)!))
        XCTAssertNil(data.range(of: "very secret note".data(using: .utf8)!))

        let fileURL = directory.appendingPathComponent("global-vault-v1.json")
        let fileData = try Data(contentsOf: fileURL)
        let fileObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: fileData) as? [String: Any])
        let catalog = try XCTUnwrap(fileObject["catalog"] as? [[String: Any]])
        XCTAssertEqual(catalog.count, 1)
        XCTAssertEqual(catalog.first?["title"] as? String, "Example")
        XCTAssertEqual(catalog.first?["username"] as? String, "alice@example.com")
        XCTAssertEqual(catalog.first?["website"] as? String, "https://example.com")

        var objectWithoutCatalog = fileObject
        objectWithoutCatalog.removeValue(forKey: "catalog")
        let protectedData = try JSONSerialization.data(withJSONObject: objectWithoutCatalog)
        XCTAssertNil(protectedData.range(of: "alice@example.com".data(using: .utf8)!),
                     "账号只允许出现在明确的锁定目录中，不得进入未加密的其他字段")

        store.lock()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(store.catalog.map(\.username), ["alice@example.com"])
        XCTAssertTrue(store.matchingEntries(for: URL(string: "https://example.com")!).isEmpty)
        XCTAssertThrowsError(try store.unlock(masterPassword: "wrong password")) { error in
            guard case PasswordVaultError.invalidPassword = error else {
                return XCTFail("错误密码应返回 invalidPassword，实际 \(error)")
            }
        }
        XCTAssertEqual(store.state, .locked)
        XCTAssertEqual(store.catalog.count, 1)
        try store.unlock(masterPassword: "correct horse battery")
        XCTAssertEqual(store.entries.map(\.password), ["super-secret-password"])

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.state, .locked)
        XCTAssertTrue(reloaded.entries.isEmpty)
        XCTAssertEqual(reloaded.catalog.map(\.username), ["alice@example.com"])
        try reloaded.unlock(masterPassword: "correct horse battery")
        XCTAssertEqual(reloaded.entries.map(\.password), ["super-secret-password"])
    }

    func testCatalogTracksSuccessfulUpdatesAndDeletes() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        let original = PasswordEntry(title: "Original", username: "alice",
                                     password: "secret", website: "https://example.com")
        try store.add(original)
        XCTAssertEqual(store.catalog, [PasswordCatalogEntry(original)])

        var changed = original
        changed.title = "Renamed"
        changed.username = "bob@example.com"
        changed.website = "https://renamed.example"
        try store.update(changed)
        XCTAssertEqual(store.catalog, [PasswordCatalogEntry(changed)])

        store.lock()
        XCTAssertEqual(store.catalog.map(\.title), ["Renamed"])
        try store.unlock(masterPassword: "master password")
        try store.delete(id: original.id)
        XCTAssertTrue(store.catalog.isEmpty)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testLockedFillDecryptsOnlyRequestedEntryWithoutUnlockingVault() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        let first = PasswordEntry(title: "Example", username: "alice@example.com",
                                  password: "first-secret", website: "https://example.com",
                                  notes: "private note")
        let second = PasswordEntry(title: "Other", username: "bob@example.com",
                                   password: "second-secret", website: "https://other.example")
        try store.add(first)
        try store.add(second)
        XCTAssertEqual(keychain.autofillSaveCount, 1)
        XCTAssertEqual(keychain.autofillValue?.count, 32)

        store.lock()
        let target = try XCTUnwrap(URL(string: "https://example.com/login"))
        let otherSite = try XCTUnwrap(URL(string: "https://other.example"))
        XCTAssertEqual(store.state, .locked)
        XCTAssertEqual(store.matchingCatalogEntries(for: target).map(\.id), [first.id])

        let resolved = try store.entryForFill(id: first.id, targetURL: target)
        XCTAssertEqual(resolved?.password, "first-secret")
        XCTAssertEqual(resolved?.notes, "private note")
        XCTAssertNil(try store.entryForFill(id: first.id, targetURL: otherSite))
        XCTAssertNil(try store.entryForFill(id: second.id, targetURL: target))
        XCTAssertEqual(store.state, .locked)
        XCTAssertTrue(store.entries.isEmpty)

        keychain.autofillValue = nil
        XCTAssertThrowsError(try store.entryForFill(id: first.id, targetURL: target)) { error in
            XCTAssertEqual(error as? PasswordVaultError, .autofillKeyUnavailable)
        }
    }

    func testLegacyFileWithoutCatalogDecodesAndMigratesAfterUnlock() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        let entry = PasswordEntry(title: "Legacy", username: "legacy@example.com",
                                  password: "legacy-secret", website: "https://legacy.example")
        try store.add(entry)

        let fileURL = directory.appendingPathComponent("global-vault-v1.json")
        let originalData = try Data(contentsOf: fileURL)
        var legacyObject = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: originalData) as? [String: Any]
        )
        legacyObject.removeValue(forKey: "catalog")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
        try legacyData.write(to: fileURL, options: .atomic)

        let legacy = makeStore()
        XCTAssertTrue(legacy.needsCatalogMigration)
        XCTAssertTrue(legacy.catalog.isEmpty)
        XCTAssertTrue(legacy.entries.isEmpty)
        try legacy.unlock(masterPassword: "master password")
        XCTAssertFalse(legacy.needsCatalogMigration)
        XCTAssertEqual(legacy.catalog, [PasswordCatalogEntry(entry)])

        let migratedData = try Data(contentsOf: fileURL)
        let migratedObject = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: migratedData) as? [String: Any]
        )
        XCTAssertNotNil(migratedObject["catalog"])
        legacy.lock()
        XCTAssertEqual(legacy.catalog, [PasswordCatalogEntry(entry)])
        XCTAssertTrue(legacy.entries.isEmpty)
    }

    func testFailedPersistRollsBackAddUpdateAndDeleteAndDoesNotPoisonNextSave() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        let original = PasswordEntry(title: "Original", username: "alice",
                                     password: "secret", website: "https://example.com")
        try store.add(original)
        let originalCount = store.entries.count

        #if DEBUG
        store.testWriteFailureCount = 1
        let added = PasswordEntry(title: "Unsaved", username: "bob",
                                  password: "nope", website: "https://other.test")
        XCTAssertThrowsError(try store.add(added))
        XCTAssertEqual(store.entries.map(\.id), [original.id])
        XCTAssertEqual(store.catalog.map(\.id), [original.id])

        store.testWriteFailureCount = 1
        var changed = original
        changed.title = "Unsaved rename"
        XCTAssertThrowsError(try store.update(changed))
        XCTAssertEqual(store.entries.first?.title, "Original")
        XCTAssertEqual(store.catalog.first?.title, "Original")

        store.testWriteFailureCount = 1
        XCTAssertThrowsError(try store.delete(id: original.id))
        XCTAssertEqual(store.entries.map(\.id), [original.id])
        XCTAssertEqual(store.entries.count, originalCount)
        XCTAssertEqual(store.catalog.count, originalCount)

        // 下一次成功保存只能写入已确认的原状态，不能夹带此前失败的变更。
        let saved = PasswordEntry(title: "Saved later", username: "carol",
                                  password: "later", website: "https://later.test")
        try store.add(saved)
        XCTAssertEqual(Set(store.entries.map(\.id)), [original.id, saved.id])
        XCTAssertEqual(Set(store.catalog.map(\.id)), [original.id, saved.id])

        let reloaded = makeStore()
        try reloaded.unlock(masterPassword: "master password")
        XCTAssertEqual(Set(reloaded.entries.map(\.id)), [original.id, saved.id])
        XCTAssertEqual(reloaded.entries.first(where: { $0.id == original.id })?.title, "Original")
        #else
        throw XCTSkip("写盘故障注入仅用于 Debug 测试")
        #endif
    }

    func testFailedReplaceExistingEncryptedBackupRestoresPreviousEntries() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        let original = PasswordEntry(title: "Keep", username: "alice",
                                     password: "keep-secret", website: "https://keep.test")
        try store.add(original)
        let otherDirectory = directory.appendingPathComponent("other-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: otherDirectory, withIntermediateDirectories: true)
        let source = PasswordVaultStore(directoryURL: otherDirectory,
                                        keychain: MockPasswordVaultKeychain(), iterations: 10_000)
        _ = try source.setup(masterPassword: "other master")
        try source.add(PasswordEntry(title: "Replacement", username: "bob",
                                     password: "replace-secret", website: "https://replace.test"))
        let replacementBackup = try source.makeEncryptedBackup(password: "backup password")

        #if DEBUG
        store.testWriteFailureCount = 1
        XCTAssertThrowsError(try store.restoreEncryptedBackup(
            replacementBackup, password: "backup password", replaceExisting: true
        ))
        XCTAssertEqual(store.entries.map(\.id), [original.id])
        XCTAssertEqual(store.entries.first?.title, "Keep")
        XCTAssertEqual(store.catalog.map(\.id), [original.id])

        // 错误后原密码库仍可正常保存，不会被失败的覆盖恢复污染。
        try store.add(PasswordEntry(title: "After failure", username: "carol",
                                    password: "later", website: "https://later.test"))
        let reloaded = makeStore()
        try reloaded.unlock(masterPassword: "master password")
        XCTAssertEqual(reloaded.entries.map(\.title).sorted(), ["After failure", "Keep"])
        #else
        throw XCTSkip("写盘故障注入仅用于 Debug 测试")
        #endif
    }

    func testRecoveryKeyAndBiometricWrapperUnlockAndLockClearsPlaintext() async throws {
        let store = makeStore()
        let recovery = try store.setup(masterPassword: "master password")
        XCTAssertEqual(recovery.count, 64)
        try store.add(PasswordEntry(title: "Site", username: "u", password: "p",
                                    website: "https://site.test"))
        try store.setBiometricsEnabled(true)
        XCTAssertEqual(keychain.value?.count, 32)
        XCTAssertEqual(keychain.saveCount, 1)
        store.lock()
        XCTAssertThrowsError(try store.add(PasswordEntry(title: "blocked", username: "",
                                                          password: "", website: "")))
        try await store.unlockWithBiometrics()
        XCTAssertEqual(store.entries.count, 1)
        store.lock()
        try store.unlock(recoveryKey: recovery)
        XCTAssertEqual(store.entries.count, 1)
        store.lock()
        let grouped = stride(from: 0, to: recovery.count, by: 8).map { start in
            let lower = recovery.index(recovery.startIndex, offsetBy: start)
            let upper = recovery.index(lower, offsetBy: 8)
            return recovery[lower..<upper].uppercased()
        }.joined(separator: "-")
        try store.unlock(recoveryKey: grouped)
        XCTAssertEqual(store.entries.count, 1)

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.state, .locked)
        try await reloaded.unlockWithBiometrics()
        XCTAssertEqual(reloaded.entries.count, 1)
        reloaded.lock()
        keychain.value = Data(repeating: 0, count: 32)
        do {
            try await reloaded.unlockWithBiometrics()
            XCTFail("损坏的包装密钥不应解锁")
        } catch {
            XCTAssertEqual(reloaded.state, .locked)
        }
    }

    func testBiometricAuthenticationIsRequiredBeforeLoadingWrappedKey() async throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        try store.setBiometricsEnabled(true)
        store.lock()

        keychain.biometricAuthenticated = false
        do {
            try await store.unlockWithBiometrics()
            XCTFail("未通过 Touch ID 认证不应解锁")
        } catch PasswordVaultError.biometricsFailed {
            XCTAssertEqual(store.state, .locked)
            XCTAssertEqual(keychain.loadCount, 0, "认证前不得读取可解密的 vault key")
        }

        keychain.biometricAuthenticated = true
        try await store.unlockWithBiometrics()
        XCTAssertEqual(store.state, .unlocked)
        XCTAssertEqual(keychain.loadCount, 1)
    }

    func testDevicePasswordFallbackStillRequiresWrappedVaultKey() async throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        try store.setBiometricsEnabled(true)
        store.lock()

        keychain.deviceAuthenticated = false
        do {
            try await store.unlockWithDevicePasswordFallback()
            XCTFail("设备认证失败不应解锁")
        } catch PasswordVaultError.biometricsFailed {
            XCTAssertEqual(store.state, .locked)
            XCTAssertEqual(keychain.fallbackCount, 1)
        }

        keychain.deviceAuthenticated = true
        try await store.unlockWithDevicePasswordFallback()
        XCTAssertEqual(store.state, .unlocked)
        XCTAssertEqual(keychain.fallbackCount, 2)

        store.lock()
        keychain.value = nil
        keychain.deviceAuthenticated = true
        do {
            try await store.unlockWithDevicePasswordFallback()
            XCTFail("没有 Keychain 包装项时不能仅凭设备认证建立后门")
        } catch PasswordVaultError.biometricsUnavailable {
            XCTAssertEqual(store.state, .locked)
        }
    }

    func testTamperedCiphertextAndBackupWrongPasswordAreRejected() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        try store.add(PasswordEntry(title: "Site", username: "u", password: "p",
                                    website: "https://site.test"))
        let backup = try store.makeEncryptedBackup(password: "independent backup password")
        XCTAssertThrowsError(try store.restoreEncryptedBackup(
            backup, password: "wrong backup password"
        ))

        let fileURL = directory.appendingPathComponent("global-vault-v1.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var file = try decoder.decode(PasswordVaultFile.self, from: Data(contentsOf: fileURL))
        var payload = try XCTUnwrap(file.payload)
        payload[payload.count - 1] ^= 0xff
        file.payload = payload
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(file).write(to: fileURL)
        let reloaded = makeStore()
        XCTAssertThrowsError(try reloaded.unlock(masterPassword: "master password"))
    }

    func testEncryptedBackupRoundTripDoesNotMergeDuplicateIDsAndRequiresSeparatePassword() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        let original = PasswordEntry(title: "Original", username: "alice", password: "original-secret",
                                     website: "https://example.com")
        try store.add(original)
        let backup = try store.makeEncryptedBackup(password: "independent backup password")
        let plaintextNeedle = Data("original-secret".utf8)
        XCTAssertNil(backup.range(of: plaintextNeedle))
        XCTAssertThrowsError(try store.makeEncryptedBackup(password: "short"))

        let restoreDirectory = directory.appendingPathComponent("second-device", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreDirectory, withIntermediateDirectories: true)
        let second = PasswordVaultStore(directoryURL: restoreDirectory,
                                        keychain: MockPasswordVaultKeychain(),
                                        iterations: 10_000)
        _ = try second.setup(masterPassword: "second master")
        XCTAssertThrowsError(try second.restoreEncryptedBackup(
            backup, password: "master password"), "主密码不能当作独立备份密码")
        try second.restoreEncryptedBackup(backup, password: "independent backup password")
        XCTAssertEqual(second.entries.map(\.id), [original.id])
        XCTAssertEqual(second.catalog.map(\.id), [original.id])
        XCTAssertEqual(second.entries.first?.password, "original-secret")
        try second.restoreEncryptedBackup(backup, password: "independent backup password")
        XCTAssertEqual(second.entries.count, 1, "相同 ID 重复恢复不能产生重复条目")
    }

    func testSiteMatchingRejectsLookalikesSchemePortAndCrossDomainIframes() {
        let target = URL(string: "https://example.com/login")!
        XCTAssertTrue(PasswordVaultStore.siteMatches(savedWebsite: "example.com", target: target))
        XCTAssertTrue(PasswordVaultStore.siteMatches(savedWebsite: "https://example.com/path",
                                                      target: target))
        XCTAssertFalse(PasswordVaultStore.siteMatches(savedWebsite: "evil-example.com", target: target))
        XCTAssertFalse(PasswordVaultStore.siteMatches(savedWebsite: "example.com.evil.test", target: target))
        XCTAssertFalse(PasswordVaultStore.siteMatches(savedWebsite: "http://example.com", target: target))
        XCTAssertFalse(PasswordVaultStore.siteMatches(savedWebsite: "https://example.com:8443", target: target))
        XCTAssertFalse(PasswordVaultStore.siteMatches(savedWebsite: "sub.example.com", target: target))
        XCTAssertFalse(PasswordVaultStore.siteMatches(savedWebsite: "*.example.com",
                                                       target: URL(string: "https://auth.example.com")!))
        XCTAssertFalse(PasswordVaultStore.siteMatches(savedWebsite: "*.com",
                                                       target: URL(string: "https://evil.com")!))
        XCTAssertFalse(PasswordVaultStore.siteMatches(savedWebsite: "https://example.com",
                                                       target: URL(string: "https://example.com.evil.test")!))
    }

    func testChangedBiometryEnrollmentInvalidatesWrappedKey() async throws {
        keychain.domainState = Data("enrollment-v1".utf8)
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        try store.setBiometricsEnabled(true)
        XCTAssertTrue(store.hasBiometricUnlock())
        store.lock()

        keychain.domainState = Data("enrollment-v2".utf8)
        do {
            try await store.unlockWithBiometrics()
            XCTFail("指纹录入变化后不应解锁")
        } catch {
            XCTAssertEqual(store.state, .locked)
        }
        XCTAssertNil(keychain.value, "指纹录入变化后必须删除旧包装项")
        XCTAssertFalse(store.hasBiometricUnlock())
        XCTAssertEqual(store.state, .locked)
        try store.unlock(masterPassword: "master password")
        XCTAssertEqual(store.state, .unlocked)
    }

    func testFailedUnlockBackoffAndLockNotificationClearState() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        var lockCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: PasswordVaultStore.didLockNotification,
            object: store, queue: .main
        ) { _ in lockCount += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        store.lock()
        XCTAssertEqual(lockCount, 1)
        for _ in 0..<5 {
            XCTAssertThrowsError(try store.unlock(masterPassword: "wrong"))
        }
        XCTAssertThrowsError(try store.unlock(masterPassword: "master password")) { error in
            guard case PasswordVaultError.unlockRateLimited(let seconds) = error else {
                return XCTFail("应进入限速，实际 \(error)")
            }
            XCTAssertGreaterThan(seconds, 0)
        }
        store.resetUnlockFailuresForTesting()
        try store.unlock(masterPassword: "master password")
        XCTAssertEqual(store.state, .unlocked)
        store.lock()
        XCTAssertEqual(lockCount, 2)
    }

    func testRecoveryKeyRejectsUnexpectedPunctuation() throws {
        let store = makeStore()
        let recovery = try store.setup(masterPassword: "master password")
        store.lock()
        XCTAssertThrowsError(try store.unlock(recoveryKey: recovery + "!"))
        store.resetUnlockFailuresForTesting()
        let formatted = recovery.enumerated().map { index, character in
            index % 8 == 7 ? "\(character)-" : String(character)
        }.joined()
        try store.unlock(recoveryKey: formatted)
        XCTAssertEqual(store.state, .unlocked)
    }

    func testBrowserImportDeduplicatesByOriginAndUsernameWithoutOverwriting() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        let existing = PasswordEntry(title: "Existing", username: "alice",
                                     password: "original-secret", website: "https://example.com/path")
        try store.add(existing)
        func candidate(username: String, password: String, website: String) -> PasswordEntry {
            PasswordEntry(title: "Imported", username: username, password: password, website: website)
        }
        let file = BrowserPasswordCSVFile(entries: [
            candidate(username: "alice", password: "replacement-secret",
                      website: "https://example.com/login"),
            candidate(username: "bob", password: "bob-secret", website: "https://example.com"),
            candidate(username: "bob", password: "second-bob-secret", website: "https://EXAMPLE.com/other"),
            candidate(username: "alice", password: "http-secret", website: "http://example.com")
        ], invalidRows: 2)

        let result = try store.importBrowserPasswords(file)

        XCTAssertEqual(result.added, 2)
        XCTAssertEqual(result.duplicates, 2)
        XCTAssertEqual(result.invalid, 2)
        XCTAssertEqual(store.entries.count, 3)
        XCTAssertEqual(store.catalog.count, 3)
        XCTAssertEqual(store.entries.first(where: { $0.username == "alice" && $0.website.hasPrefix("https") })?.password,
                       "original-secret")
        XCTAssertEqual(store.entries.first(where: { $0.username == "bob" })?.password, "bob-secret")

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.catalog.count, 3)
        try reloaded.unlock(masterPassword: "master password")
        XCTAssertEqual(reloaded.entries.count, 3)
        XCTAssertEqual(reloaded.catalog.count, 3)
    }

    func testFailedBrowserImportRestoresPreviousEntries() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        let original = PasswordEntry(title: "Original", username: "alice",
                                     password: "original-secret", website: "https://original.test")
        try store.add(original)
        let file = BrowserPasswordCSVFile(entries: [
            PasswordEntry(title: "New", username: "bob", password: "new-secret",
                          website: "https://new.test")
        ], invalidRows: 0)

        #if DEBUG
        store.testWriteFailureCount = 1
        XCTAssertThrowsError(try store.importBrowserPasswords(file))
        XCTAssertEqual(store.entries.map(\.id), [original.id])
        XCTAssertEqual(store.catalog.map(\.id), [original.id])

        let retry = try store.importBrowserPasswords(file)
        XCTAssertEqual(retry.added, 1)
        XCTAssertEqual(store.entries.count, 2)
        #else
        throw XCTSkip("写盘故障注入仅用于 Debug 测试")
        #endif
    }

    func testIdleLockAndGlobalDirectorySurviveSpaceDeletion() throws {
        let store = makeStore()
        _ = try store.setup(masterPassword: "master password")
        store.touchActivity()
        store.lockIfIdle(timeout: -1)
        XCTAssertEqual(store.state, .locked)
        XCTAssertTrue(store.entries.isEmpty)
        // 自定义临时目录也必须独立于空间目录；生产默认路径由单独断言验证。
        XCTAssertFalse(store.directoryURL.path.contains("/Spaces/"))
        let defaultStore = PasswordVaultStore(directoryURL: nil,
                                              keychain: keychain,
                                              iterations: 1)
        XCTAssertTrue(defaultStore.directoryURL.path.contains("PinBar/Passwords"))
        XCTAssertFalse(defaultStore.directoryURL.path.contains("/Spaces/"))
    }
}
