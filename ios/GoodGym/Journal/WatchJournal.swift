import Foundation

extension TrainingStore {
    @discardableResult
    func recordWatchSet(sessionID: UUID, setID: UUID, exerciseID: String,
                        reps: Int, weightKg: Double?, completedAt: Date) -> Bool {
        guard var session = sessions.first(where: { $0.id == sessionID }) else {
            return failure("手表训练对应的会话已删除或无法读取。")
        }
        if session.sets.contains(where: { $0.id == setID }) || (session.removedSetIDs ?? []).contains(setID) { return true }
        guard catalog.contains(where: { $0.id == exerciseID }), (1...999).contains(reps),
              weightKg.map({ $0.isFinite && $0 > 0 && $0 <= 2000 }) != false,
              completedAt >= session.startedAt, completedAt <= (session.endedAt ?? Date().addingTimeInterval(30))
        else { return failure("手表组次或训练时间不符合当前记录。") }
        let entry = JournalSet(id: setID, exerciseID: exerciseID, createdAt: completedAt, reps: reps,
                               weightKg: weightKg, load: weightKg == nil ? .unspecified : .external)
        let updateRest = session.endedAt == nil && completedAt >= (session.restUpdatedAt ?? .distantPast)
        append(entry, to: &session, updateRest: updateRest)
        session.sets.sort { $0.createdAt < $1.createdAt }
        return persist(session)
    }

    @discardableResult
    func updateWatchRest(sessionID: UUID, until: Date?, issuedAt: Date = Date()) -> Bool {
        guard var session = active, session.id == sessionID, issuedAt >= session.startedAt else {
            return failure("手表上的休息计时对应另一堂训练。")
        }
        if issuedAt <= (session.restUpdatedAt ?? .distantPast) { return true }
        guard issuedAt <= Date().addingTimeInterval(30),
              until.map({ $0 >= issuedAt && $0.timeIntervalSince(issuedAt) <= 3600 }) != false
        else { return failure("手表休息时间超出有效范围。") }
        session.restUntil = until
        session.restUpdatedAt = issuedAt
        return persist(session)
    }
}
