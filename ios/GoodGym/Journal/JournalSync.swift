import Foundation

struct SyncEvent: Codable, Equatable {
    let eventID: String
    let entityType: String
    let entityID: String
    let baseRevision: Int
    let payload: String?
}
struct SyncRecord: Codable, Equatable {
    let entityType: String
    let entityID: String
    let revision: Int
    let sequence: Int
    let payload: String?
}
struct SyncAcknowledgement: Codable {
    let eventID: String
    let entityType: String
    let entityID: String
    let revision: Int
    let sequence: Int
}
struct SyncConflict: Codable {
    let eventID: String
    let remote: SyncRecord
}
struct SyncExchangeRequest: Codable {
    let accountID: String
    let cursor: Int
    let events: [SyncEvent]
}
struct SyncExchangeResponse: Codable {
    let accountID: String
    let ack: [SyncAcknowledgement]
    let conflicts: [SyncConflict]
    let changes: [SyncRecord]
    let cursor: Int
    let hasMore: Bool
}

private struct SyncBinding: Codable {
    let accountID: String
    var cursor: Int
}
private struct SyncLedger: Codable {
    let kind: String
    let id: String
    var revision = 0
    var outstanding: [SyncEvent] = []
    var conflict: SyncRecord?

    var key: String { "\(kind):\(id)" }
    mutating func enqueue(payload: String?) {
        // Only the head can be in flight. Coalesce newer unsent snapshots without changing its retry identity.
        if outstanding.count > 1 { outstanding.removeSubrange(1...) }
        outstanding.append(SyncEvent(eventID: UUID().uuidString, entityType: kind, entityID: id,
                                     baseRevision: revision + outstanding.count, payload: payload))
    }
}

struct JournalSyncIssue: Identifiable {
    let id: String
    let entityType: String
    let local: String
    let remote: String
    let revision: Int
    let localEventID: String
}

extension JournalDatabase {
    fileprivate func ledger(kind: String, id: String) throws -> SyncLedger {
        try record(SyncLedger.self, kind: "sync-ledger", id: "\(kind):\(id)") ?? SyncLedger(kind: kind, id: id)
    }
    fileprivate func store(_ ledger: SyncLedger) throws {
        try save(ledger, kind: "sync-ledger", id: ledger.key)
    }
    fileprivate func binding() throws -> SyncBinding? {
        try record(SyncBinding.self, kind: "sync", id: "binding")
    }
    fileprivate func queue<T: Encodable>(_ value: T?, kind: String, id: String) throws {
        var state = try ledger(kind: kind, id: id)
        let payload = try value.map { try JSONEncoder().encode($0).base64EncodedString() }
        state.enqueue(payload: payload)
        try store(state)
    }
    func saveAndEnqueue<T: Encodable>(_ value: T, kind: String, id: String) throws {
        try transaction {
            try save(value, kind: kind, id: id)
            if try binding() != nil { try queue(value, kind: kind, id: id) }
        }
    }
    func removeAndEnqueue(kind: String, id: String) throws {
        try transaction {
            try remove(kind: kind, id: id)
            if try binding() != nil { try queue(nil as String?, kind: kind, id: id) }
        }
    }
}

extension TrainingStore {
    var syncBoundAccount: String? { try? database?.binding()?.accountID }

    /// Called by the sync screen only after independent opt-in and successful account verification.
    func syncRequest(accountID: String) throws -> SyncExchangeRequest {
        guard let db = database, UUID(uuidString: accountID) != nil else { throw JournalFailure("同步账户或训练日志无效。") }
        let binding = try db.transaction { () -> SyncBinding in
            if let existing = try db.binding() {
                guard existing.accountID == accountID else { throw JournalFailure("这些本地记录已经绑定到另一个同步账户。") }
                return existing
            }
            let first = SyncBinding(accountID: accountID, cursor: 0)
            for session in sessions { try db.queue(session, kind: "session", id: session.id.uuidString) }
            for plan in plans { try db.queue(plan, kind: "plan", id: plan.id.uuidString) }
            for exercise in catalog where exercise.id.hasPrefix("custom-") {
                try db.queue(exercise, kind: "exercise", id: exercise.id)
            }
            try db.save(first, kind: "sync", id: "binding")
            return first
        }
        var events: [SyncEvent] = []
        var bytes = 0
        for state in try db.records(SyncLedger.self, kind: "sync-ledger") where state.conflict == nil {
            guard let head = state.outstanding.first else { continue }
            let size = head.payload?.utf8.count ?? 0
            if !events.isEmpty && bytes + size > 16 * 1024 * 1024 { break }
            bytes += size
            events.append(head)
            if events.count == 16 { break }
        }
        return .init(accountID: accountID, cursor: binding.cursor, events: events)
    }

    func acceptSync(_ response: SyncExchangeResponse) throws {
        guard let db = database else { throw JournalFailure("训练日志未打开。") }
        try db.transaction {
            guard var binding = try db.binding(), binding.accountID == response.accountID else {
                throw JournalFailure("同步响应对应了另一账户。")
            }
            for ack in response.ack {
                var state = try db.ledger(kind: ack.entityType, id: ack.entityID)
                guard ack.revision > state.revision else { continue }
                guard let head = state.outstanding.first, head.eventID == ack.eventID,
                      ack.revision == head.baseRevision + 1 else {
                    throw JournalFailure("同步确认顺序异常，已保留未提交的本机更改。")
                }
                state.revision = ack.revision
                state.outstanding.removeFirst()
                try db.store(state)
            }
            for conflict in response.conflicts {
                let remote = conflict.remote
                var state = try db.ledger(kind: remote.entityType, id: remote.entityID)
                guard state.outstanding.first?.eventID == conflict.eventID,
                      remote.revision > state.revision else { continue }
                try validateRemote(remote)
                if remote.revision >= (state.conflict?.revision ?? 0) { state.conflict = remote }
                try db.store(state)
            }
            for remote in response.changes.sorted(by: { $0.sequence < $1.sequence }) {
                var state = try db.ledger(kind: remote.entityType, id: remote.entityID)
                guard remote.revision > state.revision else { continue }
                try validateRemote(remote)
                if state.outstanding.isEmpty {
                    try applyRemote(remote, database: db)
                    state.revision = remote.revision
                    state.conflict = nil
                } else if remote.revision >= (state.conflict?.revision ?? 0) {
                    state.conflict = remote
                }
                try db.store(state)
            }
            binding.cursor = max(binding.cursor, response.cursor)
            try db.save(binding, kind: "sync", id: "binding")
        }
        try reloadSynchronizedRecords(db)
        try refreshSyncStatus(db)
    }

    fileprivate func refreshIssue(_ state: SyncLedger) -> JournalSyncIssue? {
        guard let remote = state.conflict, let localEvent = state.outstanding.last else { return nil }
        return JournalSyncIssue(id: state.key, entityType: state.kind,
                                local: describe(state.outstanding.last?.payload, kind: state.kind),
                                remote: describe(remote.payload, kind: state.kind), revision: remote.revision,
                                localEventID: localEvent.eventID)
    }

    func refreshSyncStatus(_ database: JournalDatabase) throws {
        let states = try database.records(SyncLedger.self, kind: "sync-ledger")
        syncConflicts = states.compactMap(refreshIssue)
        hasPendingSync = states.contains { !$0.outstanding.isEmpty && $0.conflict == nil }
    }

    func resolveSync(_ issue: JournalSyncIssue, keepLocal: Bool) throws {
        guard let db = database else { throw JournalFailure("训练日志未打开。") }
        try db.transaction {
            guard var state = try db.record(SyncLedger.self, kind: "sync-ledger", id: issue.id),
                  let remote = state.conflict, remote.revision == issue.revision,
                  let latest = state.outstanding.last, latest.eventID == issue.localEventID else {
                throw JournalFailure("此冲突已有更新，请查看最新版本。")
            }
            state.revision = remote.revision
            state.conflict = nil
            state.outstanding.removeAll()
            if keepLocal {
                state.enqueue(payload: latest.payload)
            } else {
                try applyRemote(remote, database: db)
            }
            try db.store(state)
        }
        try reloadSynchronizedRecords(db)
        try refreshSyncStatus(db)
    }

    private func describe(_ payload: String?, kind: String) -> String {
        guard let payload else { return "已删除" }
        guard let data = Data(base64Encoded: payload) else { return "无法读取" }
        let decoder = JSONDecoder()
        switch kind {
        case "session":
            guard let value = try? decoder.decode(TrainingSession.self, from: data) else { break }
            return "\(value.name) · \(value.sets.count) 组 · \(JournalSet.weightText(value.volumeKg)) kg\n" +
                value.sets.map { "\(name(for: $0.exerciseID)) \($0.summary)" }.joined(separator: "，")
        case "plan":
            if let plan = try? decoder.decode(TrainingPlan.self, from: data) {
                return plan.name + " · " + plan.items.map { "\(name(for: $0.exerciseID)) \($0.sets)×\($0.reps)" }.joined(separator: "，")
            }
        case "exercise":
            if let exercise = try? decoder.decode(JournalExercise.self, from: data) { return exercise.name }
        default: break
        }
        return "无法读取"
    }

    private func validateRemote(_ record: SyncRecord) throws {
        let invalid = JournalFailure("云端日志数据格式不兼容，已保留本机记录。")
        let type = record.entityType
        let validID = type == "exercise" ? record.entityID.hasPrefix("custom-") : UUID(uuidString: record.entityID) != nil
        guard ["session", "plan", "exercise"].contains(type), validID,
              record.revision > 0, record.sequence > 0 else { throw invalid }
        guard let payload = record.payload else { return }
        guard let data = Data(base64Encoded: payload) else { throw invalid }
        let decoder = JSONDecoder()
        switch type {
        case "session":
            let value = try decoder.decode(TrainingSession.self, from: data)
            guard value.id.uuidString == record.entityID, Set(value.sets.map(\.id)).count == value.sets.count,
                  Set(value.targets.map(\.id)).count == value.targets.count else { throw invalid }
        case "plan":
            let value = try decoder.decode(TrainingPlan.self, from: data)
            guard value.id.uuidString == record.entityID, value.weekdays.allSatisfy({ (1...7).contains($0) }),
                  Set(value.items.map(\.id)).count == value.items.count else { throw invalid }
        default:
            guard try decoder.decode(JournalExercise.self, from: data).id == record.entityID else { throw invalid }
        }
    }

    private func applyRemote(_ record: SyncRecord, database db: JournalDatabase) throws {
        guard let payload = record.payload else {
            try db.remove(kind: record.entityType, id: record.entityID)
            return
        }
        guard let data = Data(base64Encoded: payload) else { throw JournalFailure("无效的同步记录。") }
        let decoder = JSONDecoder()
        switch record.entityType {
        case "session": try db.save(decoder.decode(TrainingSession.self, from: data), kind: "session", id: record.entityID)
        case "plan": try db.save(decoder.decode(TrainingPlan.self, from: data), kind: "plan", id: record.entityID)
        case "exercise": try db.save(decoder.decode(JournalExercise.self, from: data), kind: "exercise", id: record.entityID)
        default: throw JournalFailure("未知的同步记录类型。")
        }
    }
}
