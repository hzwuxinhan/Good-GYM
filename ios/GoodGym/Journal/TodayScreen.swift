import SwiftUI

struct TodayScreen: View {
    @ObservedObject var store: TrainingStore
    let onCamera: (String) -> Void
    @State private var editor: JournalSet?
    @State private var pickingExercise = false
    @State private var discard = false
    @State private var editingTargets: TrainingSession?

    var body: some View {
        List {
            if let session = store.active {
                if store.openSessions.count > 1 {
                    Section("选择未完成训练") {
                        Picker("当前训练", selection: Binding(get: { session.id }, set: { store.resume($0) })) {
                            ForEach(store.openSessions) { other in
                                Text("\(other.name) · \(other.startedAt, format: .dateTime.day().hour().minute())").tag(other.id)
                            }
                        }
                    }
                }
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(session.name).font(.title.bold())
                        HStack {
                            Label("\(session.sets.count) 组", systemImage: "checkmark.circle")
                            Spacer()
                            Text("开始于 \(session.startedAt, format: .dateTime.hour().minute())")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    if let until = session.restUntil {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let remaining = Int(ceil(until.timeIntervalSince(context.date)))
                            if remaining > 0 {
                                HStack {
                                    Label("组间休息 \(remaining / 60):\(String(format: "%02d", remaining % 60))", systemImage: "timer")
                                        .monospacedDigit()
                                    Spacer()
                                    Button("跳过") { store.stopRest() }.buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
                ForEach(session.targets) { target in
                    Section {
                        let sets = session.sets.filter { $0.exerciseID == target.exerciseID }
                        ForEach(Array(sets.enumerated()), id: \.element.id) { index, entry in
                            Button { editor = entry } label: {
                                HStack {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                                    Text("第 \(index + 1) 组")
                                    Spacer()
                                    Text(entry.summary).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        if let next = session.nextDraft, next.exerciseID == target.exerciseID {
                            Label("下一组已调整为 \(next.reps) 次" + (next.weightKg.map { " · \(JournalSet.weightText($0)) kg" } ?? ""), systemImage: "arrow.right.circle")
                                .font(.subheadline)
                            Button("撤回下一组调整") { store.withdrawNextDraft() }.font(.footnote)
                        }
                        HStack {
                            Button {
                                editor = store.newSet(exerciseID: target.exerciseID, session: session)
                            } label: { Label("记一组", systemImage: "plus") }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("log-set-" + target.exerciseID)
                            if WorkoutRepCounter.rules[target.exerciseID] != nil {
                                Button { onCamera(target.exerciseID) } label: { Label("开相机", systemImage: "camera") }
                                    .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 2)
                    } header: {
                        HStack {
                            Text(store.name(for: target.exerciseID))
                            Spacer()
                            Text("\(target.sets) 组 × \(target.reps) 次")
                        }
                    }
                }
                Section {
                    Button { pickingExercise = true } label: { Label("添加动作", systemImage: "plus.circle") }
                    if !session.targets.isEmpty {
                        Button { editingTargets = session } label: { Label("调整本堂安排", systemImage: "slider.horizontal.3") }
                    }
                    if session.sets.isEmpty {
                        Button("放弃空训练", role: .destructive) { discard = true }
                    } else {
                        Button("完成训练") { store.finish() }.fontWeight(.semibold)
                            .accessibilityIdentifier("finish-session")
                    }
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(Date.now, format: .dateTime.month(.wide).day().weekday(.wide))
                            .font(.subheadline).foregroundStyle(.secondary)
                        Text("今天练什么？").font(.largeTitle.bold())
                        Button {
                            if store.start() { pickingExercise = true }
                        } label: { Label("开始自由训练", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .accessibilityIdentifier("start-session")
                    }
                    .padding(.vertical, 9)
                }
                if !store.plans.isEmpty {
                    Section(store.todayPlans.isEmpty ? "从模板开始" : "今日计划") {
                        ForEach(store.todayPlans.isEmpty ? store.plans : store.todayPlans) { plan in
                            Button { store.start(plan: plan) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(plan.name).font(.headline)
                                        Text("\(plan.items.count) 个动作 · \(plan.items.reduce(0) { $0 + $1.sets }) 组")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "play.circle").font(.title2)
                                }
                            }
                        }
                    }
                }
                if let previous = store.history.first {
                    Section("最近一次") {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(previous.name).font(.headline)
                                Text("\(previous.startedAt, format: .dateTime.month().day()) · \(previous.sets.count) 组")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("再练一次") { store.repeatSession(previous) }.buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
        .navigationTitle("今天")
        .sheet(item: $editor) { entry in
            if let session = store.active {
                JournalSetEditor(store: store, sessionID: session.id, initial: entry)
            }
        }
        .sheet(item: $editingTargets) { JournalSessionTargetsEditor(store: store, session: $0) }
        .sheet(isPresented: $pickingExercise) {
            JournalExercisePicker(store: store) { store.addExercise($0) }
        }
        .confirmationDialog("放弃这次空训练？", isPresented: $discard) {
            if let active = store.active {
                Button("放弃训练", role: .destructive) { store.deleteSession(active.id) }
            }
        }
    }
}

struct JournalExercisePicker: View {
    @ObservedObject var store: TrainingStore
    var excluded: Set<String> = []
    let select: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.catalog.filter { !excluded.contains($0.id) && (query.isEmpty || $0.name.localizedStandardContains(query)) }) { ex in
                    Button(ex.name) { if select(ex.id) { dismiss() } }
                        .accessibilityIdentifier("choose-exercise-" + ex.id)
                }
                let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty && !store.catalog.contains(where: { $0.name == name }) {
                    Button {
                        if let id = store.addCustomExercise(name: name), select(id) { dismiss() }
                    } label: { Label("新建「\(name)」", systemImage: "plus") }
                }
            }
            .searchable(text: $query, prompt: "搜索或新建动作").navigationTitle("选择动作")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
