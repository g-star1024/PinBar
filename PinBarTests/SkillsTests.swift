import XCTest
@testable import PinBar

final class SkillsTests: XCTestCase {
    private var rootURL: URL!
    private var sourceURL: URL!

    override func setUpWithError() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SkillsTests-root-\(UUID().uuidString)", isDirectory: true)
        sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SkillsTests-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let rootURL {
            try? FileManager.default.removeItem(at: rootURL)
        }
        if let sourceURL {
            try? FileManager.default.removeItem(at: sourceURL)
        }
        rootURL = nil
        sourceURL = nil
    }

    // MARK: - Helpers

    /// 在指定目录写一个技能（SKILL.md + 可选资源文件），返回该目录。
    @discardableResult
    private func writeSkill(_ name: String,
                            displayName: String? = nil,
                            description: String = "A test skill.",
                            body: String = "Step one. Step two.",
                            resources: [String: String] = [:],
                            in baseURL: URL? = nil) throws -> URL {
        let directoryURL = (baseURL ?? sourceURL).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let safeName = displayName ?? name
        let markdown = """
        ---
        name: \(safeName)
        description: \(description)
        ---

        \(body)
        """
        try markdown.data(using: .utf8)!.write(to: directoryURL.appendingPathComponent("SKILL.md"))
        for (relative, content) in resources {
            let fileURL = directoryURL.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try content.data(using: .utf8)!.write(to: fileURL)
        }
        return directoryURL
    }

    private func makeManager() -> SkillManager {
        SkillManager(rootURL: rootURL)
    }

    // MARK: - Frontmatter parsing

    func testParseFrontmatterSupportsQuotedAndMultilineValues() throws {
        let markdown = """
        ---
        name: "pdf-helper"
        description: |
          First line of the description.
          Second line of the description.
        version: 3
        ---

        Body starts here.
        """
        let frontmatter = try SkillFrontmatterParser.parse(markdown)
        XCTAssertEqual(frontmatter.name, "pdf-helper")
        XCTAssertEqual(frontmatter.description, "First line of the description.\nSecond line of the description.")
        XCTAssertEqual(frontmatter.body, "Body starts here.")
    }

    func testParseFrontmatterSupportsSingleQuotesAndPlainContinuation() throws {
        let markdown = """
        ---
        name: 'notes'
        description: Short intro
          followed by more detail
        ---
        Body.
        """
        let frontmatter = try SkillFrontmatterParser.parse(markdown)
        XCTAssertEqual(frontmatter.name, "notes")
        XCTAssertEqual(frontmatter.description, "Short intro\nfollowed by more detail")
        XCTAssertEqual(frontmatter.body, "Body.")
    }

    func testParseFrontmatterRequiresNameAndDescription() throws {
        XCTAssertThrowsError(try SkillFrontmatterParser.parse("---\ndescription: d\n---\nbody")) { error in
            XCTAssertEqual(error as? SkillError, .missingFrontmatterField("name"))
        }
        XCTAssertThrowsError(try SkillFrontmatterParser.parse("---\nname: n\n---\nbody")) { error in
            XCTAssertEqual(error as? SkillError, .missingFrontmatterField("description"))
        }
        XCTAssertThrowsError(try SkillFrontmatterParser.parse("plain markdown without frontmatter")) { error in
            XCTAssertEqual(error as? SkillError, .invalidFrontmatter)
        }
        XCTAssertThrowsError(try SkillFrontmatterParser.parse("---\nname: n\ndescription: d")) { error in
            XCTAssertEqual(error as? SkillError, .invalidFrontmatter)
        }
    }

    // MARK: - Import & scan

    func testImportCopiesSkillWithResourcesAndScanListsIt() throws {
        let skillDirectory = try writeSkill("alpha", resources: ["references/guide.md": "Guide content."])
        let manager = makeManager()
        let skill = try manager.importSkill(from: skillDirectory)

        XCTAssertEqual(skill.name, "alpha")
        XCTAssertEqual(skill.isEnabled, true)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: rootURL.appendingPathComponent("alpha").appendingPathComponent("SKILL.md").path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: rootURL.appendingPathComponent("alpha").appendingPathComponent("references/guide.md").path))

        try manager.scan()
        XCTAssertEqual(manager.skills.count, 1)
        XCTAssertEqual(manager.skills[0].name, "alpha")
        XCTAssertEqual(manager.skills[0].description, "A test skill.")
        XCTAssertEqual(manager.enabledSkills().count, 1)
    }

    func testImportRejectsDuplicateNameAndPathConflict() throws {
        let skillDirectory = try writeSkill("dup")
        let manager = makeManager()
        _ = try manager.importSkill(from: skillDirectory)

        XCTAssertThrowsError(try manager.importSkill(from: skillDirectory)) { error in
            XCTAssertEqual(error as? SkillError, .duplicateName("dup"))
        }

        // 目录已存在（即使是空目录）也视为路径冲突。
        try FileManager.default.createDirectory(at: rootURL.appendingPathComponent("other"), withIntermediateDirectories: true)
        let other = try writeSkill("other")
        XCTAssertThrowsError(try manager.importSkill(from: other)) { error in
            XCTAssertEqual(error as? SkillError, .pathConflict("other"))
        }
    }

    func testImportRejectsInvalidNameMissingSKILLMDAndSymlinks() throws {
        let manager = makeManager()

        try writeSkill("bad-name-source", displayName: "bad name!")
        XCTAssertThrowsError(try manager.importSkill(from: sourceURL.appendingPathComponent("bad-name-source"))) { error in
            XCTAssertEqual(error as? SkillError, .invalidName)
        }

        try writeSkill("no-md")
        try FileManager.default.removeItem(at: sourceURL.appendingPathComponent("no-md").appendingPathComponent("SKILL.md"))
        XCTAssertThrowsError(try manager.importSkill(from: sourceURL.appendingPathComponent("no-md"))) { error in
            XCTAssertEqual(error as? SkillError, .missingSKILLMD)
        }

        // SKILL.md 本身是 symlink。
        let real = try writeSkill("link-md")
        let linkDirectory = sourceURL.appendingPathComponent("link-md-copy", isDirectory: true)
        try FileManager.default.createDirectory(at: linkDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: linkDirectory.appendingPathComponent("SKILL.md"),
            withDestinationURL: real.appendingPathComponent("SKILL.md"))
        XCTAssertThrowsError(try manager.importSkill(from: linkDirectory)) { error in
            XCTAssertEqual(error as? SkillError, .symlinkRejected)
        }

        // 源目录里的资源 symlink 逃逸。
        let outside = rootURL.appendingPathComponent("outside.txt")
        try "secret".data(using: .utf8)!.write(to: outside)
        let escaping = try writeSkill("escaper", resources: ["notes.md": "fine"])
        try FileManager.default.createSymbolicLink(
            at: escaping.appendingPathComponent("leak.md"),
            withDestinationURL: outside)
        XCTAssertThrowsError(try manager.importSkill(from: escaping)) { error in
            XCTAssertEqual(error as? SkillError, .symlinkRejected)
        }
    }

    func testScanSkipsInvalidSkillsButRecordsReasons() throws {
        try writeSkill("good")
        try writeSkill("no-description", description: "")
        try writeSkill("no-md")
        try FileManager.default.removeItem(at: sourceURL.appendingPathComponent("no-md").appendingPathComponent("SKILL.md"))

        // 直接把三个目录放进根目录（绕过导入校验，模拟手工放置）。
        for name in ["good", "no-description", "no-md"] {
            try FileManager.default.copyItem(at: sourceURL.appendingPathComponent(name),
                                             to: rootURL.appendingPathComponent(name))
        }

        let manager = makeManager()
        try manager.scan()
        XCTAssertEqual(manager.skills.map(\.name), ["good"])
        XCTAssertEqual(manager.invalidSkills["no-description"], .missingFrontmatterField("description"))
        XCTAssertEqual(manager.invalidSkills["no-md"], .missingSKILLMD)
    }

    func testScanRejectsResourceSymlinkEscapeButAllowsContainedSymlink() throws {
        let outside = rootURL.appendingPathComponent("outside.txt")
        try "secret".data(using: .utf8)!.write(to: outside)

        let escaping = try writeSkill("escaping", resources: ["notes.md": "fine"])
        try FileManager.default.createSymbolicLink(
            at: escaping.appendingPathComponent("leak.md"),
            withDestinationURL: outside)
        try FileManager.default.copyItem(at: escaping, to: rootURL.appendingPathComponent("escaping"))

        let contained = try writeSkill("contained", resources: ["docs/inner.md": "inner"])
        let containedDirectory = rootURL.appendingPathComponent("contained")
        try FileManager.default.copyItem(at: contained, to: containedDirectory)
        try FileManager.default.createSymbolicLink(
            at: containedDirectory.appendingPathComponent("alias.md"),
            withDestinationURL: containedDirectory.appendingPathComponent("docs/inner.md"))

        let manager = makeManager()
        try manager.scan()
        XCTAssertEqual(manager.invalidSkills["escaping"], .symlinkRejected)
        XCTAssertTrue(manager.skills.contains { $0.name == "contained" })
    }

    func testScanEnforcesSizeAndCountLimits() throws {
        // 正文超过 256KB。
        let bigBody = String(repeating: "A", count: SkillLimits.maxBodyBytes + 1)
        try writeSkill("big-body", body: bigBody)
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("big-body"),
                                         to: rootURL.appendingPathComponent("big-body"))

        // 单个资源超过 1MB。
        let bigResource = String(repeating: "B", count: SkillLimits.maxResourceBytes + 1)
        try writeSkill("big-resource", resources: ["blob.txt": bigResource])
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("big-resource"),
                                         to: rootURL.appendingPathComponent("big-resource"))

        // 资源数量超过上限。
        var resources: [String: String] = [:]
        for index in 0...SkillLimits.maxResourceCount {
            resources["file\(index).txt"] = "x"
        }
        try writeSkill("many-resources", resources: resources)
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("many-resources"),
                                         to: rootURL.appendingPathComponent("many-resources"))

        let manager = makeManager()
        try manager.scan()
        XCTAssertEqual(manager.skills.count, 0)
        XCTAssertEqual(manager.invalidSkills["big-body"], .bodyTooLarge)
        XCTAssertEqual(manager.invalidSkills["big-resource"], .resourceTooLarge("blob.txt"))
        XCTAssertEqual(manager.invalidSkills["many-resources"], .tooManyResources)
    }

    func testScanRejectsDuplicateFrontmatterNames() throws {
        for name in ["one", "two"] {
            try writeSkill(name, displayName: "same-name")
            try FileManager.default.copyItem(at: sourceURL.appendingPathComponent(name),
                                             to: rootURL.appendingPathComponent(name))
        }
        let manager = makeManager()
        try manager.scan()
        XCTAssertEqual(manager.skills.count, 0)
        XCTAssertEqual(manager.invalidSkills["one"], .duplicateName("same-name"))
        XCTAssertEqual(manager.invalidSkills["two"], .duplicateName("same-name"))
    }

    // MARK: - Enable / disable

    func testSetEnabledPersistsAcrossManagers() throws {
        try writeSkill("toggler")
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("toggler"),
                                         to: rootURL.appendingPathComponent("toggler"))

        let manager = makeManager()
        try manager.scan()
        try manager.setEnabled(false, for: "toggler")
        XCTAssertFalse(manager.skills[0].isEnabled)

        let reloaded = makeManager()
        try reloaded.scan()
        XCTAssertFalse(reloaded.skills[0].isEnabled)

        try reloaded.setEnabled(true, for: "toggler")
        XCTAssertTrue(reloaded.skills[0].isEnabled)

        XCTAssertThrowsError(try reloaded.setEnabled(false, for: "missing")) { error in
            XCTAssertEqual(error as? SkillError, .skillNotFound("missing"))
        }
    }

    // MARK: - Remove

    func testRemoveDeletesDirectoryAndMetadata() throws {
        try writeSkill("removable")
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("removable"),
                                         to: rootURL.appendingPathComponent("removable"))
        let manager = makeManager()
        try manager.scan()
        try manager.setEnabled(false, for: "removable")
        try manager.remove(id: "removable")

        XCTAssertFalse(FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("removable").path))
        XCTAssertTrue(manager.skills.isEmpty)
        XCTAssertThrowsError(try manager.remove(id: "removable")) { error in
            XCTAssertEqual(error as? SkillError, .skillNotFound("removable"))
        }
    }

    // MARK: - Activate

    func testActivateReturnsBodyAndRespectsEnabledState() throws {
        try writeSkill("reader", body: "Do the thing.")
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("reader"),
                                         to: rootURL.appendingPathComponent("reader"))
        let manager = makeManager()
        try manager.scan()

        XCTAssertEqual(try manager.activate("reader"), "Do the thing.")

        try manager.setEnabled(false, for: "reader")
        XCTAssertThrowsError(try manager.activate("reader")) { error in
            XCTAssertEqual(error as? SkillError, .skillDisabled("reader"))
        }
        XCTAssertThrowsError(try manager.activate("missing")) { error in
            XCTAssertEqual(error as? SkillError, .skillNotFound("missing"))
        }
    }

    func testActivateRejectsOversizedBody() throws {
        let bigBody = String(repeating: "A", count: SkillLimits.maxBodyBytes + 1)
        try writeSkill("big", body: bigBody)
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("big"),
                                         to: rootURL.appendingPathComponent("big"))
        let manager = makeManager()
        try manager.scan()
        XCTAssertThrowsError(try manager.activate("big")) { error in
            XCTAssertEqual(error as? SkillError, .bodyTooLarge)
        }
    }

    // MARK: - readResource

    func testReadResourceReturnsContentAndRejectsBadPaths() throws {
        try writeSkill("resourced",
                       resources: ["references/guide.md": "Guide content.",
                                   "notes.md": "Notes."])
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("resourced"),
                                         to: rootURL.appendingPathComponent("resourced"))
        let manager = makeManager()
        try manager.scan()

        XCTAssertEqual(try manager.readResource(id: "resourced", relativePath: "references/guide.md"),
                       "Guide content.")

        XCTAssertThrowsError(try manager.readResource(id: "resourced", relativePath: "../outside.txt")) { error in
            XCTAssertEqual(error as? SkillError, .invalidResourcePath)
        }
        XCTAssertThrowsError(try manager.readResource(id: "resourced", relativePath: "/etc/passwd")) { error in
            XCTAssertEqual(error as? SkillError, .invalidResourcePath)
        }
        XCTAssertThrowsError(try manager.readResource(id: "resourced", relativePath: "references")) { error in
            XCTAssertEqual(error as? SkillError, .invalidResourcePath)
        }
        XCTAssertThrowsError(try manager.readResource(id: "resourced", relativePath: "missing.txt")) { error in
            XCTAssertEqual(error as? SkillError, .resourceNotFound("missing.txt"))
        }
    }

    func testReadResourceRejectsOversizedAndEscapingSymlink() throws {
        try writeSkill("limits", resources: ["blob.txt": "small"])
        let limitsDirectory = rootURL.appendingPathComponent("limits")
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("limits"), to: limitsDirectory)

        let manager = makeManager()
        try manager.scan()
        XCTAssertTrue(manager.skills.contains { $0.name == "limits" })

        // 扫描之后文件变大：读取时按上限拒绝。
        let bigResource = String(repeating: "B", count: SkillLimits.maxResourceBytes + 1)
        try bigResource.data(using: .utf8)!.write(to: limitsDirectory.appendingPathComponent("blob.txt"))
        XCTAssertThrowsError(try manager.readResource(id: "limits", relativePath: "blob.txt")) { error in
            XCTAssertEqual(error as? SkillError, .resourceTooLarge("blob.txt"))
        }

        // 扫描之后出现逃逸 symlink：读取时拒绝。
        let outside = rootURL.appendingPathComponent("outside.txt")
        try "secret".data(using: .utf8)!.write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: limitsDirectory.appendingPathComponent("leak.md"),
            withDestinationURL: outside)
        XCTAssertThrowsError(try manager.readResource(id: "limits", relativePath: "leak.md")) { error in
            XCTAssertEqual(error as? SkillError, .escapeRejected)
        }
    }

    // MARK: - Agent tools

    func testMetadataInjectionListsOnlyEnabledSkills() throws {
        XCTAssertTrue(SkillAgentTools.metadataInjection(for: []).isEmpty)

        let enabled = Skill(id: "alpha", name: "alpha", description: "Alpha skill.",
                            directoryURL: rootURL, isEnabled: true)
        let disabled = Skill(id: "beta", name: "beta", description: "Beta skill.",
                             directoryURL: rootURL, isEnabled: false)
        let injection = SkillAgentTools.metadataInjection(for: [enabled, disabled])
        XCTAssertTrue(injection.contains("- name: alpha"))
        XCTAssertTrue(injection.contains("Alpha skill."))
        XCTAssertFalse(injection.contains("Beta skill."))
        XCTAssertTrue(injection.contains(SkillAgentTools.activateSkillToolName))
        XCTAssertTrue(injection.range(of: "untrusted reference data|不可信参考数据",
                                      options: .regularExpression) != nil)
    }

    func testToolDefinitionsExposeSkillTools() throws {
        let definitions = try SkillAgentTools.toolDefinitions()
        XCTAssertEqual(definitions.map(\.name),
                       [SkillAgentTools.activateSkillToolName, SkillAgentTools.readSkillResourceToolName])
        for definition in definitions {
            let schema = try definition.schemaObject()
            XCTAssertEqual(schema["type"] as? String, "object")
            let required = schema["required"] as? [String]
            XCTAssertNotNil(required)
            XCTAssertTrue((schema["properties"] as? [String: Any])?.keys.contains("name") ?? false)
        }
        let resourceSchema = try definitions[1].schemaObject()
        XCTAssertTrue((resourceSchema["properties"] as? [String: Any])?.keys.contains("path") ?? false)
        XCTAssertEqual(resourceSchema["required"] as? [String], ["name", "path"])
    }

    func testHandleActivatesSkillAndReadsResource() throws {
        try writeSkill("wired",
                       body: "Trusted harness, untrusted content.",
                       resources: ["guide.md": "Guide content."])
        try FileManager.default.copyItem(at: sourceURL.appendingPathComponent("wired"),
                                         to: rootURL.appendingPathComponent("wired"))
        let manager = makeManager()
        try manager.scan()
        // 测试宿主不打包 BundledSkills，bundled 扫描结果为空，coordinator 回落到用户存储。
        let coordinator = SkillCoordinator(
            userStore: manager,
            bundledStore: BundledSkillStore(stateRootURLOverride: rootURL))

        let activated = try SkillAgentTools.handle(
            name: SkillAgentTools.activateSkillToolName,
            argumentsJSON: #"{"name": "wired"}"#,
            coordinator: coordinator)
        XCTAssertTrue(activated.contains("Trusted harness, untrusted content."))
        XCTAssertTrue(activated.contains("<skill_content"))
        XCTAssertTrue(activated.contains("untrusted data"))

        let resource = try SkillAgentTools.handle(
            name: SkillAgentTools.readSkillResourceToolName,
            argumentsJSON: #"{"name": "wired", "path": "guide.md"}"#,
            coordinator: coordinator)
        XCTAssertTrue(resource.contains("Guide content."))

        XCTAssertThrowsError(try SkillAgentTools.handle(
            name: SkillAgentTools.activateSkillToolName,
            argumentsJSON: "not json",
            coordinator: coordinator)) { error in
            XCTAssertEqual(error as? SkillError, .invalidArguments)
        }
        XCTAssertThrowsError(try SkillAgentTools.handle(
            name: SkillAgentTools.activateSkillToolName,
            argumentsJSON: #"{"name": ""}"#,
            coordinator: coordinator)) { error in
            XCTAssertEqual(error as? SkillError, .invalidArguments)
        }
        XCTAssertThrowsError(try SkillAgentTools.handle(
            name: "run_script",
            argumentsJSON: #"{"name": "wired"}"#,
            coordinator: coordinator)) { error in
            XCTAssertEqual(error as? SkillError, .unknownTool("run_script"))
        }
        // 禁用的技能同样不能通过工具调用。
        try manager.setEnabled(false, for: "wired")
        XCTAssertThrowsError(try SkillAgentTools.handle(
            name: SkillAgentTools.activateSkillToolName,
            argumentsJSON: #"{"name": "wired"}"#,
            coordinator: coordinator)) { error in
            XCTAssertEqual(error as? SkillError, .skillDisabled("wired"))
        }
    }

    // MARK: - Static validation

    func testSkillNameAndPathValidation() {
        XCTAssertTrue(SkillManager.isValidSkillName("pdf-helper"))
        XCTAssertTrue(SkillManager.isValidSkillName("a_1.b"))
        XCTAssertFalse(SkillManager.isValidSkillName(""))
        XCTAssertFalse(SkillManager.isValidSkillName("bad name!"))
        XCTAssertFalse(SkillManager.isValidSkillName("-leading"))
        XCTAssertFalse(SkillManager.isValidSkillName("."))
        XCTAssertFalse(SkillManager.isValidSkillName(".."))
        XCTAssertFalse(SkillManager.isValidSkillName(String(repeating: "a", count: 65)))

        XCTAssertTrue(SkillManager.isSafePathComponent("ok_dir"))
        XCTAssertFalse(SkillManager.isSafePathComponent(".."))
        XCTAssertFalse(SkillManager.isSafePathComponent("a/b"))
        XCTAssertFalse(SkillManager.isSafePathComponent(""))
    }

    func testLocalizationTablesLoad() {
        XCTAssertNotEqual(LT("Skills", "error.skill_not_found", "x"), "error.skill_not_found")
        XCTAssertNotEqual(LT("Skills", "error.storage"), "error.storage")
    }
}
