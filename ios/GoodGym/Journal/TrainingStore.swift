import Foundation
import Combine

@MainActor
final class TrainingStore: ObservableObject {
    @Published private(set) var sessions: [TrainingSession] = []
    @Published private(set) var plans: [TrainingPlan] = []
    @Published private(set) var catalog: [JournalExercise] = []
    @Published var errorMessage: String?
    var database: JournalDatabase?
    @Published var syncConflicts: [JournalSyncIssue] = []
    @Published var hasPendingSync = false
    @Published private var chosenOpenID: UUID?
    var openSessions: [TrainingSession] { sessions.filter { $0.endedAt == nil } }
    func resume(_ id: UUID) { if openSessions.contains(where: { $0.id == id }) { chosenOpenID = id } }

    init(directory: URL? = nil, bundle: Bundle = .main) {
        do {
            let db = try JournalDatabase(directory: directory)
            let exercises = try JournalExercise.loadCatalog(in: bundle)
            let custom = try db.records(JournalExercise.self, kind: "exercise")
            let storedPlans = try db.records(TrainingPlan.self, kind: "plan")
            let storedSessions = try db.records(TrainingSession.self, kind: "session")
            catalog = exercises + custom
            plans = storedPlans.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            sessions = storedSessions.sorted { $0.startedAt > $1.startedAt }
            database = db
            try refreshSyncStatus(db)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    var active: TrainingSession? { openSessions.first { $0.id == chosenOpenID } ?? openSessions.first }
    var history: [TrainingSession] { sessions.filter { $0.endedAt != nil } }
    var todayPlans: [TrainingPlan] {
        plans.filter { $0.occurs(on: Date()) }
    }

    func name(for exerciseID: String) -> String {
        catalog.first { $0.id == exerciseID }?.name ?? exerciseID
    }

    func latestSet(for exerciseID: String) -> JournalSet? {
        for session in sessions {
            if let value = session.sets.last(where: { $0.exerciseID == exerciseID }) { return value }
        }
        return nil
    }

    @discardableResult
    func failure(_ message: String) -> Bool {
        errorMessage = message
        return false
    }

    private func write(_ operation: (JournalDatabase) throws -> Void) -> Bool {
        guard let database else { return failure("训练日志未能打开。请先恢复设备存储并重新打开应用。") }
        do {
            try operation(database)
            // The data transaction has committed even if a later status refresh fails.
            try? refreshSyncStatus(database)
            return true
        } catch {
            return failure(error.localizedDescription)
        }
    }

    @discardableResult
    func persist(_ session: TrainingSession) -> Bool {
        guard write({ try $0.saveAndEnqueue(session, kind: "session", id: session.id.uuidString) }) else { return false }
        if let i = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[i] = session
        } else {
            sessions.insert(session, at: 0)
        }
        return true
    }

    @discardableResult
    func start(plan: TrainingPlan? = nil) -> Bool {
        guard active == nil else { return failure("请先完成当前训练。") }
        return persist(TrainingSession(name: plan?.name ?? "自由训练", planID: plan?.id, targets: plan?.items ?? []))
    }

    @discardableResult
    func repeatSession(_ session: TrainingSession) -> Bool {
        var targets = session.targets
        for exerciseID in session.sets.map(\.exerciseID) where !targets.contains(where: { $0.exerciseID == exerciseID }) {
            let matching = session.sets.filter { $0.exerciseID == exerciseID }
            if let last = matching.last {
                targets.append(JournalTarget(exerciseID: exerciseID, sets: matching.count, reps: max(1, last.reps),
                                             weightKg: last.load == .external ? last.weightKg : nil))
            }
        }
        guard active == nil else { return failure("请先完成当前训练。") }
        return persist(TrainingSession(name: session.name, targets: targets))
    }

    @discardableResult
    func finish() -> Bool {
        guard var session = active else { return false }
        guard !session.sets.isEmpty else { return failure("请至少记录一组，或放弃这次空训练。") }
        session.endedAt = Date()
        session.restUntil = nil
        session.nextDraft = nil
        return persist(session)
    }

    @discardableResult
    func addExercise(_ exerciseID: String) -> Bool {
        guard var session = active, catalog.contains(where: { $0.id == exerciseID }) else { return false }
        if session.targets.contains(where: { $0.exerciseID == exerciseID }) { return true }
        session.targets.append(JournalTarget(exerciseID: exerciseID))
        return persist(session)
    }

    func addCustomExercise(name input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else {
            failure("动作名称需要 1 至 80 个字符。")
            return nil
        }
        if let found = catalog.first(where: { $0.name == name }) { return found.id }
        let exercise = JournalExercise(id: "custom-" + UUID().uuidString, name: name)
        guard write({ try $0.saveAndEnqueue(exercise, kind: "exercise", id: exercise.id) }) else { return nil }
        catalog.append(exercise)
        return exercise.id
    }

    func newSet(exerciseID: String, session: TrainingSession) -> JournalSet {
        let target = session.targets.first { $0.exerciseID == exerciseID }
        let previous = latestSet(for: exerciseID)
        var result = JournalSet(exerciseID: exerciseID, reps: target?.reps ?? previous?.reps ?? 8)
        if let kg = target?.weightKg {
            result.weightKg = kg
            result.load = .external
        } else if let previous {
            result.weightKg = previous.weightKg
            result.load = previous.load
            result.side = previous.side
            if target == nil { result.seconds = previous.seconds }
        }
        if let draft = session.nextDraft, draft.exerciseID == exerciseID {
            result.reps = draft.reps
            result.weightKg = draft.weightKg
            result.load = draft.weightKg == nil ? .bodyweight : .external
            result.seconds = nil
        }
        return result
    }

    private func validate(_ entry: JournalSet) -> Bool {
        let validCount = entry.seconds.map { (1...86_400).contains($0) && entry.reps == 0 } ?? (1...999).contains(entry.reps)
        let validLoad = (entry.load == .bodyweight || entry.load == .unspecified) ? entry.weightKg == nil :
            entry.weightKg.map { $0.isFinite && $0 > 0 && $0 <= 2000 } == true
        guard validCount && validLoad && entry.rir.map({ (0...10).contains($0) }) != false else {
            return failure("请检查次数、时长、负重或剩余次数。")
        }
        return true
    }

    @discardableResult
    func saveSet(_ value: JournalSet, in sessionID: UUID, replacing original: JournalSet? = nil) -> Bool {
        guard var session = sessions.first(where: { $0.id == sessionID }), validate(value) else { return false }
        if let original, session.sets.first(where: { $0.id == value.id }) != original {
            return failure("这一组在编辑期间已发生变化，请重新打开最新记录。")
        }
        if let index = session.sets.firstIndex(where: { $0.id == value.id }) {
            var revised = value
            revised.observation = session.sets[index].observation
            revised.createdAt = session.sets[index].createdAt
            revised.lastEditedAt = Date()
            session.sets[index] = revised
            if session.nextDraft?.evidenceID == value.id { session.nextDraft = nil }
        } else {
            guard session.endedAt == nil else { return failure("这堂训练已结束，请选择现有训练组修改。") }
            append(value, to: &session)
        }
        return persist(session)
    }

    func append(_ value: JournalSet, to session: inout TrainingSession, updateRest: Bool = true) {
        if !session.targets.contains(where: { $0.exerciseID == value.exerciseID }) {
            session.targets.append(JournalTarget(exerciseID: value.exerciseID))
        }
        session.sets.append(value)
        if let draft = session.nextDraft, draft.exerciseID == value.exerciseID,
           let source = session.sets.first(where: { $0.id == draft.evidenceID }), value.createdAt >= source.createdAt {
            session.nextDraft = nil
        }
        guard updateRest else { return }
        session.restUpdatedAt = value.createdAt
        let rest = session.targets.first { $0.exerciseID == value.exerciseID }?.restSeconds ?? 90
        session.restUntil = rest > 0 ? value.createdAt.addingTimeInterval(TimeInterval(rest)) : nil
    }

    @discardableResult
    func recordCameraSet(exerciseID: String, observation: CameraSetObservation) -> Bool {
        guard observation.reps > 0, observation.cameraReps >= 0, observation.manualReps >= 0,
              observation.reps == observation.cameraReps + observation.manualReps, observation.observableFrames >= 0,
              observation.sampledFrames >= observation.observableFrames,
              catalog.contains(where: { $0.id == exerciseID }) else {
            return failure("这组尚无可记录次数，或镜头观测不完整。")
        }
        if sessions.contains(where: { session in
            session.sets.contains(where: { $0.id == observation.id }) || (session.removedSetIDs ?? []).contains(observation.id)
        }) { return true }
        var session = active ?? TrainingSession(name: "自由训练")
        // A camera count has no measurement of external load. The user may enter it in the set editor.
        var entry = JournalSet(id: observation.id, exerciseID: exerciseID, reps: observation.reps)
        entry.load = .unspecified
        entry.observation = JournalObservation(reps: observation.reps, cameraReps: observation.cameraReps,
                                               manualReps: observation.manualReps, sampledFrames: observation.sampledFrames,
                                               observableFrames: observation.observableFrames, source: observation.source,
                                               modelCues: observation.modelCues, cadence: observation.cadence)
        append(entry, to: &session)
        return persist(session)
    }

    @discardableResult
    func withdrawNextDraft() -> Bool {
        guard var session = active, session.nextDraft != nil else { return false }
        session.nextDraft = nil
        return persist(session)
    }

    @discardableResult
    func stopRest() -> Bool {
        guard var session = active else { return false }
        session.restUntil = nil
        session.restUpdatedAt = Date()
        return persist(session)
    }

    @discardableResult
    func deleteSet(_ id: UUID, in sessionID: UUID) -> Bool {
        guard var session = sessions.first(where: { $0.id == sessionID }) else { return false }
        session.sets.removeAll { $0.id == id }
        session.removedSetIDs = Array(Set((session.removedSetIDs ?? []) + [id]))
        if session.nextDraft?.evidenceID == id { session.nextDraft = nil }
        return persist(session)
    }

    @discardableResult
    func deleteSession(_ id: UUID) -> Bool {
        guard write({ try $0.removeAndEnqueue(kind: "session", id: id.uuidString) }) else { return false }
        sessions.removeAll { $0.id == id }
        return true
    }

    private func validTargets(_ items: [JournalTarget]) -> Bool {
        let known = Set(catalog.map(\.id))
        return Set(items.map(\.exerciseID)).count == items.count && items.allSatisfy {
            known.contains($0.exerciseID) && (1...100).contains($0.sets) && (1...999).contains($0.reps) &&
            (0...3600).contains($0.restSeconds) && ($0.weightKg.map { $0.isFinite && $0 > 0 && $0 <= 2000 } ?? true)
        }
    }

    func updateSessionTargets(_ targets: [JournalTarget], in id: UUID, replacing original: [JournalTarget]) -> Bool {
        guard var session = sessions.first(where: { $0.id == id && $0.endedAt == nil }), session.targets == original else {
            return failure("当前训练安排已经变化，请重新打开。")
        }
        let selected = Set(targets.map(\.exerciseID))
        guard validTargets(targets), session.sets.allSatisfy({ selected.contains($0.exerciseID) }) else {
            return failure("已记录训练组的动作需要保留在本堂训练中。")
        }
        if let draft = session.nextDraft,
           targets.first(where: { $0.exerciseID == draft.exerciseID }) != original.first(where: { $0.exerciseID == draft.exerciseID }) {
            session.nextDraft = nil
        }
        session.targets = targets
        return persist(session)
    }

    @discardableResult
    func upsertPlan(_ supplied: TrainingPlan, replacing original: TrainingPlan? = nil) -> Bool {
        if let original, plans.first(where: { $0.id == supplied.id }) != original {
            return failure("模板在编辑期间已更新，请重新打开。")
        }
        var plan = supplied
        plan.name = plan.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cycle = plan.cycle,
           !(2...28).contains(cycle.length) || cycle.trainingOffsets.isEmpty || !cycle.trainingOffsets.allSatisfy({ (0..<cycle.length).contains($0) }) {
            return failure("请为循环选择有效的训练日。")
        }
        guard !plan.name.isEmpty, plan.name.count <= 80, !plan.items.isEmpty, validTargets(plan.items),
              plan.weekdays.allSatisfy({ (1...7).contains($0) }) else {
            return failure("请填写模板名并检查各动作的组次和负重。")
        }
        guard write({ try $0.saveAndEnqueue(plan, kind: "plan", id: plan.id.uuidString) }) else { return false }
        plans.removeAll { $0.id == plan.id }
        plans.append(plan)
        plans.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return true
    }

    @discardableResult
    func deletePlan(_ id: UUID) -> Bool {
        guard write({ try $0.removeAndEnqueue(kind: "plan", id: id.uuidString) }) else { return false }
        plans.removeAll { $0.id == id }
        return true
    }

    func reloadSynchronizedRecords(_ db: JournalDatabase) throws {
        let custom = try db.records(JournalExercise.self, kind: "exercise")
        let receivedPlans = try db.records(TrainingPlan.self, kind: "plan")
        let receivedSessions = try db.records(TrainingSession.self, kind: "session")
        catalog = catalog.filter { !$0.id.hasPrefix("custom-") } + custom
        plans = receivedPlans.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        sessions = receivedSessions.sorted { $0.startedAt > $1.startedAt }
    }

    var coachEvidence: [CoachEvidence] {
        let current = active ?? history.first
        return (current?.sets ?? []).filter { $0.seconds == nil && $0.load != .assisted }.suffix(12).map { entry in
            let observation = entry.observation.map { captured in
                let cadence = (captured.cadence ?? []).filter { $0.source == "camera_rule" }.suffix(3).map {
                    CoachCadence(repIndex: $0.repIndex, actualInterval: $0.actualInterval, targetInterval: $0.targetInterval,
                                 tolerance: $0.tolerance, assessment: $0.assessment, source: $0.source)
                }
                return CoachObservation(sampledFrames: captured.sampledFrames, observableFrames: captured.observableFrames,
                                        cues: Array(captured.modelCues.prefix(3)), cameraReps: captured.cameraReps,
                                        manualReps: captured.manualReps, cadence: cadence)
            }
            return CoachEvidence(id: entry.id.uuidString, exercise: name(for: entry.exerciseID), reps: entry.reps,
                                 weightKg: entry.load == .external ? entry.weightKg : nil,
                                 rir: entry.load == .unspecified ? nil : entry.rir, observation: observation)
        }
    }

    @discardableResult
    func applyCoachProposal(_ proposal: CoachProposal) -> Bool {
        guard var session = active,
              let id = UUID(uuidString: proposal.evidenceID),
              let evidence = session.sets.last(where: { name(for: $0.exerciseID) == proposal.exercise }),
              evidence.id == id, evidence.seconds == nil, evidence.load != .assisted, evidence.load != .unspecified,
              (1...999).contains(proposal.reps),
              proposal.weightKg.map({ $0.isFinite && $0 > 0 && $0 <= 2000 }) != false else {
            return failure("这条建议已与当前训练不匹配，请根据最新一组重新询问教练。")
        }
        let current = CoachEvidence(id: id.uuidString, exercise: name(for: evidence.exerciseID), reps: evidence.reps,
                                    weightKg: evidence.weightKg, rir: evidence.rir, equipmentStepKg: proposal.equipmentStepKg)
        guard proposal.matches(current) else {
            return failure("训练负荷或剩余次数已改变，请根据最新一组重新询问教练。")
        }
        session.nextDraft = NextSetDraft(evidenceID: id, exerciseID: evidence.exerciseID,
                                         reps: proposal.reps, weightKg: proposal.weightKg)
        return persist(session)
    }

    func exportJSON() throws -> Data {
        struct Export: Encodable {
            let version: Int
            let exercises: [JournalExercise]
            let plans: [TrainingPlan]
            let sessions: [TrainingSession]
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Export(version: 1, exercises: catalog, plans: plans, sessions: sessions))
    }
}
