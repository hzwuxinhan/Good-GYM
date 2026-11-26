import Combine
import Foundation
import WatchConnectivity

/// The iPhone journal owns completed sets and rest timers. A watch command reuses its ID until acknowledged.
@MainActor
final class PhoneWearableLink: NSObject, ObservableObject, WCSessionDelegate {
    private let store: TrainingStore
    private var changes: AnyCancellable?
    private var connection: WCSession?
    private var receipts: [WatchReceipt]
    private let defaults: UserDefaults
    private let receiptsKey = "wearable.v1.recent-receipts"

    init(store: TrainingStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        if let data = defaults.data(forKey: "wearable.v1.recent-receipts"),
           let saved = try? WatchWire.unpack([WatchReceipt].self, data) { receipts = saved }
        else { receipts = [] }
        super.init()
    }

    func start() {
        guard connection == nil, WCSession.isSupported() else { return }
        let channel = WCSession.default
        connection = channel
        channel.delegate = self
        changes = store.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.push() }
        }
        channel.activate()
    }

    private func snapshot() -> WatchProjection {
        guard let current = store.active else {
            return WatchProjection(version: 1, updatedAt: Date(), sessionID: nil, sessionName: nil,
                                   exercises: [], selectedExerciseID: nil, restUntil: nil, receipts: receipts)
        }
        // Prioritise current targets in the bounded WC application context.
        let planned = current.targets.map(\.exerciseID)
        let plannedSet = Set(planned)
        let available = planned + store.catalog.map(\.id).filter { !plannedSet.contains($0) }
        let completed = Dictionary(grouping: current.sets, by: \.exerciseID)
        let targets = Dictionary(current.targets.map { ($0.exerciseID, $0) }, uniquingKeysWith: { a, _ in a })
        let exercises = available.prefix(90).map { id in
            let entry = store.newSet(exerciseID: id, session: current)
            return WatchExercise(id: id, name: store.name(for: id), reps: max(1, entry.reps),
                                 weightKg: entry.load == .external ? entry.weightKg : nil,
                                 completedSets: completed[id]?.count ?? 0, targetSets: targets[id]?.sets,
                                 restSeconds: targets[id]?.restSeconds ?? 90)
        }
        let next = current.nextDraft?.exerciseID ?? exercises.first(where: {
            if let target = $0.targetSets { return $0.completedSets < target }
            return false
        })?.id ?? current.sets.last?.exerciseID ?? exercises.first?.id
        return WatchProjection(version: 1, updatedAt: Date(), sessionID: current.id, sessionName: current.name,
                               exercises: exercises, selectedExerciseID: next, restUntil: current.restUntil,
                               receipts: receipts)
    }

    private func push() {
        guard let connection, connection.activationState == .activated, connection.isPaired,
              connection.isWatchAppInstalled, let data = try? WatchWire.pack(snapshot()) else { return }
        try? connection.updateApplicationContext(["context": data])
    }

    private func complete(_ cmd: WatchCommand, accepted: Bool, detail: String? = nil) -> WatchReceipt {
        let result = WatchReceipt(id: cmd.id, accepted: accepted, detail: detail)
        receipts = Array((receipts + [result]).suffix(64))
        if let data = try? WatchWire.pack(receipts) { defaults.set(data, forKey: receiptsKey) }
        push()
        return result
    }

    private func consume(_ command: WatchCommand) -> WatchReceipt? {
        if let known = receipts.first(where: { $0.id == command.id }) { return known }
        guard command.version == 1 else { return complete(command, accepted: false, detail: "两台设备上的应用版本不兼容。") }
        // The journal may be unreadable while the phone is locked or out of storage. Keep the command pending.
        guard !store.catalog.isEmpty else { return nil }
        guard let workout = store.sessions.first(where: { $0.id == command.sessionID }) else {
            return complete(command, accepted: false, detail: "手机上已没有这次训练。")
        }
        guard command.issuedAt >= workout.startedAt, command.issuedAt <= Date().addingTimeInterval(30) else {
            return complete(command, accepted: false, detail: "操作时间与训练不匹配，请检查手表时间。")
        }
        switch command.kind {
        case .recordSet:
            guard let id = command.exerciseID, let reps = command.reps, (1...999).contains(reps),
                  store.catalog.contains(where: { $0.id == id }),
                  command.weightKg.map({ $0.isFinite && $0 > 0 && $0 <= 2000 }) ?? true else {
                return complete(command, accepted: false, detail: "动作、次数或重量无法记入训练。")
            }
            if let end = workout.endedAt, command.issuedAt > end {
                return complete(command, accepted: false, detail: "记录这组时手机上的训练已经结束。")
            }
            guard store.recordWatchSet(sessionID: workout.id, setID: command.id, exerciseID: id,
                                       reps: reps, weightKg: command.weightKg, completedAt: command.issuedAt) else { return nil }
        case .setRest:
            guard workout.endedAt == nil, store.active?.id == workout.id else {
                return complete(command, accepted: false, detail: "这次训练已结束，休息计时已关闭。")
            }
            if let deadline = command.restUntil, deadline < command.issuedAt || deadline.timeIntervalSince(command.issuedAt) > 3600 {
                return complete(command, accepted: false, detail: "手表的休息时长不在本次训练范围内。")
            }
            guard store.updateWatchRest(sessionID: workout.id, until: command.restUntil, issuedAt: command.issuedAt) else { return nil }
        }
        return complete(command, accepted: true)
    }

    private func handle(_ message: [String: Any], reply: (([String: Any]) -> Void)?) {
        if message["refresh"] as? Bool == true {
            if let context = try? WatchWire.pack(snapshot()) {
                if let reply { reply(["context": context]) }
                else { push() }
            } else { reply?([:]) }
            return
        }
        guard let data = message["command"] as? Data, let command = try? WatchWire.unpack(WatchCommand.self, data),
              let receipt = consume(command), let receiptData = try? WatchWire.pack(receipt) else {
            reply?([:])
            return
        }
        if let reply { reply(["receipt": receiptData]) }
        else if let connection, connection.activationState == .activated {
            connection.transferUserInfo(["receipt": receiptData])
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        if state == .activated { Task { @MainActor [weak self] in self?.push() } }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.push() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor [weak self] in
            guard let self else { replyHandler([:]); return }
            self.handle(message, reply: replyHandler)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        Task { @MainActor [weak self] in self?.handle(userInfo, reply: nil) }
    }
}
