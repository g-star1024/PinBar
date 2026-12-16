import Foundation

/// 一个可恢复的本地工作区快照。
/// 只保存 URL/标题和配置值，不保存 Cookie、网站存储或任何 secret。
struct PinBarWorkspace: Codable, Identifiable {
    var id: UUID
    var name: String
    var createdAt: Date
    var updatedAt: Date
    var tabs: [TabInfo]
    var activeTabIndex: Int
    var panelWidth: Double
    var panelHeight: Double
    var siteOverrides: [String: SiteOverride]
    var moduleToggles: [String: Bool]

    init(id: UUID = UUID(),
         name: String,
         createdAt: Date = Date(),
         updatedAt: Date = Date(),
         tabs: [TabInfo],
         activeTabIndex: Int,
         panelWidth: Double,
         panelHeight: Double,
         siteOverrides: [String: SiteOverride] = [:],
         moduleToggles: [String: Bool] = [:]) throws {
        let normalized = Self.normalizedName(name)
        guard !normalized.isEmpty else { throw WorkspaceError.invalidName }
        guard !tabs.isEmpty else { throw WorkspaceError.emptyTabs }
        guard tabs.indices.contains(activeTabIndex) else { throw WorkspaceError.invalidActiveTab }
        self.id = id
        self.name = normalized
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.tabs = tabs
        self.activeTabIndex = activeTabIndex
        self.panelWidth = panelWidth
        self.panelHeight = panelHeight
        self.siteOverrides = siteOverrides
        self.moduleToggles = moduleToggles
    }

    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 无效 URL 不会被静默修正或执行；调用方在恢复报告中逐项展示。
    func validatedTabs() -> (valid: [TabInfo], invalid: [String]) {
        var valid: [TabInfo] = []
        var invalid: [String] = []
        for tab in tabs {
            if tab.url.isEmpty {
                var home = tab
                home.title = home.title.isEmpty ? NSLocalizedString("Home", comment: "") : home.title
                valid.append(home)
                continue
            }
            if let url = URL(string: tab.url),
               let scheme = url.scheme?.lowercased(),
               ["http", "https", "about", "pinbar"].contains(scheme),
               (scheme != "http" && scheme != "https") || url.host != nil {
                valid.append(tab)
            } else {
                invalid.append(tab.url)
            }
        }
        return (valid, invalid)
    }
}

enum WorkspaceError: Error, Equatable, LocalizedError {
    case invalidName
    case emptyTabs
    case invalidActiveTab
    case notFound
    case noValidURLs
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidName: return "Workspace name cannot be empty."
        case .emptyTabs: return "A workspace needs at least one tab."
        case .invalidActiveTab: return "The active tab is outside the tab list."
        case .notFound: return "Workspace not found."
        case .noValidURLs: return "No valid tabs remain in this workspace."
        case .encodingFailed: return "The workspace could not be encoded."
        }
    }
}

final class WorkspaceStore {
    static let shared = WorkspaceStore()

    private let fileManager: FileManager
    private let directoryURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let lock = NSLock()
    private(set) var workspaces: [PinBarWorkspace] = []

    init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directoryURL = directoryURL ?? SpaceContext.dataDirectory
            .appendingPathComponent("Workspaces", isDirectory: true)
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        try? fileManager.createDirectory(at: self.directoryURL,
                                         withIntermediateDirectories: true,
                                         attributes: [.posixPermissions: 0o700])
        load()
    }

    private var indexURL: URL {
        directoryURL.appendingPathComponent("workspaces.json")
    }

    func reload() {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
    }

    private func load() {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
    }

    private func loadLocked() {
        guard let data = try? Data(contentsOf: indexURL),
              let values = try? decoder.decode([PinBarWorkspace].self, from: data) else {
            workspaces = []
            return
        }
        workspaces = values.sorted { $0.updatedAt > $1.updatedAt }
    }

    func create(name: String,
                tabs: [TabInfo],
                activeTabIndex: Int,
                panelWidth: Double,
                panelHeight: Double,
                siteOverrides: [String: SiteOverride] = SiteOverrides.all,
                moduleToggles: [String: Bool] = [:]) throws -> PinBarWorkspace {
        let workspace = try PinBarWorkspace(
            name: name, tabs: tabs, activeTabIndex: activeTabIndex,
            panelWidth: panelWidth, panelHeight: panelHeight,
            siteOverrides: siteOverrides, moduleToggles: moduleToggles)
        try insertOrUpdate(workspace)
        return workspace
    }

    func update(_ workspace: PinBarWorkspace) throws {
        guard workspaces.contains(where: { $0.id == workspace.id }) else {
            throw WorkspaceError.notFound
        }
        var updated = workspace
        updated.name = PinBarWorkspace.normalizedName(workspace.name)
        updated.updatedAt = Date()
        guard !updated.name.isEmpty else { throw WorkspaceError.invalidName }
        try insertOrUpdate(updated)
    }

    func rename(id: UUID, to name: String) throws {
        guard var value = workspace(id: id) else { throw WorkspaceError.notFound }
        value.name = name
        try update(value)
    }

    func delete(id: UUID) throws {
        lock.lock()
        var next = workspaces
        guard next.contains(where: { $0.id == id }) else {
            lock.unlock(); throw WorkspaceError.notFound
        }
        next.removeAll { $0.id == id }
        do { try persist(next) } catch { lock.unlock(); throw error }
        workspaces = next
        lock.unlock()
    }

    func workspace(id: UUID) -> PinBarWorkspace? {
        lock.lock(); defer { lock.unlock() }
        return workspaces.first { $0.id == id }
    }

    private func insertOrUpdate(_ workspace: PinBarWorkspace) throws {
        lock.lock(); defer { lock.unlock() }
        var next = workspaces
        if let index = next.firstIndex(where: { $0.id == workspace.id }) {
            next[index] = workspace
        } else {
            next.append(workspace)
        }
        try persist(next)
        workspaces = next.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func persist(_ values: [PinBarWorkspace]) throws {
        try fileManager.createDirectory(at: directoryURL,
                                        withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let data = try encoder.encode(values)
        try SpaceAtomicFileWriter.write(data, to: indexURL, fileManager: fileManager)
    }
}

struct WorkspaceRestoreReport {
    let workspaceName: String
    let restoredTabCount: Int
    let invalidURLs: [String]
    let missingResources: [String]
}
