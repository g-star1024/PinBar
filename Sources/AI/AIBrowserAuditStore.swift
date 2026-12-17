import Foundation

struct AIBrowserAuditEvent: Codable, Equatable {
    let id: UUID
    let date: Date
    let action: String
    let domain: String
    let detail: String
    let outcome: String
}

final class AIBrowserAuditStore {
    static let shared = AIBrowserAuditStore()
    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.pinbar.ai.browser-audit")
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    init(fileURL: URL? = nil) {
        let directory = SpaceContext.dataDirectory.appendingPathComponent("AI/audit", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = fileURL ?? directory.appendingPathComponent("browser-actions.json")
    }

    func record(action: AIBrowserActionRequest, domain: String, outcome: String) {
        let event = AIBrowserAuditEvent(id: UUID(), date: Date(), action: action.kind.rawValue,
                                        domain: domain,
                                        detail: AIBrowserActionPolicy.auditDetail(action, element: nil),
                                        outcome: outcome)
        queue.async {
            var events = (try? self.decoder.decode([AIBrowserAuditEvent].self,
                                                    from: Data(contentsOf: self.fileURL))) ?? []
            events.append(event)
            if events.count > 500 { events = Array(events.suffix(500)) }
            if let data = try? self.encoder.encode(events) {
                try? data.write(to: self.fileURL, options: .atomic)
            }
        }
    }

    func events() -> [AIBrowserAuditEvent] {
        queue.sync {
            guard let data = try? Data(contentsOf: fileURL),
                  let events = try? decoder.decode([AIBrowserAuditEvent].self, from: data) else { return [] }
            return events.sorted { $0.date > $1.date }
        }
    }

    func clear() {
        queue.sync { try? FileManager.default.removeItem(at: fileURL) }
    }
}
