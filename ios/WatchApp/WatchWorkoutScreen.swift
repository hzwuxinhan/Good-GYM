import SwiftUI
import WatchKit

struct WatchWorkoutScreen: View {
    @EnvironmentObject private var store: WatchTrainingStore
    @State private var selectedID = ""
    @State private var reps = 8
    @State private var usesWeight = false
    @State private var weight = 5.0
    @State private var submitted: String?

    private var choices: [WatchExercise] { store.snapshot?.exercises ?? [] }
    private var exercise: WatchExercise? { choices.first { $0.id == selectedID } }

    var body: some View {
        NavigationStack {
            List {
                if let context = store.snapshot, let sessionID = context.sessionID {
                    Section(context.sessionName ?? "当前训练") {
                        if !choices.isEmpty {
                            Picker("动作", selection: $selectedID) {
                                ForEach(choices) { Text($0.name).tag($0.id) }
                            }
                        } else {
                            Text("请在 iPhone 上添加动作。")
                        }
                    }
                    if let exercise {
                        let queued = store.pending.filter {
                            $0.sessionID == sessionID && $0.kind == .recordSet && $0.exerciseID == exercise.id
                        }.count
                        Section {
                            Group {
                                if let target = exercise.targetSets {
                                    Text("已记 \(exercise.completedSets) / \(target) 组")
                                } else { Text("已记 \(exercise.completedSets) 组") }
                            }.foregroundStyle(.secondary)
                            if queued > 0 { Text("另有 \(queued) 组待同步").foregroundStyle(.secondary) }
                            Stepper(value: $reps, in: 1...999) {
                                Text("\(reps) 次").monospacedDigit()
                            }
                            Toggle("填写负重", isOn: $usesWeight)
                            if usesWeight {
                                Stepper(value: $weight, in: 0.5...2_000, step: 0.5) {
                                    Text("\(weight.formatted(.number.precision(.fractionLength(0...2)))) kg").monospacedDigit()
                                }
                            }
                            Button {
                                if store.record(exercise: exercise, reps: reps, weight: usesWeight ? weight : nil) {
                                    WKInterfaceDevice.current().play(.click)
                                    submitted = "\(exercise.name) · \(reps) 次"
                                }
                            } label: {
                                Label("记录一组", systemImage: "checkmark.circle.fill")
                            }.tint(.green)
                            if let submitted { Text("手表已记录 \(submitted)").font(.footnote) }
                        }
                        restSection(for: exercise)
                    }
                } else {
                    Section {
                        Text(store.snapshot == nil ? "打开 iPhone 上的 GoodGym 同步训练。" : "请在 iPhone 上开始训练。")
                    }
                }
                Section("同步") {
                    if !store.pending.isEmpty { Text("\(store.pending.count) 项已保存在手表，等待 iPhone 确认。") }
                    else { Text(store.reachable ? "iPhone 已连接" : "iPhone 暂不可达").foregroundStyle(.secondary) }
                    Button("刷新", systemImage: "arrow.clockwise") { store.retry() }
                    if let notice = store.notice { Text(notice).foregroundStyle(.orange) }
                }
                if !store.declined.isEmpty {
                    Section("未写入 iPhone") {
                        ForEach(store.declined) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(declinedTitle(item.command))
                                Text(item.detail).foregroundStyle(.orange).font(.footnote)
                                Text(item.command.issuedAt, format: .dateTime.month().day().hour().minute())
                                    .font(.footnote).foregroundStyle(.secondary)
                                Button("收起此条") { store.dismissDeclined(item.id) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("训练")
            .onAppear { syncSelection(reset: true) }
            .onChange(of: choices.map(\.id)) { _, _ in syncSelection(reset: false) }
            .onChange(of: store.snapshot?.sessionID) { _, _ in syncSelection(reset: true) }
            .onChange(of: selectedID) { _, _ in draftFromExercise() }
        }
    }

    @ViewBuilder private func restSection(for exercise: WatchExercise) -> some View {
        Section("组间休息") {
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                if let end = store.restDeadline(), end > tick.date {
                    let remaining = Int(ceil(end.timeIntervalSince(tick.date)))
                    VStack(alignment: .leading) {
                        Text(String(format: "%d:%02d", remaining / 60, remaining % 60))
                            .font(.title3.monospacedDigit())
                        Button("结束休息") { _ = store.setRest(until: nil) }
                    }
                } else if exercise.restSeconds > 0 {
                    Button("休息 \(exercise.restSeconds) 秒") {
                        _ = store.setRest(until: Date().addingTimeInterval(Double(exercise.restSeconds)))
                    }
                } else {
                    Text("当前动作未设置休息时间").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func syncSelection(reset: Bool) {
        if reset || !choices.contains(where: { $0.id == selectedID }) {
            let desired = store.snapshot?.selectedExerciseID
            selectedID = choices.first(where: { $0.id == desired })?.id ?? choices.first?.id ?? ""
            draftFromExercise()
        }
    }

    private func draftFromExercise() {
        submitted = nil
        guard let exercise else { return }
        reps = min(999, max(1, exercise.reps))
        if let kg = exercise.weightKg, kg > 0, kg <= 2_000 {
            weight = kg
            usesWeight = true
        } else {
            usesWeight = false
            weight = 5
        }
    }

    private func declinedTitle(_ command: WatchCommand) -> String {
        guard command.kind == .recordSet, let key = command.exerciseID, let reps = command.reps else {
            return "调整休息时间"
        }
        let name = choices.first { $0.id == key }?.name ?? key
        var detail = "\(name) · \(reps) 次"
        if let kg = command.weightKg { detail += " · \(kg.formatted()) kg" }
        return detail
    }
}
