import XCTest
@testable import GoodGym

final class JournalSyncTests: XCTestCase {
    @MainActor
    func testEditDuringPushIsRebasedAndTombstoneRequiresResolution() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrainingStore(directory: directory)
        let account = UUID().uuidString
        XCTAssertTrue(store.start())
        let sessionID = try XCTUnwrap(store.active?.id)
        let push = try store.syncRequest(accountID: account)
        let first = try XCTUnwrap(push.events.first)
        XCTAssertEqual(try store.syncRequest(accountID: account).events, push.events)
        XCTAssertTrue(store.addExercise("squat"))
        let ack = SyncAcknowledgement(eventID: first.eventID, entityType: "session", entityID: sessionID.uuidString,
                                      revision: 1, sequence: 1)
        let echoed = SyncRecord(entityType: "session", entityID: sessionID.uuidString, revision: 1,
                                sequence: 1, payload: first.payload)
        try store.acceptSync(.init(accountID: account, ack: [ack], conflicts: [], changes: [echoed], cursor: 1, hasMore: false))

        let local = try XCTUnwrap(store.syncRequest(accountID: account).events.first)
        XCTAssertNotEqual(local.eventID, first.eventID)
        XCTAssertEqual(local.baseRevision, 1)
        let deletion = SyncRecord(entityType: "session", entityID: sessionID.uuidString, revision: 2,
                                  sequence: 2, payload: nil)
        try store.acceptSync(.init(accountID: account, ack: [], conflicts: [.init(eventID: local.eventID, remote: deletion)],
                                   changes: [deletion], cursor: 2, hasMore: false))
        let reopened = TrainingStore(directory: directory)
        XCTAssertEqual(reopened.active?.targets.first?.exerciseID, "squat")
        XCTAssertFalse(reopened.hasPendingSync)
        let issue = try XCTUnwrap(reopened.syncConflicts.first)
        try reopened.resolveSync(issue, keepLocal: true)
        let retry = try XCTUnwrap(reopened.syncRequest(accountID: account).events.first)
        XCTAssertEqual(retry.baseRevision, 2)
        XCTAssertNotEqual(retry.eventID, local.eventID)
        let deletion3 = SyncRecord(entityType: "session", entityID: sessionID.uuidString, revision: 3,
                                   sequence: 3, payload: nil)
        try reopened.acceptSync(.init(accountID: account, ack: [], conflicts: [.init(eventID: retry.eventID, remote: deletion3)],
                                      changes: [deletion3], cursor: 3, hasMore: false))
        try reopened.resolveSync(try XCTUnwrap(reopened.syncConflicts.first), keepLocal: false)
        XCTAssertNil(reopened.active)
        XCTAssertFalse(reopened.hasPendingSync)
        XCTAssertThrowsError(try reopened.syncRequest(accountID: UUID().uuidString))
    }

    @MainActor
    func testDelayedWatchMessagePreservesHistoryAndDeletedSetCannotReturn() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrainingStore(directory: directory)
        XCTAssertTrue(store.start())
        let sessionID = try XCTUnwrap(store.active?.id)
        let first = UUID()
        let time = Date()
        XCTAssertTrue(store.recordWatchSet(sessionID: sessionID, setID: first, exerciseID: "squat", reps: 8,
                                           weightKg: nil, completedAt: time))
        let until = time.addingTimeInterval(60)
        XCTAssertTrue(store.updateWatchRest(sessionID: sessionID, until: until, issuedAt: time.addingTimeInterval(0.01)))
        XCTAssertTrue(store.updateWatchRest(sessionID: sessionID, until: nil, issuedAt: time))
        XCTAssertEqual(store.active?.restUntil, until)
        XCTAssertTrue(store.finish())
        let finishedAt = try XCTUnwrap(store.history.first?.endedAt)
        let lateID = UUID()
        XCTAssertTrue(store.recordWatchSet(sessionID: sessionID, setID: lateID, exerciseID: "squat", reps: 9,
                                           weightKg: 5, completedAt: time))
        XCTAssertFalse(store.recordWatchSet(sessionID: sessionID, setID: UUID(), exerciseID: "squat", reps: 9,
                                            weightKg: 5, completedAt: finishedAt.addingTimeInterval(1)))
        XCTAssertTrue(store.deleteSet(lateID, in: sessionID))
        let reopened = TrainingStore(directory: directory)
        XCTAssertTrue(reopened.recordWatchSet(sessionID: sessionID, setID: lateID, exerciseID: "squat", reps: 9,
                                              weightKg: 5, completedAt: time))
        XCTAssertEqual(reopened.history.first?.sets.map(\.id), [first])
        XCTAssertEqual(reopened.history.first?.endedAt, finishedAt)
    }
    @MainActor
    func testCycleMoveAndInSessionChangesKeepTemplateSnapshot() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let anchor = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 23)))
        let at: (Int) throws -> Date = { offset in try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: anchor)) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrainingStore(directory: directory)
        let target = JournalTarget(exerciseID: "squat")
        var plan = TrainingPlan(name: "四日循环", items: [target])
        plan.cycle = JournalCycle(start: anchor, length: 4, trainingOffsets: [0, 2])
        XCTAssertTrue(plan.occurs(on: try at(6), calendar: calendar))
        XCTAssertFalse(plan.occurs(on: try at(7), calendar: calendar))
        plan.movedDates = [JournalDateMove(from: TrainingPlan.dayKey(try at(6), calendar: calendar),
                                           to: TrainingPlan.dayKey(try at(7), calendar: calendar))]
        XCTAssertFalse(plan.occurs(on: try at(6), calendar: calendar))
        XCTAssertTrue(plan.occurs(on: try at(7), calendar: calendar))
        XCTAssertTrue(store.upsertPlan(plan))
        XCTAssertTrue(store.start(plan: plan))
        let session = try XCTUnwrap(store.active)
        var adjusted = target
        adjusted.reps = 12
        XCTAssertTrue(store.updateSessionTargets([adjusted], in: session.id, replacing: [target]))
        XCTAssertEqual(store.plans[0].items[0].reps, 8)
        XCTAssertFalse(store.updateSessionTargets([], in: session.id, replacing: [target]))
        XCTAssertTrue(store.saveSet(JournalSet(exerciseID: "squat", reps: 12), in: session.id))
        XCTAssertFalse(store.updateSessionTargets([], in: session.id, replacing: [adjusted]))
    }

}
