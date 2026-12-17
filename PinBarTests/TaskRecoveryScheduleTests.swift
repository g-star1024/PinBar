import XCTest
@testable import PinBar

final class TaskRecoveryScheduleTests: XCTestCase {
    private var temporaryURLs: [URL] = []

    override func tearDownWithError() throws {
        for url in temporaryURLs { try? FileManager.default.removeItem(at: url) }
        temporaryURLs.removeAll()
    }

    func testRecoveryRoundTripMarksInterruptedAndNeverStoresSecretGoal() throws {
        let store = makeRecoveryStore()
        let task = store.start(goal: "Summarize the public bookmarks")
        store.updateRound(2, taskID: task.id)
        store.recordTool(taskID: task.id, round: 2, toolName: "browser_read_page", outcome: "success")
        store.finish(taskID: task.id, status: .cancelled)

        let reloaded = AgentTaskRecoveryStore(fileURL: storeFileURL)
        XCTAssertEqual(reloaded.record(id: task.id)?.status, .cancelled)
        XCTAssertEqual(reloaded.record(id: task.id)?.round, 2)
        XCTAssertEqual(reloaded.record(id: task.id)?.tools.first?.toolName, "browser_read_page")
        XCTAssertEqual(reloaded.resumable().count, 1)

        let running = reloaded.start(goal: "Still running")
        reloaded.markRunningAsInterrupted()
        XCTAssertEqual(reloaded.record(id: running.id)?.status, .interrupted)
        XCTAssertEqual(reloaded.resumable().count, 2)

        let secret = reloaded.start(goal: "password=do-not-store-this")
        XCTAssertEqual(secret.goal, "")
        let prompt = AgentTaskRecoveryStore.resumePrompt(for: secret)
        XCTAssertTrue(prompt.contains("restate the goal"))
        XCTAssertFalse(prompt.contains("do-not-store-this"))
    }

    func testUnsafeGoalOverridesAndBareTokensNeverFallBackToOldGoal() throws {
        let store = makeRecoveryStore()
        let original = store.start(goal: "ORIGINAL_PUBLIC_GOAL_MUST_NOT_BE_SUBSTITUTED")
        let longValue = String(repeating: "z", count: 300)
        let unsafeOverride = "access_token=" + longValue
        let prompt = AgentTaskRecoveryStore.resumePrompt(for: original, goalOverride: unsafeOverride)
        XCTAssertFalse(prompt.contains("ORIGINAL_PUBLIC_GOAL_MUST_NOT_BE_SUBSTITUTED"))
        XCTAssertFalse(prompt.contains(longValue))
        XCTAssertTrue(prompt.contains("Do not substitute a previous goal"))

        let tokens = ["ghp_" + String(repeating: "a", count: 40),
                      "pwd=" + longValue,
                      "AKIA1234567890ABCDEF"]
        for token in tokens {
            let task = store.start(goal: token)
            XCTAssertEqual(task.goal, "")
        }
        let disk = try String(contentsOf: storeFileURL, encoding: .utf8)
        XCTAssertFalse(disk.contains(longValue))
        XCTAssertFalse(disk.contains("ghp_"))
        XCTAssertFalse(disk.contains("AKIA1234567890ABCDEF"))
    }

    func testRecoveryPersistsWorkingDirectoryForLegacyCompatibleDecode() throws {
        let store = makeRecoveryStore()
        let directory = URL(fileURLWithPath: "/tmp/pinbar-original-workspace")
        let task = store.start(goal: "Public task", workingDirectory: directory.path)
        let reloaded = AgentTaskRecoveryStore(fileURL: storeFileURL)
        XCTAssertEqual(reloaded.record(id: task.id)?.workingDirectory, directory.path)
        XCTAssertTrue(AIAssistantWindowController.sameWorkingDirectory(
            URL(fileURLWithPath: "/tmp/pinbar-original-workspace"),
            URL(fileURLWithPath: "/private/tmp/pinbar-original-workspace")))
    }

    func testRecoveryPromptRequiresStateInspectionAndNoAutomaticWriteReplay() {
        let store = makeRecoveryStore()
        var task = store.start(goal: "Prepare the report")
        store.recordTool(taskID: task.id, round: 1, toolName: "write_file", outcome: "success")
        task = store.record(id: task.id)!
        let prompt = AgentTaskRecoveryStore.resumePrompt(for: task)
        XCTAssertTrue(prompt.contains("NEW attempt"))
        XCTAssertTrue(prompt.contains("Never automatically repeat a write"))
        XCTAssertTrue(prompt.contains("fresh approval"))
        XCTAssertTrue(prompt.contains("inspect current state with read-only tools"))
        XCTAssertTrue(prompt.contains("write_file = success"))
        XCTAssertFalse(prompt.contains("argumentsJSON"))
    }

    func testResumedTaskLinksAttemptsAndDoesNotResumeCompletedTask() throws {
        let store = makeRecoveryStore()
        let original = store.start(goal: "Read table")
        store.finish(taskID: original.id, status: .interrupted)
        store.markResumed(taskID: original.id)
        store.markResumed(taskID: original.id)
        XCTAssertEqual(store.record(id: original.id)?.status, .resumed)
        XCTAssertTrue(store.resumable().isEmpty)

        let next = store.start(goal: "Read table", resumeOf: original.id)
        XCTAssertEqual(next.resumeOf, original.id)

        let completed = store.start(goal: "Done")
        store.finish(taskID: completed.id, status: .completed)
        store.markResumed(taskID: completed.id)
        XCTAssertEqual(store.record(id: completed.id)?.status, .completed)
    }

    func testCorruptHistoryIsNotOverwritten() throws {
        let original = Data("{not-valid-json".utf8)
        try original.write(to: storeFileURL)
        let store = AgentTaskRecoveryStore(fileURL: storeFileURL)
        let task = store.start(goal: "Will not persist over corrupt data")
        store.finish(taskID: task.id, status: .completed)
        XCTAssertThrowsError(try store.clearFinished())
        XCTAssertEqual(try Data(contentsOf: storeFileURL), original)
    }

    func testCountLimitNeverEvictsRunningTasks() throws {
        let store = makeRecoveryStore()
        let running = store.start(goal: "Must remain")
        for index in 0..<AgentTaskRecoveryStore.maxTaskCount {
            let task = store.start(goal: "Finished \(index)")
            store.finish(taskID: task.id, status: .completed)
        }
        XCTAssertNotNil(store.record(id: running.id))
        XCTAssertEqual(store.all().count, AgentTaskRecoveryStore.maxTaskCount)
    }

    func testClearFinishedPreservesRunningTask() throws {
        let store = makeRecoveryStore()
        let running = store.start(goal: "Still running")
        let finished = store.start(goal: "Finished")
        store.finish(taskID: finished.id, status: .completed)
        try store.clearFinished()
        XCTAssertNotNil(store.record(id: running.id))
        XCTAssertNil(store.record(id: finished.id))
        XCTAssertTrue(store.resumable().isEmpty)
        try store.clear()
        XCTAssertNil(store.record(id: running.id))
    }

    func testRecoveryCannotMutateAfterTerminalState() throws {
        let store = makeRecoveryStore()
        let task = store.start(goal: "Finished")
        store.finish(taskID: task.id, status: .completed)
        store.updateRound(9, taskID: task.id)
        store.recordTool(taskID: task.id, round: 9, toolName: "write_file", outcome: "success")
        XCTAssertEqual(store.record(id: task.id)?.round, 0)
        XCTAssertTrue(store.record(id: task.id)?.tools.isEmpty == true)
        store.finish(taskID: task.id, status: .failed)
        XCTAssertEqual(store.record(id: task.id)?.status, .completed)
    }

    func testRecoveryStoreCapsToolsAndPersistsWithoutOutputBodies() throws {
        let store = makeRecoveryStore()
        let task = store.start(goal: "Public task")
        for index in 0..<(AgentTaskRecoveryStore.maxToolsPerTask + 10) {
            store.recordTool(taskID: task.id, round: index, toolName: "read_file", outcome: "success")
        }
        let updated = try XCTUnwrap(store.record(id: task.id))
        XCTAssertEqual(updated.tools.count, AgentTaskRecoveryStore.maxToolsPerTask)
        let data = try Data(contentsOf: storeFileURL)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains("toolOutputBodyShouldNeverBeSaved"))
        XCTAssertFalse(json.contains("argumentsJSON"))
    }

    func testScheduleDueOnceThenAdvancesAndSkipsStaleRun() throws {
        let store = makeScheduleStore()
        let recipeID = UUID()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try store.setSchedule(recipeID: recipeID, intervalMinutes: 15, enabled: true, now: start)

        let dueAt = start.addingTimeInterval(15 * 60 + 5)
        let due = store.takeDue(now: dueAt)
        XCTAssertEqual(due.count, 1)
        XCTAssertNotNil(due.first?.lastNotifiedAt)
        XCTAssertTrue(try XCTUnwrap(due.first).nextRunAt > dueAt)
        XCTAssertTrue(store.takeDue(now: dueAt).isEmpty)

        let staleNow = dueAt.addingTimeInterval(60 * 60)
        XCTAssertTrue(store.takeDue(now: staleNow).isEmpty)
        let updated = try XCTUnwrap(store.schedule(for: recipeID))
        XCTAssertTrue(updated.nextRunAt > staleNow)

        let reloaded = AIRecipeScheduleStore(fileURL: scheduleFileURL)
        XCTAssertEqual(reloaded.schedule(for: recipeID)?.intervalMinutes, 15)
        try reloaded.disable(recipeID: recipeID)
        XCTAssertNil(reloaded.schedule(for: recipeID))
        XCTAssertThrowsError(try reloaded.setSchedule(recipeID: recipeID,
                                                       intervalMinutes: 7,
                                                       enabled: true,
                                                       now: start))
    }

    func testCorruptSchedulesAreNotOverwritten() throws {
        let original = Data("{broken-schedules".utf8)
        try original.write(to: scheduleFileURL)
        let store = AIRecipeScheduleStore(fileURL: scheduleFileURL)
        XCTAssertThrowsError(try store.setSchedule(recipeID: UUID(), intervalMinutes: 15,
                                                   enabled: true, now: Date()))
        XCTAssertThrowsError(try store.disable(recipeID: UUID()))
        XCTAssertTrue(store.takeDue().isEmpty)
        XCTAssertEqual(try Data(contentsOf: scheduleFileURL), original)
    }

    func testLaunchSkipsMissedScheduleWithoutCatchUp() throws {
        let store = makeScheduleStore()
        let id = UUID()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try store.setSchedule(recipeID: id, intervalMinutes: 15, enabled: true, now: start)
        let launch = start.addingTimeInterval(60 * 60)
        store.skipMissedBeforeLaunch(now: launch)
        XCTAssertTrue(store.takeDue(now: launch).isEmpty)
        XCTAssertTrue(try XCTUnwrap(store.schedule(for: id)).nextRunAt > launch)
    }

    func testDisabledScheduleNeverBecomesDue() throws {
        let store = makeScheduleStore()
        let id = UUID()
        let start = Date()
        try store.setSchedule(recipeID: id, intervalMinutes: 30, enabled: false, now: start)
        XCTAssertTrue(store.takeDue(now: start.addingTimeInterval(31 * 60)).isEmpty)
    }

    private var storeFileURL: URL {
        temporaryRoot.appendingPathComponent("recovery.json")
    }

    private var scheduleFileURL: URL {
        temporaryRoot.appendingPathComponent("schedules.json")
    }

    private var temporaryRoot: URL {
        if let existing = temporaryURLs.first { return existing }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pinbar-recovery-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        temporaryURLs.append(url)
        return url
    }

    private func makeRecoveryStore() -> AgentTaskRecoveryStore {
        AgentTaskRecoveryStore(fileURL: storeFileURL)
    }

    private func makeScheduleStore() -> AIRecipeScheduleStore {
        AIRecipeScheduleStore(fileURL: scheduleFileURL)
    }
}
