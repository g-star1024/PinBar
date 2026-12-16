import Foundation

/// 广告过滤增强状态的持久化层：订阅、每列表更新状态、用户规则与有限 scriptlet。
/// 所有方法请在主线程调用；变更通知用于驱动页面重建或设置页刷新。
final class AdblockSubscriptionStore {

    static let shared = AdblockSubscriptionStore()

    private struct Snapshot: Codable {
        var subscriptions: [AdblockSubscription] = []
        var listStates: [String: AdblockListState] = [:]
        var domainRules: [AdblockDomainRule] = []
        var cssRules: [AdblockCSSRule] = []
        var scriptletRules: [AdblockScriptletRule] = []
        var compiledUserRulesSignature: String?
        var userRulesFailureReason: String?
    }

    private struct BackupPayload: Codable {
        var format: String
        var version: Int
        var subscriptions: [AdblockSubscription]
        var domainRules: [AdblockDomainRule]
        var cssRules: [AdblockCSSRule]
        var scriptletRules: [AdblockScriptletRule]
    }

    static let backupFormat = "PinBarAdblockEnhancements"
    static let backupVersion = 1

    private let fileURL: URL
    private var snapshot: Snapshot

    init(directoryURL: URL? = nil) {
        let directory: URL
        if let directoryURL {
            directory = directoryURL
        } else {
            directory = SpaceContext.dataDirectory
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("adblock-enhancements.json")

        snapshot = Snapshot(subscriptions: AdblockSubscription.builtIns)
        reloadFromDisk()
        NotificationCenter.default.addObserver(
            forName: BackupVault.backupDidRollbackNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.reloadFromDisk()
        }
    }

    /// 恢复失败且事务已回滚后，丢弃导入后的内存快照，避免下一次保存覆盖旧文件。
    func reloadFromDisk() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: fileURL),
           var decoded = try? decoder.decode(Snapshot.self, from: data) {
            for builtIn in AdblockSubscription.builtIns
            where !decoded.subscriptions.contains(where: { $0.id == builtIn.id }) {
                decoded.subscriptions.append(builtIn)
            }
            for (id, var state) in decoded.listStates where state.isUpdating {
                var updated = state
                updated.isUpdating = false
                decoded.listStates[id] = updated
            }
            snapshot = decoded
        } else {
            snapshot = Snapshot(subscriptions: AdblockSubscription.builtIns)
        }
    }

    // MARK: - 订阅查询 / 增删 / 启停

    var subscriptions: [AdblockSubscription] { snapshot.subscriptions }

    func subscription(id: String) -> AdblockSubscription? {
        snapshot.subscriptions.first { $0.id == id }
    }

    /// 仅允许匿名 http(s)，统一默认端口、空路径和 fragment，避免等价地址重复订阅。
    static func normalizedSubscriptionURL(_ rawValue: String) throws -> String {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 4096,
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              !value.contains(" "),
              var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else {
            throw AdblockError.invalidURL
        }
        components.scheme = scheme
        components.host = host.lowercased()
        components.fragment = nil
        if components.path.isEmpty { components.path = "/" }
        if let port = components.port,
           (port <= 0 || port > 65535
            || (scheme == "http" && port == 80)
            || (scheme == "https" && port == 443)) {
            if (scheme == "http" && port == 80)
                || (scheme == "https" && port == 443) {
                components.port = nil
            } else {
                throw AdblockError.invalidURL
            }
        }
        guard let normalized = components.string,
              normalized.count <= 4096,
              URL(string: normalized) != nil else {
            throw AdblockError.invalidURL
        }
        return normalized
    }

    @discardableResult
    func addSubscription(name: String? = nil, urlString: String) throws -> AdblockSubscription {
        let normalizedURL = try Self.normalizedSubscriptionURL(urlString)
        guard !snapshot.subscriptions.contains(where: {
            let existing = try? Self.normalizedSubscriptionURL($0.urlString)
            return existing == normalizedURL || $0.urlString == normalizedURL
        }) else {
            throw AdblockError.duplicateSubscription
        }
        let host = URLComponents(string: normalizedURL)?.host ?? normalizedURL
        let displayName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let subscription = AdblockSubscription(
            id: UUID().uuidString,
            name: String((displayName?.isEmpty == false ? displayName! : host).prefix(120)),
            urlString: normalizedURL,
            isEnabled: true,
            isBuiltIn: false
        )
        snapshot.subscriptions.append(subscription)
        persist()
        postChange()
        return subscription
    }

    @discardableResult
    func setSubscriptionEnabled(_ enabled: Bool, id: String) -> Bool {
        guard let index = snapshot.subscriptions.firstIndex(where: { $0.id == id }),
              snapshot.subscriptions[index].isEnabled != enabled else { return false }
        snapshot.subscriptions[index].isEnabled = enabled
        persist()
        postChange()
        return true
    }

    func removeSubscription(id: String) throws {
        guard let subscription = subscription(id: id) else {
            throw AdblockError.listNotFound
        }
        guard !subscription.isBuiltIn else {
            throw AdblockError.builtInCannotRemove
        }
        snapshot.subscriptions.removeAll { $0.id == id }
        snapshot.listStates.removeValue(forKey: id)
        persist()
        postChange()
        postStatesChange()
    }

    // MARK: - 每列表更新状态

    func state(forListID id: String) -> AdblockListState {
        if let state = snapshot.listStates[id] { return state }
        return AdblockListState(listID: id)
    }

    var allListStates: [AdblockListState] {
        snapshot.subscriptions.map { state(forListID: $0.id) }
    }

    /// 旧版本只有一个全局时间戳；仅对没有成功记录的内置列表做一次等价迁移。
    func migrateLegacySuccessTimestamp(_ timestamp: TimeInterval) {
        guard timestamp > 0 else { return }
        let date = Date(timeIntervalSince1970: timestamp)
        var changed = false
        for subscription in AdblockSubscription.builtIns {
            var current = state(forListID: subscription.id)
            guard current.lastSuccessAt == nil else { continue }
            current.lastSuccessAt = date
            snapshot.listStates[subscription.id] = current
            changed = true
        }
        if changed {
            persist()
            postStatesChange()
        }
    }

    func markAttempt(forListID id: String) {
        guard subscription(id: id) != nil else { return }
        var current = state(forListID: id)
        current.lastAttemptAt = Date()
        snapshot.listStates[id] = current
        persist()
        postStatesChange()
    }

    func setUpdating(_ updating: Bool, forListID id: String) {
        guard subscription(id: id) != nil else { return }
        var current = state(forListID: id)
        guard current.isUpdating != updating else { return }
        current.isUpdating = updating
        snapshot.listStates[id] = current
        persist()
        postStatesChange()
    }

    func recordSuccess(forListID id: String, ruleCount: Int?, version: String?) {
        guard subscription(id: id) != nil else { return }
        var current = state(forListID: id)
        current.lastSuccessAt = Date()
        current.lastAttemptAt = current.lastSuccessAt
        current.lastFailureReason = nil
        current.ruleCount = ruleCount
        current.version = version.map { String($0.prefix(512)) }
        snapshot.listStates[id] = current
        persist()
        postStatesChange()
    }

    func recordFailure(forListID id: String, reason: String) {
        guard subscription(id: id) != nil else { return }
        var current = state(forListID: id)
        current.lastAttemptAt = Date()
        current.lastFailureReason = String(reason.prefix(800))
        snapshot.listStates[id] = current
        persist()
        postStatesChange()
    }

    // MARK: - 用户域名拦截规则

    var domainRules: [AdblockDomainRule] { snapshot.domainRules }

    func domainRules(forHost host: String) -> [AdblockDomainRule] {
        snapshot.domainRules.filter {
            $0.isEnabled && AdblockDomainMatcher.matches(host: host, pattern: $0.domain)
        }
    }

    @discardableResult
    func addDomainRule(_ rawDomain: String) throws -> AdblockDomainRule {
        let domain = try AdblockDomainMatcher.normalize(rawDomain)
        if let index = snapshot.domainRules.firstIndex(where: { $0.domain == domain }) {
            if !snapshot.domainRules[index].isEnabled {
                snapshot.domainRules[index].isEnabled = true
                persist()
                postChange()
            }
            return snapshot.domainRules[index]
        }
        let rule = AdblockDomainRule(id: UUID(), domain: domain,
                                     isEnabled: true, createdAt: Date())
        snapshot.domainRules.append(rule)
        persist()
        postChange()
        return rule
    }

    func removeDomainRule(id: UUID) {
        guard snapshot.domainRules.contains(where: { $0.id == id }) else { return }
        snapshot.domainRules.removeAll { $0.id == id }
        persist()
        postChange()
    }

    @discardableResult
    func setDomainRuleEnabled(_ enabled: Bool, id: UUID) -> Bool {
        guard let index = snapshot.domainRules.firstIndex(where: { $0.id == id }),
              snapshot.domainRules[index].isEnabled != enabled else { return false }
        snapshot.domainRules[index].isEnabled = enabled
        persist()
        postChange()
        return true
    }

    // MARK: - 用户 CSS 隐藏规则

    var cssRules: [AdblockCSSRule] { snapshot.cssRules }

    func cssRules(forHost host: String) -> [AdblockCSSRule] {
        snapshot.cssRules.filter {
            $0.isEnabled && AdblockDomainMatcher.matches(host: host, pattern: $0.domain)
        }
    }

    @discardableResult
    func addCSSRule(host rawHost: String, selector rawSelector: String) throws -> AdblockCSSRule {
        let domain = try AdblockDomainMatcher.normalize(rawHost)
        let selector = try AdblockSelectorValidator.normalize(rawSelector)
        if let index = snapshot.cssRules.firstIndex(where: {
            $0.domain == domain && $0.selector == selector
        }) {
            if !snapshot.cssRules[index].isEnabled {
                snapshot.cssRules[index].isEnabled = true
                persist()
                postChange()
            }
            return snapshot.cssRules[index]
        }
        let rule = AdblockCSSRule(id: UUID(), domain: domain, selector: selector,
                                  isEnabled: true, createdAt: Date())
        snapshot.cssRules.append(rule)
        persist()
        postChange()
        return rule
    }

    func removeCSSRule(id: UUID) {
        guard snapshot.cssRules.contains(where: { $0.id == id }) else { return }
        snapshot.cssRules.removeAll { $0.id == id }
        persist()
        postChange()
    }

    @discardableResult
    func setCSSRuleEnabled(_ enabled: Bool, id: UUID) -> Bool {
        guard let index = snapshot.cssRules.firstIndex(where: { $0.id == id }),
              snapshot.cssRules[index].isEnabled != enabled else { return false }
        snapshot.cssRules[index].isEnabled = enabled
        persist()
        postChange()
        return true
    }

    // MARK: - 有限 scriptlet 规则

    var scriptletRules: [AdblockScriptletRule] { snapshot.scriptletRules }

    @discardableResult
    func addScriptletRule(domain rawDomain: String,
                          name: String,
                          arguments rawArguments: [String]) throws -> AdblockScriptletRule {
        let domain = try AdblockDomainMatcher.normalize(rawDomain)
        let arguments = rawArguments.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try AdblockScriptletFactory.validate(name: name, arguments: arguments)
        if let index = snapshot.scriptletRules.firstIndex(where: {
            $0.domain == domain && $0.name == name && $0.arguments == arguments
        }) {
            if !snapshot.scriptletRules[index].isEnabled {
                snapshot.scriptletRules[index].isEnabled = true
                persist()
                postChange()
            }
            return snapshot.scriptletRules[index]
        }
        let rule = AdblockScriptletRule(id: UUID(), domain: domain, name: name,
                                       arguments: arguments, isEnabled: true, createdAt: Date())
        snapshot.scriptletRules.append(rule)
        persist()
        postChange()
        return rule
    }

    func removeScriptletRule(id: UUID) {
        guard snapshot.scriptletRules.contains(where: { $0.id == id }) else { return }
        snapshot.scriptletRules.removeAll { $0.id == id }
        persist()
        postChange()
    }

    @discardableResult
    func setScriptletRuleEnabled(_ enabled: Bool, id: UUID) -> Bool {
        guard let index = snapshot.scriptletRules.firstIndex(where: { $0.id == id }),
              snapshot.scriptletRules[index].isEnabled != enabled else { return false }
        snapshot.scriptletRules[index].isEnabled = enabled
        persist()
        postChange()
        return true
    }

    // MARK: - 用户规则编译缓存状态

    var currentUserRulesSignature: String {
        AdblockRuleCompiler.userRulesSignature(domainRules: snapshot.domainRules,
                                               cssRules: snapshot.cssRules)
    }

    var compiledUserRulesSignature: String? { snapshot.compiledUserRulesSignature }
    var userRulesFailureReason: String? { snapshot.userRulesFailureReason }

    func recordUserRulesCompileSuccess(signature: String) {
        let changed = snapshot.compiledUserRulesSignature != signature
            || snapshot.userRulesFailureReason != nil
        snapshot.compiledUserRulesSignature = signature
        snapshot.userRulesFailureReason = nil
        guard changed else { return }
        persist()
        postStatesChange()
    }

    func recordUserRulesCompileFailure(_ reason: String) {
        let trimmed = String(reason.prefix(800))
        guard snapshot.userRulesFailureReason != trimmed else { return }
        snapshot.userRulesFailureReason = trimmed
        persist()
        postStatesChange()
    }

    func clearUserRulesCompileFailure() {
        guard snapshot.userRulesFailureReason != nil else { return }
        snapshot.userRulesFailureReason = nil
        persist()
        postStatesChange()
    }

    // MARK: - 备份

    /// 仅导出订阅设置与用户规则；更新状态、ETag、规则计数和编译缓存均不包含。
    func exportBackupData() throws -> Data {
        let payload = BackupPayload(
            format: Self.backupFormat,
            version: Self.backupVersion,
            subscriptions: snapshot.subscriptions,
            domainRules: snapshot.domainRules,
            cssRules: snapshot.cssRules,
            scriptletRules: snapshot.scriptletRules
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    /// merge 保留现有项并跳过重复 UUID/URL/规则内容；replace 替换自定义订阅和规则，
    /// 但始终保留内置订阅及其规范 URL，仅恢复备份中的内置启停状态。
    func importBackupData(_ data: Data, replace: Bool) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload: BackupPayload
        do {
            payload = try decoder.decode(BackupPayload.self, from: data)
        } catch {
            throw AdblockError.invalidBackup(error.localizedDescription)
        }
        guard payload.format == Self.backupFormat else {
            throw AdblockError.invalidBackup("format 不匹配")
        }
        guard payload.version == Self.backupVersion else {
            throw AdblockError.unsupportedBackupVersion(payload.version)
        }

        let oldSubscriptions = snapshot.subscriptions
        let subscriptions = try makeImportedSubscriptions(
            payload.subscriptions,
            replace: replace,
            oldSubscriptions: oldSubscriptions
        )
        let domainRules = try normalizeImportedDomainRules(payload.domainRules)
        let cssRules = try normalizeImportedCSSRules(payload.cssRules)
        let scriptletRules = try normalizeImportedScriptletRules(payload.scriptletRules)

        let finalDomainRules = mergeRules(
            replace ? [] : snapshot.domainRules,
            domainRules,
            idKeyPath: \.id,
            duplicateKey: { $0.domain }
        )
        let finalCSSRules = mergeRules(
            replace ? [] : snapshot.cssRules,
            cssRules,
            idKeyPath: \.id,
            duplicateKey: { "\($0.domain)\n\($0.selector)" }
        )
        let finalScriptletRules = mergeRules(
            replace ? [] : snapshot.scriptletRules,
            scriptletRules,
            idKeyPath: \.id,
            duplicateKey: {
                "\($0.domain)\n\($0.name)\n\($0.arguments.joined(separator: "\u{1}"))"
            }
        )
        let userRulesChanged = finalDomainRules != snapshot.domainRules
            || finalCSSRules != snapshot.cssRules
            || finalScriptletRules != snapshot.scriptletRules

        snapshot.subscriptions = subscriptions
        if replace {
            let validIDs = Set(subscriptions.map(\.id))
            for id in snapshot.listStates.keys where !validIDs.contains(id) {
                snapshot.listStates.removeValue(forKey: id)
            }
        }
        snapshot.domainRules = finalDomainRules
        snapshot.cssRules = finalCSSRules
        snapshot.scriptletRules = finalScriptletRules
        if userRulesChanged {
            // 旧编译签名只对相同规则内容有效；清除失败文案，避免继续展示上一份规则的错误。
            snapshot.userRulesFailureReason = nil
        }

        persist()
        postChange()
        postStatesChange()
    }

    private func makeImportedSubscriptions(
        _ imported: [AdblockSubscription],
        replace: Bool,
        oldSubscriptions: [AdblockSubscription]
    ) throws -> [AdblockSubscription] {
        let builtIns = AdblockSubscription.builtIns
        let builtInIDs = Set(builtIns.map(\.id))
        var result = builtIns
        for index in result.indices {
            if let current = oldSubscriptions.first(where: { $0.id == result[index].id }) {
                result[index].isEnabled = current.isEnabled
            }
        }
        for item in imported where builtInIDs.contains(item.id) {
            guard let index = result.firstIndex(where: { $0.id == item.id }) else { continue }
            result[index].isEnabled = item.isEnabled
        }
        if !replace {
            result = oldSubscriptions
        }

        var usedIDs = Set(result.map(\.id))
        var usedURLs = Set(result.map { backupURLKey($0.urlString) })
        let oldByID = Dictionary(oldSubscriptions.map { ($0.id, $0) },
                                 uniquingKeysWith: { first, _ in first })

        for item in imported where !builtInIDs.contains(item.id) {
            let url = try AdblockSubscriptionStore.normalizedSubscriptionURL(item.urlString)
            let urlKey = backupURLKey(url)
            guard !usedURLs.contains(urlKey) else { continue }

            let requestedID = validSubscriptionID(item.id) ?? UUID().uuidString
            var id = requestedID
            if usedIDs.contains(id) {
                // UUID 碰撞但 URL 不重复时保留导入项，改用新 UUID。
                id = UUID().uuidString
                while usedIDs.contains(id) { id = UUID().uuidString }
            } else if replace, let old = oldByID[requestedID], !old.isBuiltIn,
                      backupURLKey(old.urlString) != urlKey {
                // 避免在途旧请求完成后，把旧内容写进同 UUID 的新订阅。
                id = UUID().uuidString
                while usedIDs.contains(id) { id = UUID().uuidString }
            }

            let host = URLComponents(string: url)?.host ?? url
            let trimmedName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let subscription = AdblockSubscription(
                id: id,
                name: String((trimmedName.isEmpty ? host : trimmedName).prefix(120)),
                urlString: url,
                isEnabled: item.isEnabled,
                isBuiltIn: false
            )
            result.append(subscription)
            usedIDs.insert(id)
            usedURLs.insert(urlKey)
        }
        return result
    }

    private func backupURLKey(_ rawValue: String) -> String {
        (try? AdblockSubscriptionStore.normalizedSubscriptionURL(rawValue)) ?? rawValue
    }

    private func validSubscriptionID(_ rawValue: String) -> String? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 128,
              value.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else {
            return nil
        }
        return value
    }

    private func normalizeImportedDomainRules(_ rules: [AdblockDomainRule]) throws -> [AdblockDomainRule] {
        try rules.map { rule in
            var rule = rule
            do {
                rule.domain = try AdblockDomainMatcher.normalize(rule.domain)
            } catch {
                throw AdblockError.invalidBackup("存在无效域名规则")
            }
            return rule
        }
    }

    private func normalizeImportedCSSRules(_ rules: [AdblockCSSRule]) throws -> [AdblockCSSRule] {
        try rules.map { rule in
            var rule = rule
            do {
                rule.domain = try AdblockDomainMatcher.normalize(rule.domain)
            } catch {
                throw AdblockError.invalidBackup("存在无效 CSS 域名")
            }
            do {
                rule.selector = try AdblockSelectorValidator.normalize(rule.selector)
            } catch {
                throw AdblockError.invalidBackup("存在无效 CSS 选择器")
            }
            return rule
        }
    }

    private func normalizeImportedScriptletRules(
        _ rules: [AdblockScriptletRule]
    ) throws -> [AdblockScriptletRule] {
        try rules.map { rule in
            var rule = rule
            do {
                rule.domain = try AdblockDomainMatcher.normalize(rule.domain)
                rule.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
                rule.arguments = rule.arguments.map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                try AdblockScriptletFactory.validate(name: rule.name, arguments: rule.arguments)
            } catch {
                throw AdblockError.invalidBackup("存在无效或不受支持的 scriptlet 规则")
            }
            return rule
        }
    }

    private func mergeRules<T>(_ existing: [T], _ imported: [T],
                               idKeyPath: WritableKeyPath<T, UUID>,
                               duplicateKey: (T) -> String) -> [T]
    where T: Identifiable, T.ID == UUID {
        var result = existing
        var ids = Set(existing.map(\.id))
        var keys = Set(existing.map(duplicateKey))
        for rule in imported {
            let key = duplicateKey(rule)
            guard !keys.contains(key) else { continue }
            var rule = rule
            if ids.contains(rule.id) {
                repeat { rule[keyPath: idKeyPath] = UUID() } while ids.contains(rule.id)
            }
            result.append(rule)
            ids.insert(rule.id)
            keys.insert(key)
        }
        return result
    }

    // MARK: - 持久化 / 通知

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(snapshot)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("PinBar Adblock state save failed: \(error.localizedDescription)")
        }
    }

    private func postChange() {
        NotificationCenter.default.post(name: .adblockStoreDidChange, object: self)
    }

    private func postStatesChange() {
        NotificationCenter.default.post(name: .adblockListStatesDidChange, object: self)
    }
}
