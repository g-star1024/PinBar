import XCTest
@testable import PinBar

/// 内置技能存储与统一门面的单测。
///
/// BundledSkillStore 的资源根目录与状态目录都注入临时路径，
/// 可在不依赖 Bundle 打包的前提下验证扫描、默认启用、禁用持久化与激活拦截。
final class BundledSkillTests: XCTestCase {
    private var stateRoot: URL!
    private var resourceRoot: URL!
    private var userRoot: URL!

    override func setUpWithError() throws {
        stateRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("BundledState-\(UUID().uuidString)", isDirectory: true)
        resourceRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("BundledRes-\(UUID().uuidString)", isDirectory: true)
        userRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("BundledUser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for url in [stateRoot, resourceRoot, userRoot] {
            if let url { try? FileManager.default.removeItem(at: url) }
        }
        stateRoot = nil
        resourceRoot = nil
        userRoot = nil
    }

    // MARK: - 无资源时的优雅降级

    func testScanDegradesGracefullyWithoutResources() throws {
        let store = makeStore()
        XCTAssertTrue(try store.scan().isEmpty)
        XCTAssertTrue(store.invalidSkills.isEmpty)
        XCTAssertTrue(store.enabledSkills().isEmpty)
        XCTAssertNil(store.skill(withID: "anything"))
    }

    // MARK: - 扫描与默认启用

    func testScanMarksBundledSkillsEnabledByDefault() throws {
        try writeBundledSkill("pdf", body: "PDF instructions.")
        try writeBundledSkill("docx", body: "DOCX instructions.")
        let store = makeStore()

        let skills = try store.scan()
        XCTAssertEqual(skills.map(\.id), ["docx", "pdf"])
        XCTAssertTrue(skills.allSatisfy(\.isBundled))
        XCTAssertTrue(skills.allSatisfy(\.isEnabled))
        XCTAssertEqual(store.enabledSkills().count, 2)
        XCTAssertNotNil(store.skill(withID: "pdf"))
    }

    /// 缺少 SKILL.md 的目录进入 invalidSkills，不影响其余技能。
    func testInvalidDirectoryIsRecordedNotFatal() throws {
        try writeBundledSkill("pdf", body: "OK.")
        let bad = resourceRoot.appendingPathComponent("broken", isDirectory: true)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        let store = makeStore()

        let skills = try store.scan()
        XCTAssertEqual(skills.map(\.id), ["pdf"])
        XCTAssertEqual(store.invalidSkills["broken"], .missingSKILLMD)
    }

    // MARK: - 禁用持久化与激活拦截

    func testDisablePersistsAcrossInstancesAndBlocksActivate() throws {
        try writeBundledSkill("pdf", body: "Secret PDF body.")
        let store = makeStore()
        let skills = try store.scan()
        let pdf = try XCTUnwrap(skills.first { $0.id == "pdf" })
        XCTAssertTrue(pdf.isEnabled)

        // 激活正常返回正文。
        XCTAssertTrue(try store.activate("pdf").contains("Secret PDF body."))

        // 禁用后写入状态文件，再次激活被拒绝。
        try store.setEnabled(false, for: "pdf")
        XCTAssertFalse(store.skill(withID: "pdf")?.isEnabled ?? true)
        XCTAssertThrowsError(try store.activate("pdf")) { error in
            XCTAssertEqual(error as? SkillError, .skillDisabled("pdf"))
        }
        XCTAssertThrowsError(try store.readResource(id: "pdf", relativePath: "refs.md")) { error in
            XCTAssertEqual(error as? SkillError, .skillDisabled("pdf"))
        }

        // 新实例从同一状态目录读取，禁用状态被保留（默认启用被覆盖）。
        let reloaded = makeStore()
        let reloadedSkills = try reloaded.scan()
        XCTAssertEqual(reloadedSkills.first?.isEnabled, false)
        XCTAssertThrowsError(try reloaded.activate("pdf")) { error in
            XCTAssertEqual(error as? SkillError, .skillDisabled("pdf"))
        }

        // 重新启用后恢复可读。
        try reloaded.setEnabled(true, for: "pdf")
        XCTAssertTrue(try reloaded.activate("pdf").contains("Secret PDF body."))
    }

    func testSetEnabledUnknownIDThrowsNotFound() throws {
        let store = makeStore()
        _ = try store.scan()
        XCTAssertThrowsError(try store.setEnabled(false, for: "ghost")) { error in
            XCTAssertEqual(error as? SkillError, .skillNotFound("ghost"))
        }
    }

    func testActivateUnknownSkillThrowsNotFound() throws {
        try writeBundledSkill("pdf", body: "OK.")
        let store = makeStore()
        _ = try store.scan()
        XCTAssertThrowsError(try store.activate("missing")) { error in
            XCTAssertEqual(error as? SkillError, .skillNotFound("missing"))
        }
    }

    func testReadResourceRejectsPathTraversal() throws {
        try writeBundledSkill("pdf", body: "OK.", resources: ["guide.md": "Guide."])
        let store = makeStore()
        _ = try store.scan()
        XCTAssertEqual(try store.readResource(id: "pdf", relativePath: "guide.md"), "Guide.")
        XCTAssertThrowsError(try store.readResource(id: "pdf", relativePath: "../escape.md")) { error in
            XCTAssertEqual(error as? SkillError, .invalidResourcePath)
        }
    }

    /// 损坏的状态文件按“无覆盖”处理，扫描回落到默认启用而不崩溃。
    func testCorruptStateFallsBackToDefaults() throws {
        try writeBundledSkill("pdf", body: "OK.")
        try Data("not json".utf8).write(to: stateRoot.appendingPathComponent("skills.json"))
        let store = makeStore()
        let skills = try store.scan()
        XCTAssertEqual(skills.first?.isEnabled, true)
    }

    // MARK: - SkillCoordinator 路由

    func testCoordinatorScanMergesBundledFirstThenUser() throws {
        try writeBundledSkill("pdf", body: "Built-in.")
        try writeUserSkill("wired", body: "User skill.")
        let coordinator = makeCoordinator()

        let skills = try coordinator.scan()
        XCTAssertEqual(skills.map(\.id), ["pdf", "wired"])
        XCTAssertEqual(skills.first?.isBundled, true)
        XCTAssertEqual(skills.last?.isBundled, false)
        // invalid key 带来源前缀。
        XCTAssertTrue(coordinator.invalidSkills.isEmpty)
    }

    func testCoordinatorRoutesActivateBySource() throws {
        try writeBundledSkill("pdf", body: "Built-in body.")
        try writeUserSkill("wired", body: "User body.")
        let coordinator = makeCoordinator()
        _ = try coordinator.scan()

        XCTAssertTrue(try coordinator.activate("pdf").contains("Built-in body."))
        XCTAssertTrue(try coordinator.activate("wired").contains("User body."))
    }

    func testCoordinatorSetEnabledRoutesToBundledStore() throws {
        try writeBundledSkill("pdf", body: "Built-in body.")
        let coordinator = makeCoordinator()
        let skills = try coordinator.scan()
        let pdf = try XCTUnwrap(skills.first { $0.id == "pdf" })

        try coordinator.setEnabled(false, for: pdf)
        XCTAssertThrowsError(try coordinator.activate("pdf")) { error in
            XCTAssertEqual(error as? SkillError, .skillDisabled("pdf"))
        }
    }

    /// 内置技能 remove 为 no-op；用户技能 remove 真正删除。
    func testCoordinatorRemoveDistinguishesSource() throws {
        try writeBundledSkill("pdf", body: "Built-in.")
        try writeUserSkill("wired", body: "User.")
        let coordinator = makeCoordinator()
        let skills = try coordinator.scan()
        let bundled = try XCTUnwrap(skills.first { $0.isBundled })
        let user = try XCTUnwrap(skills.first { !$0.isBundled })

        try coordinator.remove(bundled)
        try coordinator.remove(user)

        let after = try coordinator.scan().map(\.id)
        XCTAssertEqual(after, ["pdf"])
    }

    func testCoordinatorEnabledSkillsMergesBothStores() throws {
        try writeBundledSkill("pdf", body: "Built-in.")
        try writeUserSkill("wired", body: "User.")
        let coordinator = makeCoordinator()
        _ = try coordinator.scan()
        XCTAssertEqual(coordinator.enabledSkills().map(\.id).sorted(), ["pdf", "wired"])
    }

    func testCoordinatorEnabledSkillsScansWithoutExplicitScan() throws {
        try writeBundledSkill("pdf", body: "Built-in.")
        try writeUserSkill("wired", body: "User.")
        let coordinator = makeCoordinator()

        XCTAssertEqual(coordinator.enabledSkills().map(\.id).sorted(), ["pdf", "wired"])
    }

    // MARK: - Helpers

    private func makeStore() -> BundledSkillStore {
        BundledSkillStore(stateRootURLOverride: stateRoot,
                          resourceRootURLOverride: resourceRoot)
    }

    private func makeCoordinator() -> SkillCoordinator {
        SkillCoordinator(
            userStore: SkillManager(rootURL: userRoot),
            bundledStore: makeStore())
    }

    @discardableResult
    private func writeBundledSkill(_ name: String,
                                   body: String,
                                   resources: [String: String] = [:]) throws -> URL {
        try writeSkill(named: name, body: body, resources: resources, in: resourceRoot)
    }

    @discardableResult
    private func writeUserSkill(_ name: String,
                                body: String,
                                resources: [String: String] = [:]) throws -> URL {
        try writeSkill(named: name, body: body, resources: resources, in: userRoot)
    }

    private func writeSkill(named name: String,
                            body: String,
                            resources: [String: String],
                            in base: URL) throws -> URL {
        let directory = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let markdown = """
        ---
        name: \(name)
        description: A test skill.
        ---

        \(body)
        """
        try markdown.data(using: .utf8)!.write(to: directory.appendingPathComponent("SKILL.md"))
        for (relative, content) in resources {
            let fileURL = directory.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try content.data(using: .utf8)!.write(to: fileURL)
        }
        return directory
    }
}
