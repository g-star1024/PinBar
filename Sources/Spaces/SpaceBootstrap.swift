import Foundation

enum SpaceBootstrap {
    static let migrationCompletedKey = "pinbar.spaces.migrationBackupCompleted"

    static func prepareAtLaunch() {
        // 测试 host 与真实 App 共享容器；迁移由 LegacySpaceMigratorTests 在临时目录验证。
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let global = UserDefaults.standard
        let selected = global.string(forKey: SpaceContext.currentSpaceIDKey) ?? SpaceID.defaultSpaceID
        let registry: SpaceRegistry
        do {
            registry = try SpaceRegistry()
            if let space = registry.space(id: SpaceContext.spaceID) {
                SpaceContext.setPersistedWebsiteDataStoreIdentifier(
                    space.websiteDataStoreIdentifier,
                    for: space.id
                )
            }
            if registry.space(id: selected) != nil, registry.currentSpaceID != selected {
                try registry.requestSwitch(to: selected)
            }
        } catch {
            // 即使 registry 暂时损坏，也保留确定性 UUID 回退，不能退回共享网站数据池。
            NSLog("PinBar space registry requires attention: \(error.localizedDescription)")
            if SpaceContext.spaceID != SpaceContext.defaultSpaceID {
                SpaceContext.setPersistedWebsiteDataStoreIdentifier(nil, for: SpaceContext.spaceID)
            }
            return
        }
        guard registry.currentSpaceID == SpaceID.defaultSpaceID,
              !global.bool(forKey: migrationCompletedKey) else { return }

        // 迁移备份需要完整旧 defaults（书签、会话、站点覆盖等），不能只导出设置白名单。
        // UserDefaults 可能含非 plist 对象；逐个保留可序列化的顶层值。
        let defaults = plistSafeDefaultsSnapshot(global.dictionaryRepresentation())
        let root = registry.pinBarRootURL
        let backup = root.appendingPathComponent("Spaces/MigrationBackups/default-v1", isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            do {
                let migrator = try LegacySpaceMigrator(registry: registry, legacyRootURL: root)
                var options = LegacyMigrationOptions()
                options.copiesAssetsIntoDefaultLayout = false
                _ = try migrator.migrateIfNeeded(defaultsSnapshot: defaults,
                                                  backupDirectoryURL: backup,
                                                  options: options)
                global.set(true, forKey: migrationCompletedKey)
            } catch {
                // 不阻断启动；下次启动可重试。原文件始终保持原位。
                NSLog("PinBar legacy safety backup pending: \(error.localizedDescription)")
            }
        }
    }

    private static func plistSafeDefaultsSnapshot(_ source: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in source {
            if let data = value as? Data {
                result[key] = data
            } else if PropertyListSerialization.propertyList(value, isValidFor: .binary) {
                result[key] = value
            }
        }
        return result
    }
}
