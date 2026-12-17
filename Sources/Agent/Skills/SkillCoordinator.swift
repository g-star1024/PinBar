import Foundation

/// 技能统一门面：合并 App 内置技能（BundledSkillStore，只读 Bundle 资源）
/// 与用户导入技能（SkillManager，Application Support 可写目录）。
///
/// 路由规则：按 Skill.isBundled 决定读写哪个存储；
/// 内置技能默认启用、不可删除，启停状态持久化在用户目录；
/// 两类技能的内容都按不可信数据处理，绝不执行其中脚本。
final class SkillCoordinator {
    static let shared = SkillCoordinator()

    let userStore: SkillManager
    let bundledStore: BundledSkillStore

    /// 合并扫描中被拒绝的目录（key 加来源前缀避免重名覆盖）。
    private(set) var invalidSkills: [String: SkillError] = [:]

    init(userStore: SkillManager = .shared,
         bundledStore: BundledSkillStore = .shared) {
        self.userStore = userStore
        self.bundledStore = bundledStore
    }

    // MARK: - 扫描 / 列表

    /// 内置在前、用户在后，各自按 name 排序。
    @discardableResult
    func scan() throws -> [Skill] {
        let bundled = (try? bundledStore.scan()) ?? []
        let user = try userStore.scan()

        var mergedInvalid: [String: SkillError] = [:]
        for (id, error) in bundledStore.invalidSkills {
            mergedInvalid["bundled:" + id] = error
        }
        for (id, error) in userStore.invalidSkills {
            mergedInvalid["user:" + id] = error
        }
        invalidSkills = mergedInvalid

        return bundled + user
    }

    func enabledSkills() -> [Skill] {
        // 选择器可能早于技能设置页完成首次扫描；空快照不能直接视为“没有技能”。
        if bundledStore.skills.isEmpty {
            try? bundledStore.scan()
        }
        if userStore.skills.isEmpty {
            try? userStore.scan()
        }
        return bundledStore.enabledSkills() + userStore.enabledSkills()
    }

    // MARK: - 启停

    func setEnabled(_ enabled: Bool, for skill: Skill) throws {
        if skill.isBundled {
            try bundledStore.setEnabled(enabled, for: skill.id)
        } else {
            try userStore.setEnabled(enabled, for: skill.id)
        }
    }

    // MARK: - 删除（仅用户技能）

    func remove(_ skill: Skill) throws {
        guard !skill.isBundled else { return }
        try userStore.remove(id: skill.id)
    }

    // MARK: - 导入（始终进入用户目录）

    @discardableResult
    func importSkill(from sourceURL: URL) throws -> Skill {
        try userStore.importSkill(from: sourceURL)
    }

    // MARK: - Agent 读取

    /// 激活技能：按来源路由到对应存储，返回 SKILL.md 正文。
    func activate(_ identifier: String) throws -> String {
        if let skill = bundledSkill(matching: identifier) {
            return try bundledStore.activate(skill.id)
        }
        return try userStore.activate(identifier)
    }

    /// 读取技能附属资源：按来源路由，安全口径由各存储自行保证。
    func readResource(id identifier: String, relativePath: String) throws -> String {
        if let skill = bundledSkill(matching: identifier) {
            return try bundledStore.readResource(id: skill.id, relativePath: relativePath)
        }
        return try userStore.readResource(id: identifier, relativePath: relativePath)
    }

    /// 在内置技能中按 id 或 name 定位。
    private func bundledSkill(matching identifier: String) -> Skill? {
        if bundledStore.skills.isEmpty { _ = try? bundledStore.scan() }
        return bundledStore.skills.first { $0.id == identifier || $0.name == identifier }
    }
}
