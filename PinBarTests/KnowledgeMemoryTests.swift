import XCTest
@testable import PinBar

final class KnowledgeMemoryTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDownWithError() throws {
        for url in directories { try? FileManager.default.removeItem(at: url) }
        directories.removeAll()
    }

    func testChineseSearchSourceFilterDeleteAndPersistence() throws {
        let store = makeIndex()
        let now = Date()
        let bookmark = KnowledgeItem(id: UUID(), source: .bookmark, title: "macOS 自动化指南",
                                     url: URL(string: "https://example.com/automation"),
                                     excerpt: "介绍菜单栏、脚本和浏览器自动化",
                                     createdAt: now, updatedAt: now)
        let download = KnowledgeItem(id: UUID(), source: .download, title: "季度报告.xlsx",
                                     url: nil, excerpt: "销售数据", createdAt: now, updatedAt: now)
        store.upsert(bookmark)
        store.upsert(download)

        let chinese = store.search(query: "浏览器自动化")
        XCTAssertEqual(chinese.first?.item.id, bookmark.id)
        XCTAssertTrue(chinese.first?.snippet.contains("自动化") == true)
        XCTAssertEqual(store.search(query: "季度报告", sources: [.bookmark]).count, 0)
        XCTAssertEqual(store.search(query: "季度报告", sources: [.download]).count, 1)

        let reloaded = KnowledgeIndexStore(directory: store.directory)
        XCTAssertEqual(reloaded.search(query: "自动化").count, 1)
        reloaded.remove(id: bookmark.id)
        XCTAssertEqual(reloaded.search(query: "自动化").count, 0)
        reloaded.clear(source: .download)
        XCTAssertTrue(reloaded.all().isEmpty)
    }

    func testExplicitSavedPageUpdatesOneItemAndRedactsSecrets() throws {
        let store = makeIndex()
        let url = try XCTUnwrap(URL(string: "https://example.com/article?token=secret-query#section"))
        let first = store.savePage(title: "Private article", url: url,
                                   text: "Public paragraph\npassword=do-not-index-this")
        let second = store.savePage(title: "Private article", url: url,
                                    text: "Updated public paragraph")
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(store.all().filter { $0.source == .savedPage }.count, 1)
        XCTAssertNil(second.url?.query)
        XCTAssertNil(second.url?.fragment)
        XCTAssertFalse(second.excerpt.contains("secret-query"))
        XCTAssertFalse(second.excerpt.contains("do-not-index-this"))
        XCTAssertTrue(second.excerpt.contains("Updated public paragraph"))
    }

    func testTimeFilterAndNoResultsDoNotInventData() {
        let store = makeIndex()
        let old = Date(timeIntervalSince1970: 1_000_000)
        let item = KnowledgeItem(id: UUID(), source: .visit, title: "Old article",
                                 url: URL(string: "https://example.com"), excerpt: "Swift testing",
                                 createdAt: old, updatedAt: old)
        store.upsert(item)
        XCTAssertEqual(store.search(query: "Swift", from: Date()).count, 0)
        let prompt = store.promptBlock(results: [])
        XCTAssertTrue(prompt.contains("no matching") || prompt.contains("没有找到"))
    }

    func testMemoryCRUDAndSecretRejection() throws {
        let store = makeMemory()
        let memory = try store.add(content: "Reports in Chinese, conclusion first")
        XCTAssertEqual(store.all().count, 1)
        try store.update(id: memory.id, content: "Always cite sources")
        XCTAssertTrue(store.promptBlock().contains("cite sources"))

        XCTAssertThrowsError(try store.add(content: "password=do-not-save"))
        XCTAssertThrowsError(try store.add(content: "sk-abcdefghijklmnopqrstuvwxyz123456"))
        XCTAssertThrowsError(try store.add(content: "   "))
        XCTAssertEqual(store.all().count, 1)

        try store.delete(id: memory.id)
        XCTAssertTrue(store.all().isEmpty)
    }

    func testMCPRiskDefaultsToApprovalForUnknownAndWrites() {
        XCTAssertFalse(MCPToolRiskPolicy.requiresApproval(name: "github_search_repositories",
                                                          description: "Search repositories"))
        XCTAssertTrue(MCPToolRiskPolicy.requiresApproval(name: "fs_read_file",
                                                         description: "Write and delete files"))
        XCTAssertTrue(MCPToolRiskPolicy.requiresApproval(name: "unknown_connector",
                                                         description: "Perform operations"))
        XCTAssertTrue(MCPToolRiskPolicy.requiresApproval(name: "slack_send_message",
                                                         description: "Send a message"))
    }

    func testKnowledgeIntentRequiresExplicitRecall() {
        XCTAssertFalse(KnowledgeContextIntent.needsKnowledge("Write a Swift quicksort"))
        XCTAssertTrue(KnowledgeContextIntent.needsKnowledge("Find my bookmarks about Swift"))
        XCTAssertTrue(KnowledgeContextIntent.needsKnowledge("我以前看过一篇关于自动化的文章"))
    }

    private func makeIndex() -> KnowledgeIndexStore {
        let url = uniqueDirectory()
        return KnowledgeIndexStore(directory: url)
    }

    private func makeMemory() -> AIMemoryStore {
        let url = uniqueDirectory().appendingPathComponent("memory.json")
        return AIMemoryStore(fileURL: url)
    }

    private func uniqueDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("knowledge-\(UUID())")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }
}
