import SwiftUI

struct JournalTargetFields: View {
    @Binding var item: JournalTarget
    let name: String

    var body: some View {
        DisclosureGroup(name) {
            Stepper("组数　\(item.sets)", value: $item.sets, in: 1...100)
            Stepper("每组　\(item.reps) 次", value: $item.reps, in: 1...999)
            Stepper("休息　\(item.restSeconds) 秒", value: $item.restSeconds, in: 0...3600, step: 15)
            Toggle("预设外加重量", isOn: Binding(get: { item.weightKg != nil }, set: { item.weightKg = $0 ? 1 : nil }))
            if item.weightKg != nil {
                HStack {
                    Text("合计重量")
                    TextField("kg", value: Binding(get: { item.weightKg ?? 1 }, set: { item.weightKg = $0 }), format: .number)
                        .multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                    Text("kg").foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct JournalScheduleFields: View {
    @Binding var plan: TrainingPlan
    @State private var from = Date()
    @State private var to = Date().addingTimeInterval(86400)

    private var cycle: Binding<JournalCycle> {
        Binding(get: { plan.cycle ?? JournalCycle() }, set: { plan.cycle = $0 })
    }

    var body: some View {
        DisclosureGroup("安排训练日") {
            Picker("排程方式", selection: Binding(get: { plan.cycle != nil }, set: { plan.cycle = $0 ? JournalCycle() : nil })) {
                Text("每周").tag(false)
                Text("自定周期").tag(true)
            }
            .pickerStyle(.segmented)
            if let value = plan.cycle {
                DatePicker("周期起点", selection: cycle.start, displayedComponents: .date)
                Stepper("每 \(value.length) 天循环", value: Binding(get: { value.length }, set: { length in
                    var updated = value
                    updated.length = length
                    updated.trainingOffsets = updated.trainingOffsets.filter { $0 < length }
                    plan.cycle = updated
                }), in: 2...28)
                if (2...28).contains(value.length) {
                    ForEach(0..<value.length, id: \.self) { index in
                        Toggle("第 \(index + 1) 天", isOn: Binding(get: { value.trainingOffsets.contains(index) }, set: { chosen in
                            var offsets = cycle.wrappedValue.trainingOffsets.filter { $0 != index }
                            if chosen { offsets.append(index) }
                            cycle.trainingOffsets.wrappedValue = offsets.sorted()
                        }))
                    }
                }
            } else {
                ForEach(1...7, id: \.self) { weekday in
                    Toggle(PlansScreen.dayNames[weekday - 1], isOn: Binding(get: { plan.weekdays.contains(weekday) }, set: { chosen in
                        plan.weekdays.removeAll { $0 == weekday }
                        if chosen { plan.weekdays.append(weekday) }
                    }))
                }
            }
        }
        DisclosureGroup("临时调休") {
            ForEach(plan.movedDates ?? []) { change in
                HStack {
                    Text("\(change.from) → \(change.to)").font(.caption)
                    Spacer()
                    Button { plan.movedDates?.removeAll { $0.id == change.id } } label: { Label("撤销", systemImage: "arrow.uturn.backward") }
                        .buttonStyle(.borderless)
                }
            }
            DatePicker("从训练日", selection: $from, displayedComponents: .date)
            DatePicker("改到", selection: $to, displayedComponents: .date)
            Button("添加本次调休") {
                let left = TrainingPlan.dayKey(from), right = TrainingPlan.dayKey(to)
                var moves = plan.movedDates ?? []
                if let chained = moves.firstIndex(where: { $0.to == left }) {
                    moves[chained].to = right
                } else {
                    moves.append(.init(from: left, to: right))
                }
                plan.movedDates = moves.filter { $0.from != $0.to }
            }
            .disabled(!plan.occurs(on: from) || plan.occurs(on: to))
        }
    }
}

struct JournalSessionTargetsEditor: View {
    @ObservedObject var store: TrainingStore
    let session: TrainingSession
    @State private var targets: [JournalTarget]
    @State private var picking = false
    @Environment(\.dismiss) private var dismiss

    init(store: TrainingStore, session: TrainingSession) {
        self.store = store
        self.session = session
        _targets = State(initialValue: session.targets)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach($targets) { $item in
                        JournalTargetFields(item: $item, name: store.name(for: item.exerciseID))
                            .deleteDisabled(session.sets.contains { $0.exerciseID == item.exerciseID })
                    }
                    .onDelete { targets.remove(atOffsets: $0) }
                    .onMove { targets.move(fromOffsets: $0, toOffset: $1) }
                    Button { picking = true } label: { Label("添加或替换动作", systemImage: "plus") }
                } footer: {
                    Text("调整只应用于本堂训练。可以移除未开练的动作，已记录的组会保留。")
                }
            }
            .navigationTitle("本堂安排")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    EditButton()
                    Button("保存") {
                        if store.updateSessionTargets(targets, in: session.id, replacing: session.targets) { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $picking) {
                JournalExercisePicker(store: store, excluded: Set(targets.map(\.exerciseID))) { id in
                    targets.append(.init(exerciseID: id))
                    return true
                }
            }
        }
    }
}
