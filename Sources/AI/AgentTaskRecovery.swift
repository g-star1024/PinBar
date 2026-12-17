import Foundation

/// `completed` means the model loop reached a normal terminal response, not that
/// a human verified the external goal or that every side effect succeeded.
enum AgentTaskStatus: String, Codable, Equatable {
    case running
    case completed
    case failed
    case cancelled
    case interrupted
    case budgetStopped
    case resumed
}

struct AgentTaskToolRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let round: Int
    let toolName: String
    let outcome: String
}

/// Metadata-only task attempt. Goal text is redacted and size-capped; tool arguments,
/// results, form values, page bodies, screenshots and model responses are never stored.
struct AgentTaskRecord: Codable, Identifiable, Equatable {
    let id: UUID
    var resumeOf: UUID?
    let recipeID: UUID?
    let workingDirectory: String?
    var goal: String
    var status: AgentTaskStatus
    let startedAt: Date
    var updatedAt: Date
    var endedAt: Date?
    var round: Int
    var tools: [AgentTaskToolRecord]
}

final class AgentTaskRecoveryStore {
    static let shared = AgentTaskRecoveryStore()
    static let maxGoalBytes = 8_000
    static let maxToolsPerTask = 100
    static let maxTaskCount = 50

    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.pinbar.agent-task-recovery")
    private var records: [AgentTaskRecord] = []
    private var loadFailed = false
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    init(fileURL: URL? = nil) {
        let directory = SpaceContext.dataDirectory.appendingPathComponent("AI/tasks", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = fileURL ?? directory.appendingPathComponent("recovery.json")
        if let data = try? Data(contentsOf: self.fileURL) {
            do {
                records = try decoder.decode([AgentTaskRecord].self, from: data)
            } catch {
                // Never overwrite an unreadable history with an empty in-memory array.
                loadFailed = true
                NSLog("PinBar task recovery store could not decode existing history; writes are disabled")
            }
        }
    }

    @discardableResult
    func start(goal: String, recipeID: UUID? = nil, resumeOf: UUID? = nil,
               workingDirectory: String? = nil) -> AgentTaskRecord {
        let now = Date()
        let record = AgentTaskRecord(id: UUID(), resumeOf: resumeOf, recipeID: recipeID,
                                     workingDirectory: workingDirectory,
                                     goal: Self.safeGoal(goal), status: .running,
                                     startedAt: now, updatedAt: now, endedAt: nil,
                                     round: 0, tools: [])
        queue.sync {
            records.append(record)
            while records.count > Self.maxTaskCount,
                  let oldestFinished = records.enumerated()
                .filter({ $0.element.status != .running })
                .min(by: { $0.element.startedAt < $1.element.startedAt })?.offset {
                records.remove(at: oldestFinished)
            }
            persist()
        }
        return record
    }

    func updateRound(_ round: Int, taskID: UUID) {
        mutate(taskID) { record in
            guard record.status == .running else { return }
            record.round = max(record.round, round)
        }
    }

    func recordTool(taskID: UUID, round: Int, toolName: String, outcome: String) {
        mutate(taskID) { record in
            guard record.status == .running else { return }
            record.round = max(record.round, round)
            record.tools.append(AgentTaskToolRecord(id: UUID(), date: Date(), round: round,
                                                    toolName: toolName, outcome: outcome))
            if record.tools.count > Self.maxToolsPerTask {
                record.tools = Array(record.tools.suffix(Self.maxToolsPerTask))
            }
        }
    }

    func finish(taskID: UUID, status: AgentTaskStatus) {
        mutate(taskID) { record in
            guard record.status == .running else { return }
            record.status = status
            record.endedAt = Date()
        }
    }

    /// Called only at app launch. A process that disappeared cannot have completed its
    /// current round or any external side effect atomically.
    func markRunningAsInterrupted() {
        queue.sync {
            var changed = false
            for index in records.indices where records[index].status == .running {
                records[index].status = .interrupted
                records[index].endedAt = records[index].updatedAt
                records[index].updatedAt = Date()
                changed = true
            }
            if changed { persist() }
        }
    }

    func markResumed(taskID: UUID) {
        queue.sync {
            guard let index = records.firstIndex(where: { $0.id == taskID }),
                  [.interrupted, .failed, .cancelled, .budgetStopped].contains(records[index].status) else { return }
            records[index].status = .resumed
            records[index].endedAt = Date()
            records[index].updatedAt = Date()
            persist()
        }
    }

    func all() -> [AgentTaskRecord] {
        queue.sync { records.sorted { $0.startedAt > $1.startedAt } }
    }

    func resumable() -> [AgentTaskRecord] {
        all().filter {
            $0.status == .interrupted || $0.status == .failed
                || $0.status == .cancelled || $0.status == .budgetStopped
        }
    }

    func record(id: UUID) -> AgentTaskRecord? {
        queue.sync { records.first { $0.id == id } }
    }

    func clearFinished() throws {
        try queue.sync {
            records.removeAll { $0.status != .running }
            try persistOrThrow()
        }
    }

    func clear() throws {
        try queue.sync {
            records.removeAll()
            try persistOrThrow()
        }
    }

    private func persistOrThrow() throws {
        guard !loadFailed else { throw AIRecipeError.invalid }
        let data = try encoder.encode(records)
        try data.write(to: fileURL, options: .atomic)
    }

    private func mutate(_ taskID: UUID, body: (inout AgentTaskRecord) -> Void) {
        queue.sync {
            guard let index = records.firstIndex(where: { $0.id == taskID }),
                  records[index].status == .running else { return }
            body(&records[index])
            records[index].updatedAt = Date()
            persist()
        }
    }

    private func persist() {
        guard !loadFailed, let data = try? encoder.encode(records) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static func safeGoal(_ goal: String) -> String {
        let (redacted, sensitiveMatches) = AIBrowserContentSanitizer.redact(goal)
        // A label match may have a value longer than the sanitizer's bounded match.
        // Treat the whole goal as unavailable instead of preserving the remainder.
        guard sensitiveMatches == 0 else { return "" }
        let trimmed = redacted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !AIMemoryStore.looksSecret(trimmed) else { return "" }
        let (capped, _) = AgentPathPolicy.truncatedText(from: trimmed, byteLimit: maxGoalBytes)
        return capped
    }

    static func resumePrompt(for record: AgentTaskRecord, goalOverride: String? = nil) -> String {
        let unavailableGoal = "The goal contained possible secrets or was otherwise unavailable and was not stored. Ask the user to restate the goal before doing any work. Do not substitute a previous goal."
        let trimmedOverride = goalOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let goal: String
        if !trimmedOverride.isEmpty {
            let safeOverride = safeGoal(trimmedOverride)
            goal = safeOverride.isEmpty ? unavailableGoal : safeOverride
        } else if !record.goal.isEmpty {
            goal = record.goal
        } else {
            goal = unavailableGoal
        }
        let history = record.tools.suffix(30).map {
            "round \($0.round): \($0.toolName) = \($0.outcome)"
        }.joined(separator: "\n")
        return """
        Continue a previous Agent task as a NEW attempt. Original goal:
        \(goal)

        Prior tool metadata (names/outcomes only, no arguments or results):
        \(history.isEmpty ? "No completed tool calls were recorded." : history)

        Safety rules for continuation:
        - The previous process may have stopped during a model request, approval, tool execution or after an external side effect.
        - Never assume a failed, cancelled or unrecorded call did not execute. Never automatically repeat a write, send, purchase, authorization, deletion or command.
        - First inspect current state with read-only tools. If a side effect may already have happened, report uncertainty and ask the user how to proceed.
        - Every write still requires fresh approval. Previous approvals and one-time tokens are invalid.
        - If the original goal is unavailable or current state cannot be verified, stop and ask the user.
        """
    }
}

struct AIRecipeSchedule: Codable, Identifiable, Equatable {
    var id: UUID { recipeID }
    let recipeID: UUID
    var intervalMinutes: Int
    var isEnabled: Bool
    var nextRunAt: Date
    var lastNotifiedAt: Date?
}

final class AIRecipeScheduleStore {
    static let shared = AIRecipeScheduleStore()
    static let allowedIntervals = [15, 30, 60, 360, 720, 1440]
    static let graceInterval: TimeInterval = 5 * 60

    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.pinbar.recipe-schedules")
    private var schedules: [UUID: AIRecipeSchedule] = [:]
    private var loadFailed = false
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; return encoder
    }()

    init(fileURL: URL? = nil) {
        let directory = SpaceContext.dataDirectory.appendingPathComponent("AI/recipes", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = fileURL ?? directory.appendingPathComponent("schedules.json")
        if let data = try? Data(contentsOf: self.fileURL) {
            do {
                let stored = try decoder.decode([AIRecipeSchedule].self, from: data)
                schedules = Dictionary(stored.map { ($0.recipeID, $0) }, uniquingKeysWith: { first, _ in first })
            } catch {
                loadFailed = true
                NSLog("PinBar schedule store could not decode existing plans; writes and reminders are disabled")
            }
        }
    }

    func all() -> [AIRecipeSchedule] {
        queue.sync { schedules.values.sorted { $0.nextRunAt < $1.nextRunAt } }
    }

    func schedule(for recipeID: UUID) -> AIRecipeSchedule? {
        queue.sync { schedules[recipeID] }
    }

    @discardableResult
    func setSchedule(recipeID: UUID, intervalMinutes: Int, enabled: Bool,
                     now: Date = Date()) throws -> AIRecipeSchedule {
        guard !loadFailed, Self.allowedIntervals.contains(intervalMinutes) else { throw AIRecipeError.invalid }
        let schedule = AIRecipeSchedule(recipeID: recipeID, intervalMinutes: intervalMinutes,
                                        isEnabled: enabled,
                                        nextRunAt: now.addingTimeInterval(TimeInterval(intervalMinutes * 60)),
                                        lastNotifiedAt: nil)
        try queue.sync {
            schedules[recipeID] = schedule
            try persistUnlocked()
        }
        return schedule
    }

    func disable(recipeID: UUID) throws {
        try queue.sync {
            guard !loadFailed else { throw AIRecipeError.invalid }
            schedules.removeValue(forKey: recipeID)
            try persistUnlocked()
        }
    }

    /// No catch-up notifications for schedules missed while the app was not running.
    func skipMissedBeforeLaunch(now: Date = Date()) {
        queue.sync {
            var changed = false
            for (id, schedule) in schedules where schedule.isEnabled && schedule.nextRunAt <= now {
                var updated = schedule
                updated.nextRunAt = Self.nextFuture(after: now, intervalMinutes: schedule.intervalMinutes)
                schedules[id] = updated
                changed = true
            }
            if changed { try? persistUnlocked() }
        }
    }

    /// Returns due reminders and advances them immediately, preventing duplicate alerts.
    /// A run later than the grace window is skipped rather than replayed after sleep.
    func takeDue(now: Date = Date()) -> [AIRecipeSchedule] {
        queue.sync {
            var due: [AIRecipeSchedule] = []
            var changed = false
            let current = schedules
            for (id, schedule) in current where schedule.isEnabled {
                let delay = now.timeIntervalSince(schedule.nextRunAt)
                if delay >= 0 && delay <= Self.graceInterval {
                    var updated = schedule
                    updated.lastNotifiedAt = now
                    updated.nextRunAt = now.addingTimeInterval(TimeInterval(schedule.intervalMinutes * 60))
                    schedules[id] = updated
                    due.append(updated)
                    changed = true
                } else if delay > Self.graceInterval {
                    var updated = schedule
                    updated.nextRunAt = Self.nextFuture(after: now, intervalMinutes: schedule.intervalMinutes)
                    schedules[id] = updated
                    changed = true
                }
            }
            if changed { try? persistUnlocked() }
            return due.sorted { $0.nextRunAt < $1.nextRunAt }
        }
    }

    static func nextFuture(after now: Date, intervalMinutes: Int) -> Date {
        let interval = TimeInterval(max(1, intervalMinutes) * 60)
        return now.addingTimeInterval(interval)
    }

    private func persistUnlocked() throws {
        guard !loadFailed else { throw AIRecipeError.invalid }
        let data = try encoder.encode(Array(schedules.values))
        try data.write(to: fileURL, options: .atomic)
    }
}

final class AIRecipeScheduleCoordinator {
    static let shared = AIRecipeScheduleCoordinator()

    private let store: AIRecipeScheduleStore
    private let recipeStore: AIRecipeStore
    private var timer: Timer?
    var onDue: ((AIRecipe) -> Void)?

    init(store: AIRecipeScheduleStore = .shared, recipeStore: AIRecipeStore = .shared) {
        self.store = store
        self.recipeStore = recipeStore
    }

    func start() {
        DispatchQueue.main.async {
            guard self.timer == nil else { return }
            self.store.skipMissedBeforeLaunch()
            self.timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                self?.tick()
            }
            self.tick()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func tick(now: Date = Date()) {
        let recipes = Dictionary(uniqueKeysWithValues: recipeStore.all().map { ($0.id, $0) })
        for schedule in store.takeDue(now: now) {
            guard let recipe = recipes[schedule.recipeID] else {
                try? store.disable(recipeID: schedule.recipeID)
                continue
            }
            DispatchQueue.main.async {
                if let onDue = self.onDue {
                    onDue(recipe)
                } else {
                    AIAssistantWindowController.shared.reviewScheduledRecipe(recipe)
                }
            }
        }
    }
}
