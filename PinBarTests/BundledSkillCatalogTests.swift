import XCTest
@testable import PinBar

final class BundledSkillCatalogTests: XCTestCase {
    func testApplicationBundleContainsAtLeast50ValidSkills() throws {
        let store = BundledSkillStore(stateRootURLOverride: temporaryState())
        let skills = try store.scan()
        XCTAssertGreaterThanOrEqual(skills.count, 50,
                                    "Invalid bundled skills: \(store.invalidSkills)")
        XCTAssertTrue(store.invalidSkills.isEmpty, "\(store.invalidSkills)")
        XCTAssertEqual(Set(skills.map(\.name)).count, skills.count)
        XCTAssertTrue(skills.allSatisfy(\.isBundled))
        XCTAssertTrue(skills.allSatisfy { !$0.description.isEmpty })
        let expected = ["page-summary", "multitab-research", "table-extraction",
                        "history-recall", "saved-page-qa", "bookmark-organizer",
                        "code-review", "fishing-page-check"]
        for name in expected {
            XCTAssertNotNil(store.skill(withID: name), "Missing \(name)")
        }
    }

    func testSkillIndexIsBoundedAndIncludesRelevantWorkflow() throws {
        let store = BundledSkillStore(stateRootURLOverride: temporaryState())
        _ = try store.scan()
        let prompt = SkillAgentTools.systemPromptExtension(
            coordinator: SkillCoordinator.shared)
        // Shared coordinator may use the production bundle; it must never inject
        // all complete skill bodies. Index entries are short XML descriptions.
        XCTAssertTrue(prompt.contains("<available_skills>"))
        XCTAssertFalse(prompt.contains("---\nname: page-summary\n---"))
        XCTAssertLessThan(prompt.utf8.count, 24_000)
    }

    private func temporaryState() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("catalog-state-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
