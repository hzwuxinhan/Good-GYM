import SwiftUI

struct JournalSetEditor: View {
    @ObservedObject var store: TrainingStore
    let sessionID: UUID
    private let original: JournalSet?
    @State private var entry: JournalSet
    @State private var timed: Bool
    @State private var kilograms: String
    @State private var seconds: Int
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss

    init(store: TrainingStore, sessionID: UUID, initial: JournalSet) {
        self.store = store
        self.sessionID = sessionID
        self.original = store.sessions.first { $0.id == sessionID }?.sets.first { $0.id == initial.id }
        _entry = State(initialValue: initial)
        _timed = State(initialValue: initial.seconds != nil)
        _seconds = State(initialValue: initial.seconds ?? 30)
        _kilograms = State(initialValue: initial.weightKg.map { String($0) } ?? "")
    }

    private var existing: Bool {
        store.sessions.first(where: { $0.id == sessionID })?.sets.contains(where: { $0.id == entry.id }) == true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(store.name(for: entry.exerciseID)) {
                    Picker("计量", selection: $timed) {
                        Text("次数").tag(false); Text("时长").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if timed {
                        Stepper("\(seconds) 秒", value: $seconds, in: 1...86400)
                    } else {
                        Stepper("\(entry.reps) 次", value: $entry.reps, in: 1...999)
                    }
                    Picker("负重方式", selection: $entry.load) {
                        ForEach(JournalLoad.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if entry.load == .external || entry.load == .assisted {
                        HStack {
                            Text(entry.load == .assisted ? "辅助重量" : "合计外加重量")
                            TextField("0", text: $kilograms).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            Text("kg").foregroundStyle(.secondary)
                        }
                    }
                }
                Section("组详情") {
                    Picker("类型", selection: $entry.kind) {
                        ForEach(JournalSetKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("侧别", selection: $entry.side) {
                        ForEach(JournalSide.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("还能完成几次", selection: $entry.rir) {
                        Text("未记录").tag(nil as Int?)
                        ForEach(0...10, id: \.self) { Text("\($0) 次").tag(Optional($0)) }
                    }
                    TextField("超级组名称（可选）", text: $entry.superset)
                    TextField("备注", text: $entry.note, axis: .vertical)
                }
                if let observation = entry.observation {
                    Section("相机观测") {
                        LabeledContent("镜头计数", value: "\(observation.cameraReps ?? observation.reps) 次")
                        if let manual = observation.manualReps, manual > 0 {
                            LabeledContent("现场手动补记", value: "\(manual) 次")
                        }
                        LabeledContent("可用画面", value: "\(observation.observableFrames) / \(observation.sampledFrames) 帧")
                        LabeledContent("来源", value: observation.source)
                        ForEach(Array(observation.modelCues.enumerated()), id: \.offset) { item in
                            Text(item.element)
                        }
                        if let cadence = observation.cadence, !cadence.isEmpty {
                            DisclosureGroup("逐次节奏") {
                                ForEach(Array(cadence.enumerated()), id: \.offset) { row in
                                    Text(row.element.summary).font(.subheadline)
                                }
                            }
                        }
                        if entry.lastEditedAt != nil { Text("此组含手动修订").foregroundStyle(.secondary) }
                    }
                }
                if existing {
                    Button("删除这组", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle(existing ? "编辑训练组" : "记录这一组").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        entry.seconds = timed ? seconds : nil
                        entry.reps = timed ? 0 : max(1, entry.reps)
                        entry.weightKg = entry.load == .external || entry.load == .assisted ? Double(kilograms.replacingOccurrences(of: ",", with: ".")) : nil
                        if store.saveSet(entry, in: sessionID, replacing: original) { dismiss() }
                    }
                }
            }
            .confirmationDialog("删除这组训练记录？", isPresented: $confirmDelete) {
                Button("删除", role: .destructive) { if store.deleteSet(entry.id, in: sessionID) { dismiss() } }
            }
        }
    }
}
