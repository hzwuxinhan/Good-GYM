import Combine
import Foundation
import WatchConnectivity

struct WatchDeclined: Codable, Identifiable {
    let command: WatchCommand
    let detail: String
    var id: UUID { command.id }
}

@MainActor
final class WatchTrainingStore: NSObject, ObservableObject {
    private struct Archive: Codable {
        var snapshot: WatchProjection?
        var pending: [WatchCommand] = []
        var declined: [WatchDeclined] = []
    }

    @Published private var archive = Archive()
    @Published private(set) var reachable = false
    @Published private(set) var notice: String?
    private var archiveURL: URL?
    private var failedLoad = false
    private var retryScheduled = false
    private var lastTransmission: (UUID, Date)?
    private var link: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    var snapshot: WatchProjection? { archive.snapshot }
    var pending: [WatchCommand] { archive.pending }
    var declined: [WatchDeclined] { archive.declined }

    override init() {
        super.init()
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
            let url = base.appendingPathComponent("goodgym-watch-v1.json")
            if FileManager.default.fileExists(atPath: url.path) {
                archive = try WatchWire.unpack(Archive.self, Data(contentsOf: url))
            }
            archiveURL = url
        } catch {
            failedLoad = true
            notice = "无法读取手表本地记录，请检查存储后重新打开。"
        }
    }

    func activate() {
        guard let link else { notice = "当前设备无法使用手表同步。"; return }
        if link.delegate == nil { link.delegate = self }
        if link.activationState != .activated { link.activate() }
        else { activated() }
    }

    func retry() {
        lastTransmission = nil
        activate()
    }

    private func activated() {
        guard let link, link.activationState == .activated else { return }
        reachable = link.isReachable
        ingest(link.receivedApplicationContext)
        refresh()
        transmit()
    }

    private func refresh() {
        guard let link, link.isReachable else { return }
        link.sendMessage(["refresh": true], replyHandler: { [weak self] reply in
            Task { @MainActor in self?.ingest(reply) }
        }, errorHandler: nil)
    }

    private func persist(_ updated: Archive) -> Bool {
        guard !failedLoad, let archiveURL else { return false }
        do {
            try WatchWire.pack(updated).write(to: archiveURL, options: [.atomic])
            archive = updated
            return true
        } catch {
            notice = "手表存储写入失败，请检查可用空间。"
            return false
        }
    }

    @discardableResult
    func record(exercise: WatchExercise, reps: Int, weight: Double?) -> Bool {
        guard let context = snapshot, let sessionID = context.sessionID,
              context.exercises.contains(where: { $0.id == exercise.id }),
              (1...999).contains(reps), weight.map({ $0.isFinite && $0 > 0 && $0 <= 2_000 }) ?? true else {
            notice = "请核对当前动作、次数和重量。"
            return false
        }
        return enqueue(WatchCommand(version: 1, id: UUID(), sessionID: sessionID, kind: .recordSet,
                                    issuedAt: Date(), exerciseID: exercise.id, reps: reps, weightKg: weight))
    }

    @discardableResult
    func setRest(until deadline: Date?) -> Bool {
        guard let sessionID = snapshot?.sessionID else { return false }
        return enqueue(WatchCommand(version: 1, id: UUID(), sessionID: sessionID, kind: .setRest,
                                    issuedAt: Date(), restUntil: deadline))
    }

    func restDeadline() -> Date? {
        guard let context = snapshot, let id = context.sessionID else { return nil }
        var deadline = context.restUntil
        for command in pending where command.sessionID == id {
            switch command.kind {
            case .setRest:
                deadline = command.restUntil
            case .recordSet:
                if let exercise = context.exercises.first(where: { $0.id == command.exerciseID }) {
                    deadline = exercise.restSeconds > 0
                        ? command.issuedAt.addingTimeInterval(Double(exercise.restSeconds)) : nil
                }
            }
        }
        return deadline
    }

    func dismissDeclined(_ id: UUID) {
        var updated = archive
        updated.declined.removeAll { $0.id == id }
        _ = persist(updated)
    }

    private func enqueue(_ command: WatchCommand) -> Bool {
        var updated = archive
        updated.pending.append(command)
        guard persist(updated) else { return false }
        notice = nil
        transmit()
        return true
    }

    private func ingest(_ packet: [String: Any]) {
        var updated = archive
        var changed = false
        var receipts: [WatchReceipt] = []
        if let data = packet["context"] as? Data, let context = try? WatchWire.unpack(WatchProjection.self, data),
           context.version == 1 {
            if updated.snapshot.map({ $0.updatedAt < context.updatedAt }) ?? true {
                updated.snapshot = context
                changed = true
            }
            receipts.append(contentsOf: context.receipts)
        }
        if let data = packet["receipt"] as? Data,
           let receipt = try? WatchWire.unpack(WatchReceipt.self, data) { receipts.append(receipt) }
        var resolved = Set<UUID>()
        for receipt in receipts {
            guard let i = updated.pending.firstIndex(where: { $0.id == receipt.id }) else { continue }
            let command = updated.pending.remove(at: i)
            if !receipt.accepted {
                updated.declined.append(WatchDeclined(command: command, detail: receipt.detail ?? "iPhone 未接受此操作。"))
            }
            resolved.insert(receipt.id)
            changed = true
        }
        guard changed, persist(updated) else { return }
        if !resolved.isEmpty {
            for transfer in link?.outstandingUserInfoTransfers ?? [] {
                if let id = Self.commandID(in: transfer.userInfo), resolved.contains(id) { transfer.cancel() }
            }
            if let id = lastTransmission?.0, resolved.contains(id) { lastTransmission = nil }
            if packet["context"] == nil { refresh() }
        }
        transmit()
    }

    private static func commandID(in payload: [String: Any]) -> UUID? {
        guard let bytes = payload["command"] as? Data else { return nil }
        return (try? WatchWire.unpack(WatchCommand.self, bytes))?.id
    }

    private func transmit() {
        guard let command = pending.first, let session = link, session.activationState == .activated,
              let data = try? WatchWire.pack(command) else { return }
        if !retryScheduled {
            retryScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                self?.retryScheduled = false
                self?.transmit()
            }
        }
        if let (id, last) = lastTransmission, id == command.id, Date().timeIntervalSince(last) < 15 { return }
        lastTransmission = (command.id, Date())
        let payload = ["command": data]
        // The phone applies UUIDs idempotently. Keep our copy until a terminal phone receipt arrives.
        if !session.outstandingUserInfoTransfers.contains(where: { Self.commandID(in: $0.userInfo) == command.id }) {
            session.transferUserInfo(payload)
        }
        if session.isReachable {
            session.sendMessage(payload, replyHandler: { [weak self] reply in
                Task { @MainActor in self?.ingest(reply) }
            }, errorHandler: nil)
        }
    }
}

extension WatchTrainingStore: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in
            if activationState == .activated { self.activated() }
            else { self.notice = "手表同步暂时不可用，可稍后重试。" }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.activated() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.ingest(applicationContext) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        Task { @MainActor in self.ingest(userInfo) }
    }
}
