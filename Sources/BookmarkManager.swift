import Foundation

extension Notification.Name {
    static let pinbarBookmarksChanged = Notification.Name("pinbar.bookmarksChanged")
}

struct Bookmark: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var url: String
    var isBuiltin: Bool
    /// 钉到菜单栏成为独立图标（对标 MenubarX 多站点多图标）
    var pinnedToMenuBar: Bool
    /// 用户选择的 64×64 PNG；为空时使用 favicon / 字母图标。
    var customIconData: Data?

    enum CodingKeys: String, CodingKey {
        case id, title, url, isBuiltin, pinnedToMenuBar, customIconData
    }

    init(id: UUID = UUID(), title: String, url: String,
         isBuiltin: Bool = false, pinnedToMenuBar: Bool = false,
         customIconData: Data? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.isBuiltin = isBuiltin
        self.pinnedToMenuBar = pinnedToMenuBar
        self.customIconData = customIconData
    }

    /// 兼容旧版数据（无 pinnedToMenuBar 字段）
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        url = try container.decode(String.self, forKey: .url)
        isBuiltin = try container.decodeIfPresent(Bool.self, forKey: .isBuiltin) ?? false
        pinnedToMenuBar = try container.decodeIfPresent(Bool.self, forKey: .pinnedToMenuBar) ?? false
        customIconData = try container.decodeIfPresent(Data.self, forKey: .customIconData)
    }
}

/// 书签管理：内置书签 + 用户自定义。
/// 内置书签在首次启动时种入，用户可增删。
final class BookmarkManager {
    static let shared = BookmarkManager()

    private let storageKey = "pinbar.bookmarks.v1"
    private let seededKey = "pinbar.bookmarks.seeded.v1"

    private(set) var bookmarks: [Bookmark] = []

    private init() {
        load()
        seedBuiltinsIfNeeded()
    }

    /// 内置书签（中英双语场景下的常用站点）
    private var builtins: [Bookmark] {
        [
            Bookmark(title: "GitHub", url: "https://github.com", isBuiltin: true),
            Bookmark(title: "ChatGPT", url: "https://chatgpt.com", isBuiltin: true),
            Bookmark(title: "Gemini", url: "https://gemini.google.com", isBuiltin: true),
            Bookmark(title: "YouTube", url: "https://youtube.com", isBuiltin: true),
            Bookmark(title: "X", url: "https://x.com", isBuiltin: true),
            Bookmark(title: "Hacker News", url: "https://news.ycombinator.com", isBuiltin: true),
            Bookmark(title: "哔哩哔哩", url: "https://www.bilibili.com", isBuiltin: true),
            Bookmark(title: "知乎", url: "https://www.zhihu.com", isBuiltin: true),
            Bookmark(title: "Notion", url: "https://notion.so", isBuiltin: true),
            Bookmark(title: "Figma", url: "https://figma.com", isBuiltin: true)
        ]
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([Bookmark].self, from: data) else {
            bookmarks = []
            return
        }
        bookmarks = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    private func seedBuiltinsIfNeeded() {
        let seeded = UserDefaults.standard.bool(forKey: seededKey)
        guard !seeded else { return }
        bookmarks = builtins
        save()
        UserDefaults.standard.set(true, forKey: seededKey)
    }

    /// 新增自定义站点：URL 去重，返回该书签（便于后续钉菜单栏）。广播变更。
    @discardableResult
    func add(title: String, url: String) -> Bookmark {
        guard !url.isEmpty else {
            return Bookmark(title: title, url: url)
        }
        if let existing = bookmarks.first(where: { $0.url == url }) { return existing }
        let bm = Bookmark(title: title.isEmpty ? url : title, url: url)
        bookmarks.append(bm)
        save()
        postChange()
        return bm
    }

    func remove(id: UUID) {
        let before = bookmarks.count
        bookmarks.removeAll { $0.id == id }
        guard bookmarks.count != before else { return }
        save()
        postChange()
    }

    func setCustomIconData(_ data: Data?, id: UUID) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[index].customIconData = data
        save()
        postChange()
    }

    func removeAll() {
        bookmarks.removeAll()
        save()
        UserDefaults.standard.set(true, forKey: seededKey)
        postChange()
    }

    /// 备份恢复：保留导入顺序，并确保恢复后的钉选状态能重建菜单栏图标。
    func replaceForBackup(_ newBookmarks: [Bookmark]) {
        bookmarks = newBookmarks
        save()
        UserDefaults.standard.set(true, forKey: seededKey)
        postChange()
    }

    func move(from: Int, to: Int) {
        guard bookmarks.indices.contains(from), to >= 0, to <= bookmarks.count - 1 else { return }
        let item = bookmarks.remove(at: from)
        bookmarks.insert(item, at: to)
        save()
        postChange()
    }

    private func postChange() {
        NotificationCenter.default.post(name: .pinbarBookmarksChanged, object: nil)
    }

    // MARK: - 菜单栏多图标（Batch B）

    var pinnedBookmarks: [Bookmark] {
        bookmarks.filter { $0.pinnedToMenuBar }
    }

    func bookmark(id: UUID) -> Bookmark? {
        bookmarks.first { $0.id == id }
    }

    /// 钉上/摘下菜单栏图标，并广播变更
    func setPinned(id: UUID, _ pinned: Bool) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }),
              bookmarks[index].pinnedToMenuBar != pinned else { return }
        bookmarks[index].pinnedToMenuBar = pinned
        save()
        NotificationCenter.default.post(name: .pinbarBookmarksChanged, object: nil)
    }
}
