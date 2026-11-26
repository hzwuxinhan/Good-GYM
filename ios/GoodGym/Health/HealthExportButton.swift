import SwiftUI
import HealthKit

@MainActor
struct HealthExportButton: View {
    let session: TrainingSession
    @State private var writing = false
    @State private var reading = false
    @State private var message: String?

    var body: some View {
        if session.endedAt != nil && HKHealthStore.isHealthDataAvailable() {
            Group {
                Button {
                    guard !writing else { return }
                    writing = true
                    Task {
                        defer { writing = false }
                        do {
                            try await HealthWorkoutExporter().save(session)
                            message = "这堂训练已写入苹果健康。"
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                } label: {
                    Label(writing ? "正在写入…" : "写入苹果健康", systemImage: "heart")
                }
                .disabled(writing)
                Button {
                    guard !reading else { return }
                    reading = true
                    Task {
                        defer { reading = false }
                        do {
                            message = try await HealthWorkoutExporter().heartRateSummary(session)
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                } label: {
                    Label(reading ? "正在读取…" : "查看训练时段心率", systemImage: "waveform.path.ecg")
                }
                .disabled(reading)
            }
            .alert("苹果健康", isPresented: Binding(
                get: { message != nil }, set: { if !$0 { message = nil } }
            )) {
                Button("好") { message = nil }
            } message: { Text(message ?? "") }
        }
    }
}

private struct HealthWorkoutExporter {
    private let store = HKHealthStore()

    func heartRateSummary(_ session: TrainingSession) async throws -> String {
        guard let end = session.endedAt, end > session.startedAt,
              let type = HKQuantityType.quantityType(forIdentifier: .heartRate) else {
            throw JournalFailure("这堂训练尚无可查询的完整时段。")
        }
        try await store.requestAuthorization(toShare: [], read: [type])
        let range = HKQuery.predicateForSamples(withStart: session.startedAt, end: end,
                                                options: [.strictStartDate, .strictEndDate])
        let stats: HKStatistics? = try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: range,
                                          options: [.discreteAverage, .discreteMax]) { _, result, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: result) }
            }
            store.execute(query)
        }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        guard let average = stats?.averageQuantity()?.doubleValue(for: bpm),
              let maximum = stats?.maximumQuantity()?.doubleValue(for: bpm) else {
            return "这个训练时段没有可读取的心率记录。"
        }
        return "这堂训练时段，苹果健康记录的平均心率为 \(Int(average.rounded())) 次/分，最高为 \(Int(maximum.rounded())) 次/分。"
    }

    func save(_ session: TrainingSession) async throws {
        guard let end = session.endedAt, end > session.startedAt, !session.sets.isEmpty else {
            throw JournalFailure("只有已完成且有训练组的记录可以写入。")
        }
        let workoutType = HKObjectType.workoutType()
        try await store.requestAuthorization(toShare: [workoutType], read: [])
        guard store.authorizationStatus(for: workoutType) == .sharingAuthorized else {
            throw JournalFailure("如果希望写入，请在苹果健康的访问权限中允许 GoodGym 添加训练。")
        }
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .unknown
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        do {
            try await builder.beginCollection(at: session.startedAt)
            try await builder.addMetadata([
                HKMetadataKeySyncIdentifier: "goodgym.workout." + session.id.uuidString,
                HKMetadataKeySyncVersion: 1
            ])
            try await builder.endCollection(at: end)
            guard try await builder.finishWorkout() != nil else {
                throw JournalFailure("系统没有返回已保存的训练，请检查苹果健康。")
            }
        } catch {
            builder.discardWorkout()
            throw error
        }
    }
}
