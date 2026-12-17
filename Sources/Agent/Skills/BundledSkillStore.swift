import Foundation

/// 内置技能存储：读取 Bundle 内只读的 BundledSkills 资源目录。
///
/// 与用户技能（SkillManager 管理的 Application Support/PinBar/Skills）完全分离：
/// - 资源随 App 打包，运行期只读，不支持导入/删除；
/// - 启用状态持久化在用户目录 Application Support/PinBar/BundledSkillState/skills.json，
///   文件缺失时按“默认启用”处理（新用户开箱即用）；
/// - 正文与资源同样按不可信数据处理，读取复用 SkillLimits 上限与路径校验，
///   不执行技能内任何脚本。
final class BundledSkillStore {
    static let shared = BundledSkillStore()

    private static let resourceFolder = "BundledSkills"
    private static let stateFolder = "BundledSkillState"
    private static let stateFileName = "skills.json"

    private let fileManager: FileManager
    /// 测试可注入状态目录；生产环境落在 Application Support。
    private let stateRootURLOverride: URL?
    /// 测试可注入的内置技能资源根目录；生产环境取 Bundle 内只读资源。
    private let resourceRootURLOverride: URL?
    private(set) var skills: [Skill] = []
    /// 扫描中被拒绝的内置目录 -> 原因，与 SkillManager.invalidSkills 语义一致。
    private(set) var invalidSkills: [String: SkillError] = [:]
    /// id -> enabled；缺失即默认启用。
    private var enabledOverrides: [String: Bool] = [:]
    private var didLoadState = false

    init(fileManager: FileManager = .default,
         stateRootURLOverride: URL? = nil,
         resourceRootURLOverride: URL? = nil) {
        self.fileManager = fileManager
        self.stateRootURLOverride = stateRootURLOverride
        self.resourceRootURLOverride = resourceRootURLOverride
    }

    // MARK: - 目录定位

    /// Bundle 内只读资源目录；资源缺失（测试宿主未打包）返回 nil。
    private var resourceRoot: URL? {
        resourceRootURLOverride
            ?? Bundle.main.url(forResource: Self.resourceFolder, withExtension: nil)
    }

    private var stateRoot: URL {
        if let stateRootURLOverride { return stateRootURLOverride }
        return SpaceContext.dataDirectory
            .appendingPathComponent(Self.stateFolder, isDirectory: true)
    }

    private var stateURL: URL {
        stateRoot.appendingPathComponent(Self.stateFileName)
    }

    // MARK: - 扫描

    /// 扫描 Bundle 资源下的直接子目录，每个含 SKILL.md 即为内置技能。
    /// 无效目录记录在 invalidSkills，不影响其余技能。
    @discardableResult
    func scan() throws -> [Skill] {
        if !didLoadState {
            enabledOverrides = (try? loadState()) ?? [:]
            didLoadState = true
        }
        invalidSkills = [:]
        guard let root = resourceRoot,
              let entries = try? fileManager.contentsOfDirectory(atPath: root.path) else {
            skills = []
            return []
        }

        var parsed: [Skill] = []
        for entry in entries.sorted() where !entry.hasPrefix(".") {
            let directoryURL = root.appendingPathComponent(entry, isDirectory: true)
            guard isDirectory(directoryURL) else { continue }
            do {
                let frontmatter = try validatedFrontmatter(at: directoryURL)
                parsed.append(Skill(id: entry,
                                    name: frontmatter.name,
                                    description: frontmatter.description,
                                    directoryURL: directoryURL,
                                    isEnabled: enabledOverrides[entry] ?? true,
                                    isBundled: true,
                                    category: frontmatter.category,
                                    maturity: frontmatter.maturity,
                                    requires: frontmatter.requires,
                                    license: frontmatter.license))
            } catch let error as SkillError {
                invalidSkills[entry] = error
            } catch {
                invalidSkills[entry] = .storage
            }
        }
        skills = parsed.sorted { $0.name < $1.name }
        return skills
    }

    func skill(withID id: String) -> Skill? {
        skills.first { $0.id == id }
    }

    func enabledSkills() -> [Skill] {
        skills.filter(\.isEnabled)
    }

    // MARK: - 启停（状态写用户目录）

    func setEnabled(_ enabled: Bool, for id: String) throws {
        guard let index = skills.firstIndex(where: { $0.id == id }) else {
            throw SkillError.skillNotFound(id)
        }
        if !didLoadState {
            enabledOverrides = (try? loadState()) ?? [:]
            didLoadState = true
        }
        enabledOverrides[id] = enabled
        try saveState()
        let current = skills[index]
        skills[index] = Skill(id: current.id,
                              name: current.name,
                              description: current.description,
                              directoryURL: current.directoryURL,
                              isEnabled: enabled,
                              isBundled: true)
    }

    // MARK: - Agent 读取（不可信数据，只读）

    /// 返回 SKILL.md 正文（不含 frontmatter）；禁用技能不可激活。
    func activate(_ identifier: String) throws -> String {
        let skill = try resolvedSkill(identifier)
        guard skill.isEnabled else { throw SkillError.skillDisabled(identifier) }
        let markdown = try readUTF8File(
            at: skill.directoryURL.appendingPathComponent("SKILL.md"),
            maxBytes: SkillLimits.maxBodyBytes,
            oversized: .bodyTooLarge)
        return try SkillFrontmatterParser.parse(markdown).body
    }

    /// 读取技能目录内单个附属资源：路径校验、symlink 逃逸拦截、1MB 上限，
    /// 与 SkillManager.readResource 的安全口径保持一致。
    func readResource(id identifier: String, relativePath: String) throws -> String {
        let skill = try resolvedSkill(identifier)
        guard skill.isEnabled else { throw SkillError.skillDisabled(identifier) }
        try SkillManager.validateResourcePath(relativePath)

        let candidate = skill.directoryURL.appendingPathComponent(relativePath)
        var isDirectoryFlag: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectoryFlag) else {
            throw SkillError.resourceNotFound(relativePath)
        }
        guard !isDirectoryFlag.boolValue else { throw SkillError.invalidResourcePath }
        if isSymbolicLink(at: candidate) {
            let resolvedRoot = skill.directoryURL.resolvingSymlinksInPath().standardizedFileURL.path
            let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved == resolvedRoot || resolved.hasPrefix(resolvedRoot + "/") else {
                throw SkillError.escapeRejected
            }
        }
        return try readUTF8File(at: candidate,
                                maxBytes: SkillLimits.maxResourceBytes,
                                oversized: .resourceTooLarge(relativePath))
    }

    // MARK: - 内部实现

    private func resolvedSkill(_ identifier: String) throws -> Skill {
        if skills.isEmpty { _ = try? scan() }
        if let skill = skills.first(where: { $0.id == identifier || $0.name == identifier }) {
            return skill
        }
        if let rejection = invalidSkills[identifier] { throw rejection }
        throw SkillError.skillNotFound(identifier)
    }

    private func validatedFrontmatter(at directoryURL: URL) throws -> SkillFrontmatter {
        let skillMDURL = directoryURL.appendingPathComponent("SKILL.md")
        guard fileManager.fileExists(atPath: skillMDURL.path) else {
            throw SkillError.missingSKILLMD
        }
        guard !isSymbolicLink(at: skillMDURL) else { throw SkillError.symlinkRejected }
        let markdown = try readUTF8File(at: skillMDURL,
                                        maxBytes: SkillLimits.maxBodyBytes,
                                        oversized: .bodyTooLarge)
        let frontmatter = try SkillFrontmatterParser.parse(markdown)
        try SkillManager.validateSkillName(frontmatter.name)
        return frontmatter
    }

    private func readUTF8File(at url: URL, maxBytes: Int, oversized: SkillError) throws -> String {
        if let attributes = try? fileManager.attributesOfItem(atPath: url.path),
           let size = attributes[.size] as? NSNumber,
           size.intValue > maxBytes {
            throw oversized
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw SkillError.storage
        }
        guard data.count <= maxBytes else { throw oversized }
        guard let text = String(data: data, encoding: .utf8) else { throw SkillError.encoding }
        return text
    }

    private func loadState() throws -> [String: Bool] {
        guard fileManager.fileExists(atPath: stateURL.path) else { return [:] }
        let data = try Data(contentsOf: stateURL)
        struct StateDocument: Codable {
            var version: Int
            var skills: [String: Bool]
        }
        let document = try JSONDecoder().decode(StateDocument.self, from: data)
        guard document.version == 1 else {
            throw SkillError.unsupportedMetadataVersion(document.version)
        }
        return document.skills
    }

    private func saveState() throws {
        struct StateDocument: Codable {
            var version: Int
            var skills: [String: Bool]
        }
        let data = try JSONEncoder().encode(StateDocument(version: 1, skills: enabledOverrides))
        do {
            try fileManager.createDirectory(at: stateRoot, withIntermediateDirectories: true)
            try data.write(to: stateURL, options: .atomic)
        } catch {
            throw SkillError.storage
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var flag: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &flag) && flag.boolValue
    }

    private func isSymbolicLink(at url: URL) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
            return false
        }
        return (attributes[.type] as? FileAttributeType) == .typeSymbolicLink
    }
}
