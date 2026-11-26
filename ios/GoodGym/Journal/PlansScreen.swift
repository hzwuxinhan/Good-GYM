import SwiftUI

struct PlansScreen: View {
    @ObservedObject var store: TrainingStore
    var onStart: (() -> Void)? = nil
    @State private var editing: TrainingPlan?
    @State private var deleting: TrainingPlan?

    var body: some View {
        List {
            if store.plans.isEmpty {
                ContentUnavailableView("还没有训练模板", systemImage: "list.clipboard",
                                       description: Text("保存常练的动作、组次和休息时间，下次一键开始。"))
            }
            ForEach(store.plans) { plan in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(plan.name).font(.headline)
                        Spacer()
                        Menu {
                            Button("编辑模板") { editing = plan }
                            Button("删除模板", role: .destructive) { deleting = plan }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("管理\(plan.name)")
                    }
                    Text(plan.items.map { store.name(for: $0.exerciseID) }.joined(separator: " · "))
                        .font(.subheadline)
                    HStack {
                        Text("\(plan.items.count) 个动作 · \(plan.items.reduce(0) { $0 + $1.sets }) 组")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(store.active == nil ? "开始训练" : "训练进行中") { if store.start(plan: plan) { onStart?() } }
                            .buttonStyle(.bordered).disabled(store.active != nil)
                    }
                    if let cycle = plan.cycle {
                        Text("每 \(cycle.length) 天循环 · \(cycle.trainingOffsets.count) 个训练日")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if !plan.weekdays.isEmpty {
                        Text(plan.weekdays.sorted().map { Self.dayNames[$0 - 1] }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 5)
            }
            Section {
                Button { editing = TrainingPlan(name: "", items: []) } label: {
                    Label("新建模板", systemImage: "plus.circle.fill")
                }
            }
        }
        .navigationTitle("计划")
        .sheet(item: $editing) { plan in JournalPlanEditor(store: store, plan: plan) }
        .confirmationDialog("删除这个训练模板？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            if let plan = deleting {
                Button("删除模板", role: .destructive) { store.deletePlan(plan.id); deleting = nil }
            }
        }
    }

    static let dayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
}

private struct JournalPlanEditor: View {
    @ObservedObject var store: TrainingStore
    @State var plan: TrainingPlan
    private let original: TrainingPlan?
    @State private var picking = false
    @Environment(\.dismiss) private var dismiss

    init(store: TrainingStore, plan: TrainingPlan) {
        self.store = store
        _plan = State(initialValue: plan)
        self.original = store.plans.first { $0.id == plan.id }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("模板") {
                    TextField("模板名称", text: $plan.name)
                    JournalScheduleFields(plan: $plan)
                }
                Section("训练动作") {
                    ForEach($plan.items) { $item in
                        JournalTargetFields(item: $item, name: store.name(for: item.exerciseID))
                    }
                    .onDelete { plan.items.remove(atOffsets: $0) }
                    .onMove { plan.items.move(fromOffsets: $0, toOffset: $1) }
                    Button { picking = true } label: { Label("添加动作", systemImage: "plus") }
                }
                .textCase(nil)
            }
            .navigationTitle("编辑模板").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    EditButton()
                    Button("保存") { if store.upsertPlan(plan, replacing: original) { dismiss() } }
                        .disabled(plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || plan.items.isEmpty)
                }
            }
            .sheet(isPresented: $picking) {
                JournalExercisePicker(store: store, excluded: Set(plan.items.map(\.exerciseID))) { id in
                    plan.items.append(JournalTarget(exerciseID: id))
                    return true
                }
            }
        }
    }
}
