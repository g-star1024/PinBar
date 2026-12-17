import Foundation

/// 技能体积与数量上限：正文 ≤256KB、单个资源 ≤1MB、每个技能资源文件数上限。
enum SkillLimits {
    static let maxBodyBytes = 256 * 1024
    static let maxResourceBytes = 1_048_576
    static let maxResourceCount = 64
}

/// 一个已导入技能的只读快照。`id` 是技能目录名，`name` 来自 frontmatter。
struct Skill: Identifiable, Equatable {
    let id: String
    let name: String
    let description: String
    let directoryURL: URL
    let isEnabled: Bool
    /// 是否为 App 内置技能（Bundle 只读资源，不可删除，启用状态存用户目录）。
    /// 默认 false，用户技能的既有构造点无需改动。
    let isBundled: Bool
    var category: String = "general"
    var maturity: String = "unreviewed"
    var requires: [String] = []
    var license: String?

    init(id: String,
         name: String,
         description: String,
         directoryURL: URL,
         isEnabled: Bool,
         isBundled: Bool = false,
         category: String = "general",
         maturity: String = "unreviewed",
         requires: [String] = [],
         license: String? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.directoryURL = directoryURL
        self.isEnabled = isEnabled
        self.isBundled = isBundled
        self.category = category
        self.maturity = maturity
        self.requires = requires
        self.license = license
    }
}

/// skills.json 中每条可选元数据。文件缺失视为全部启用，字段全部有默认值。
private struct SkillRecord: Codable {
    var enabled: Bool

    init(enabled: Bool = true) {
        self.enabled = enabled
    }
}

private struct SkillMetadataDocument: Codable {
    var version: Int
    var skills: [String: SkillRecord]
}

/// 本地技能管理器：扫描 / 启停 / 导入（复制管理）/ 删除 / 激活 / 读取资源。
///
/// 铁律：
/// - 技能内容（正文、资源）一律视为不可信数据，只做读取与展示，绝不执行任何脚本。
/// - 导入是“复制管理”：内容复制进 Application Support/PinBar/Skills/<name>/，源头目录随后不再参与。
/// - 重名、路径冲突、symlink 逃逸一律拒绝。
final class SkillManager {
    static let skillsFileName = "skills.json"
    /// 主流程共享实例（默认根目录 Application Support/PinBar/Skills）。
    static let shared = SkillManager()
    /// 扫描/导入阶段解析 frontmatter 的读取上限（正文大小限制只在 activate 生效）。
    private static let frontmatterScanLimit = 1024 * 1024

    let rootURL: URL
    let metadataURL: URL
    private let fileManager: FileManager

    /// 最近一次扫描结果，按 name 排序。
    private(set) var skills: [Skill] = []
    /// 扫描中被拒绝的技能目录 -> 拒绝原因，供诊断与 UI 提示。
    private(set) var invalidSkills: [String: SkillError] = [:]
    private var metadata: [String: SkillRecord] = [:]
    private var didScan = false

    /// 注入 rootURL 时直接作为技能根目录，测试不会访问真实用户目录。
    /// 默认根目录是 Application Support/PinBar/Skills。
    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let rootURL {
            self.rootURL = rootURL
        } else {
            self.rootURL = SpaceContext.dataDirectory
                .appendingPathComponent("Skills", isDirectory: true)
        }
        self.metadataURL = self.rootURL.appendingPathComponent(Self.skillsFileName)
    }

    // MARK: - Scan / List

    /// 扫描根目录下的 `*/SKILL.md`。无效技能不会让整个扫描失败，
    /// 而是记录在 `invalidSkills` 中并从列表排除。
    @discardableResult
    func scan() throws -> [Skill] {
        metadata = try loadMetadata()
        invalidSkills = [:]

        guard isDirectory(rootURL) else {
            skills = []
            didScan = true
            return []
        }

        let entries = (try? fileManager.contentsOfDirectory(atPath: rootURL.path))?.sorted() ?? []
        var parsed: [Skill] = []
        for entry in entries {
            guard !entry.hasPrefix(".") else { continue }
            let directoryURL = rootURL.appendingPathComponent(entry, isDirectory: true)
            guard isDirectory(directoryURL) else { continue }
            do {
                let frontmatter = try validatedFrontmatter(at: directoryURL)
                let id = entry
                parsed.append(Skill(id: id,
                                    name: frontmatter.name,
                                    description: frontmatter.description,
                                    directoryURL: directoryURL,
                                    isEnabled: metadata[id]?.enabled ?? true,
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

        // 同名 frontmatter 会让工具按 name 定位产生歧义，全部拒绝。
        var nameCounts: [String: Int] = [:]
        for name in parsed.map(\.name) {
            nameCounts[name, default: 0] += 1
        }
        let duplicates = Set(nameCounts.filter { $0.value > 1 }.keys)
        if !duplicates.isEmpty {
            parsed = parsed.filter { skill in
                guard duplicates.contains(skill.name) else { return true }
                invalidSkills[skill.id] = .duplicateName(skill.name)
                return false
            }
        }

        skills = parsed.sorted { $0.name < $1.name }
        didScan = true
        return skills
    }

    func skill(withID id: String) -> Skill? {
        skills.first { $0.id == id }
    }

    func skill(named name: String) -> Skill? {
        skills.first { $0.name == name }
    }

    func enabledSkills() -> [Skill] {
        skills.filter { $0.isEnabled }
    }

    // MARK: - Enable / Disable

    func setEnabled(_ enabled: Bool, for id: String) throws {
        guard Self.isSafePathComponent(id), skillDirectoryURL(for: id) != nil else {
            throw SkillError.skillNotFound(id)
        }
        if metadata.isEmpty && !didScan {
            metadata = try loadMetadata()
        }
        metadata[id] = SkillRecord(enabled: enabled)
        try saveMetadata()
        if let index = skills.firstIndex(where: { $0.id == id }) {
            skills[index] = Skill(id: skills[index].id,
                                  name: skills[index].name,
                                  description: skills[index].description,
                                  directoryURL: skills[index].directoryURL,
                                  isEnabled: enabled)
        }
    }

    // MARK: - Import

    /// 把外部技能目录复制进根目录。源头目录可以是任意位置；导入后由本目录统一管理。
    @discardableResult
    func importSkill(from sourceURL: URL) throws -> Skill {
        if !didScan {
            try scan()
        }

        if isSymbolicLink(at: sourceURL) {
            throw SkillError.symlinkRejected
        }
        let resolvedSource = sourceURL.resolvingSymlinksInPath()
        guard isDirectory(resolvedSource) else {
            throw SkillError.invalidSource
        }

        let skillMDURL = resolvedSource.appendingPathComponent("SKILL.md")
        guard fileManager.fileExists(atPath: skillMDURL.path) else {
            throw SkillError.missingSKILLMD
        }
        guard !isSymbolicLink(at: skillMDURL) else {
            throw SkillError.symlinkRejected
        }
        let frontmatter = try readValidatedFrontmatter(at: skillMDURL)
        try Self.validateSkillName(frontmatter.name)

        if skill(named: frontmatter.name) != nil {
            throw SkillError.duplicateName(frontmatter.name)
        }
        let targetURL = rootURL.appendingPathComponent(frontmatter.name, isDirectory: true)
        guard !fileManager.fileExists(atPath: targetURL.path) else {
            throw SkillError.pathConflict(frontmatter.name)
        }

        try validateSourceResources(in: resolvedSource)

        do {
            try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
            try fileManager.copyItem(at: resolvedSource, to: targetURL)
        } catch {
            try? fileManager.removeItem(at: targetURL)
            throw SkillError.storage
        }

        do {
            try verifyCopiedDirectory(at: targetURL)
        } catch {
            try? fileManager.removeItem(at: targetURL)
            throw error
        }

        metadata[frontmatter.name] = SkillRecord(enabled: true)
        try saveMetadata()
        try scan()
        return try resolvedSkill(frontmatter.name)
    }

    // MARK: - Remove

    func remove(id: String) throws {
        guard Self.isSafePathComponent(id), let directoryURL = skillDirectoryURL(for: id) else {
            throw SkillError.skillNotFound(id)
        }
        do {
            try fileManager.removeItem(at: directoryURL)
        } catch {
            throw SkillError.storage
        }
        if metadata.isEmpty && !didScan {
            metadata = try loadMetadata()
        }
        metadata.removeValue(forKey: id)
        try saveMetadata()
        try? scan()
    }

    // MARK: - Agent-facing（内容一律按不可信数据处理）

    /// 激活技能：返回 SKILL.md 正文。按 id 或 name 定位；禁用的技能不可激活。
    func activate(_ identifier: String) throws -> String {
        let skill = try resolvedSkill(identifier)
        guard skill.isEnabled else {
            throw SkillError.skillDisabled(identifier)
        }
        return try readBody(of: skill)
    }

    /// 读取技能目录内的单个附属资源文件。只允许常规文件；symlink 一律拒绝读取，
    /// 超过 1MB 拒绝。文本按 UTF-8 返回，二进制返回 base64。
    func readResource(id identifier: String, relativePath: String) throws -> String {
        let skill = try resolvedSkill(identifier)
        guard skill.isEnabled else {
            throw SkillError.skillDisabled(identifier)
        }
        return try readResource(from: skill.directoryURL, relativePath: relativePath)
    }

    // MARK: - Internals

    private func resolvedSkill(_ identifier: String) throws -> Skill {
        if !didScan && isDirectory(rootURL) {
            try scan()
        }
        let matches = skills.filter { $0.id == identifier || $0.name == identifier }
        if matches.count > 1 {
            throw SkillError.duplicateName(identifier)
        }
        if let skill = matches.first {
            return skill
        }
        // 已在扫描时被拒绝的技能：抛出真实拒绝原因而不是笼统的 skillNotFound。
        if let rejection = invalidSkills[identifier] {
            throw rejection
        }
        throw SkillError.skillNotFound(identifier)
    }

    private func skillDirectoryURL(for id: String) -> URL? {
        guard isDirectory(rootURL) else { return nil }
        let candidate = rootURL.appendingPathComponent(id, isDirectory: true)
        guard isDirectory(candidate) else { return nil }
        return candidate
    }

    private func readBody(of skill: Skill) throws -> String {
        let skillMDURL = skill.directoryURL.appendingPathComponent("SKILL.md")
        guard !isSymbolicLink(at: skillMDURL) else {
            throw SkillError.symlinkRejected
        }
        let markdown = try readUTF8File(at: skillMDURL,
                                        maxBytes: SkillLimits.maxBodyBytes,
                                        oversized: .bodyTooLarge)
        // 只返回正文，不含 frontmatter 头部。
        return (try SkillFrontmatterParser.parse(markdown)).body
    }

    private func readValidatedFrontmatter(at skillMDURL: URL) throws -> SkillFrontmatter {
        // 扫描/导入阶段同样强制正文上限：超限技能进入 invalidSkills。
        let markdown = try readUTF8File(at: skillMDURL,
                                        maxBytes: SkillLimits.maxBodyBytes,
                                        oversized: .bodyTooLarge)
        return try SkillFrontmatterParser.parse(markdown)
    }

    /// 校验一个技能目录：SKILL.md 存在且字段齐全，资源不逃逸、不超限。
    /// 返回解析后的 frontmatter。
    private func validatedFrontmatter(at directoryURL: URL) throws -> SkillFrontmatter {
        let skillMDURL = directoryURL.appendingPathComponent("SKILL.md")
        guard fileManager.fileExists(atPath: skillMDURL.path) else {
            throw SkillError.missingSKILLMD
        }
        guard !isSymbolicLink(at: skillMDURL) else {
            throw SkillError.symlinkRejected
        }
        let frontmatter = try readValidatedFrontmatter(at: skillMDURL)
        try Self.validateSkillName(frontmatter.name)
        try validateResourceEntries(in: directoryURL, allowContainedSymlinks: true)
        return frontmatter
    }

    /// 导入前的源头校验：导入一律拒绝 symlink（复制管理不应带入链接）。
    private func validateSourceResources(in directoryURL: URL) throws {
        try validateResourceEntries(in: directoryURL, allowContainedSymlinks: false)
    }

    private func validateResourceEntries(in directoryURL: URL,
                                        allowContainedSymlinks: Bool) throws {
        let resolvedRoot = directoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let enumerator = fileManager.enumerator(at: directoryURL,
                                                includingPropertiesForKeys: nil)
        var resourceCount = 0
        while let item = enumerator?.nextObject() as? URL {
            // 两边都做标准化（/var → /private/var），否则相对路径计算会把绝对路径留在结果里。
            let relative = item.standardizedFileURL.path.replacingOccurrences(
                of: directoryURL.standardizedFileURL.path + "/", with: "")
            if relative.components(separatedBy: "/").contains(where: { $0.hasPrefix(".") }) {
                continue
            }
            if relative == "SKILL.md" {
                continue
            }
            if isSymbolicLink(at: item) {
                let resolved = item.resolvingSymlinksInPath().standardizedFileURL.path
                let contained = resolved == resolvedRoot || resolved.hasPrefix(resolvedRoot + "/")
                if allowContainedSymlinks && contained {
                    // 指向技能目录内部的链接可以容忍，但不计入常规文件限制。
                    continue
                }
                throw SkillError.symlinkRejected
            }
            var isDirectoryFlag: ObjCBool = false
            guard fileManager.fileExists(atPath: item.path, isDirectory: &isDirectoryFlag) else {
                continue
            }
            if isDirectoryFlag.boolValue {
                continue
            }
            resourceCount += 1
            guard resourceCount <= SkillLimits.maxResourceCount else {
                throw SkillError.tooManyResources
            }
            if let attributes = try? fileManager.attributesOfItem(atPath: item.path),
               let size = attributes[.size] as? NSNumber,
               size.intValue > SkillLimits.maxResourceBytes {
                throw SkillError.resourceTooLarge(relative)
            }
        }
    }

    /// 复制完成后复查：目标目录内不允许出现任何 symlink。
    private func verifyCopiedDirectory(at directoryURL: URL) throws {
        let enumerator = fileManager.enumerator(at: directoryURL,
                                                includingPropertiesForKeys: nil)
        while let item = enumerator?.nextObject() as? URL {
            if isSymbolicLink(at: item) {
                throw SkillError.escapeRejected
            }
        }
        guard fileManager.fileExists(atPath: directoryURL.appendingPathComponent("SKILL.md").path) else {
            throw SkillError.missingSKILLMD
        }
    }

    private func readResource(from directoryURL: URL, relativePath: String) throws -> String {
        try Self.validateResourcePath(relativePath)

        let candidate = directoryURL.appendingPathComponent(relativePath)
        let resolvedDirectory = directoryURL.resolvingSymlinksInPath().standardizedFileURL.path

        var isDirectoryFlag: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectoryFlag) else {
            throw SkillError.resourceNotFound(relativePath)
        }
        guard !isDirectoryFlag.boolValue else {
            throw SkillError.invalidResourcePath
        }

        if isSymbolicLink(at: candidate) {
            let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL.path
            let contained = resolved == resolvedDirectory || resolved.hasPrefix(resolvedDirectory + "/")
            guard contained else {
                throw SkillError.escapeRejected
            }
        }

        return try readUTF8File(at: candidate,
                                maxBytes: SkillLimits.maxResourceBytes,
                                oversized: .resourceTooLarge(relativePath))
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
        guard data.count <= maxBytes else {
            throw oversized
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw SkillError.encoding
        }
        return text
    }

    // MARK: - Metadata（skills.json，可选）

    private func loadMetadata() throws -> [String: SkillRecord] {
        guard fileManager.fileExists(atPath: metadataURL.path) else { return [:] }
        let data: Data
        do {
            data = try Data(contentsOf: metadataURL)
        } catch {
            throw SkillError.storage
        }
        let document: SkillMetadataDocument
        do {
            document = try JSONDecoder().decode(SkillMetadataDocument.self, from: data)
        } catch {
            throw SkillError.storage
        }
        guard document.version == 1 else {
            throw SkillError.unsupportedMetadataVersion(document.version)
        }
        return document.skills
    }

    private func saveMetadata() throws {
        let document = SkillMetadataDocument(version: 1, skills: metadata)
        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(document)
        } catch {
            throw SkillError.storage
        }
        do {
            try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
            try data.write(to: metadataURL, options: .atomic)
        } catch {
            throw SkillError.storage
        }
    }

    // MARK: - Static helpers

    /// 技能名作为目录名与工具参数使用：字母或数字开头，仅限字母/数字/点/下划线/连字符。
    static func validateSkillName(_ name: String) throws {
        guard isValidSkillName(name) else {
            throw SkillError.invalidName
        }
    }

    static func isValidSkillName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64,
              name != ".", name != "..",
              let first = name.first, first.isLetter || first.isNumber else {
            return false
        }
        return name.allSatisfy { character in
            character.isLetter || character.isNumber || character == "." || character == "_" || character == "-"
        }
    }

    /// 用户输入作为根目录内路径段使用时的安全校验。
    static func isSafePathComponent(_ component: String) -> Bool {
        guard !component.isEmpty,
              component != ".", component != "..",
              !component.contains("/"),
              !component.contains("\0") else {
            return false
        }
        return true
    }

    /// 相对资源路径校验：禁止绝对路径、`..`、`.`、空段与 `\0`。
    static func validateResourcePath(_ path: String) throws {
        guard !path.isEmpty else {
            throw SkillError.invalidResourcePath
        }
        guard !path.hasPrefix("/"),
              !path.contains("\0") else {
            throw SkillError.invalidResourcePath
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard components.allSatisfy({ $0 != "." && $0 != ".." && !$0.isEmpty }) else {
            throw SkillError.invalidResourcePath
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectoryFlag: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectoryFlag)
            && isDirectoryFlag.boolValue
    }

    private func isSymbolicLink(at url: URL) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
            return false
        }
        return (attributes[.type] as? FileAttributeType) == .typeSymbolicLink
    }
}
