import XCTest
@testable import GoodGym

final class WorkoutPersistenceTests: XCTestCase {
    @MainActor
    func testRecordingRetryEditingAndRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrainingStore(directory: directory)
        XCTAssertTrue(store.catalog.contains { $0.id == "squat" })
        let event = CameraSetObservation(id: UUID(), reps: 8, cameraReps: 7, manualReps: 1,
                                        sampledFrames: 320, observableFrames: 280, source: "mixed", modelCues: [])
        XCTAssertTrue(store.recordCameraSet(exerciseID: "squat", observation: event))
        XCTAssertTrue(store.recordCameraSet(exerciseID: "squat", observation: event))
        let session = try XCTUnwrap(store.active)
        XCTAssertEqual(session.sets.count, 1)
        var edited = try XCTUnwrap(session.sets.first)
        edited.reps = 9
        edited.load = .external
        edited.weightKg = 12
        XCTAssertTrue(store.saveSet(edited, in: session.id))
        XCTAssertTrue(store.finish())
        let reopened = TrainingStore(directory: directory)
        XCTAssertNil(reopened.active)
        let finished = try XCTUnwrap(reopened.history.first)
        XCTAssertEqual(finished.id, session.id)
        XCTAssertEqual(finished.volumeKg, 108)
        XCTAssertEqual(finished.sets.first?.observation?.observableFrames, 280)
        XCTAssertEqual(finished.sets.first?.id, event.id)
        XCTAssertTrue(reopened.deleteSession(finished.id))
        XCTAssertTrue(TrainingStore(directory: directory).history.isEmpty)
    }

    @MainActor
    func testPlanSnapshotAndStaleCoachProposal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrainingStore(directory: directory)
        var plan = TrainingPlan(name: "深蹲日", items: [JournalTarget(exerciseID: "squat", sets: 3, reps: 8)])
        XCTAssertTrue(store.upsertPlan(plan))
        XCTAssertTrue(store.start(plan: plan))
        let session = try XCTUnwrap(store.active)
        plan.items[0].reps = 12
        XCTAssertTrue(store.upsertPlan(plan))
        XCTAssertEqual(store.active?.targets.first?.reps, 8)
        let entry = JournalSet(exerciseID: "squat", reps: 8, weightKg: 20, load: .external, rir: 3)
        XCTAssertTrue(store.saveSet(entry, in: session.id))
        let proposal = CoachProposal(evidenceID: entry.id.uuidString, exercise: store.name(for: "squat"),
                                     reps: 8, weightKg: 20, action: "keep", sourceReps: 8,
                                     sourceWeightKg: 20, sourceRIR: 3, equipmentStepKg: nil)
        XCTAssertTrue(store.applyCoachProposal(proposal))
        XCTAssertEqual(store.active?.sets.count, 1)
        XCTAssertEqual(store.active?.nextDraft?.evidenceID, entry.id)
        XCTAssertTrue(store.saveSet(JournalSet(exerciseID: "squat", reps: 6), in: session.id))
        XCTAssertFalse(store.applyCoachProposal(proposal))
        XCTAssertEqual(store.active?.sets.count, 2)
    }
}
