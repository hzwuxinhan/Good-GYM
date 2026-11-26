import SwiftUI
import Charts
import UniformTypeIdentifiers

struct HistoryScreen: View {
    @ObservedObject var store: TrainingStore
    @State private var exporting = false
    @State private var document: JournalExport?
    @State private var period = 7
    @State private var filteringDay = false
    @State private var day = Date()

    private var recent: [TrainingSession] {
        guard let start = Calendar.current.date(byAdding: .day, value: 1 - period,
                                                 to: Calendar.current.startOfDay(for: Date())) else { return [] }
        return store.history.filter { $0.trainingDay >= start }
    }

    private var dayTotals: [(day: Date, sets: Int)] {
        guard !recent.isEmpty else { return [] }
        let dates = Dictionary(grouping: recent, by: \.trainingDay)
        let today = Calendar.current.startOfDay(for: Date())
        return (0..<period).reversed().compactMap { offset in
            guard let day = Calendar.current.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return (day, dates[day, default: []].reduce(0) { $0 + $1.sets.count })
        }
    }

    private var groups: [(name: String, sets: Int)] {
        let labels = ["squat": "腿部", "pullup": "背部", "pushup": "胸部", "lateral_raise": "肩部",
                      "overhead_press": "肩部", "bicep_curl": "手臂", "situp": "核心", "leg_raise": "核心",
                      "knee_raise": "核心", "crunch": "核心"]
        let grouped = Dictionary(grouping: recent.flatMap(\.sets).filter { $0.kind != .warmup }) { labels[$0.exerciseID] ?? "其他" }
        return grouped.map { ($0.key, $0.value.count) }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
    }

    private var visibleHistory: [TrainingSession] {
        filteringDay ? store.history.filter { Calendar.current.isDate($0.trainingDay, inSameDayAs: day) } : store.history
    }

    var body: some View {
        List {
            Section {
                Picker("近几天", selection: $period) {
                    Text("7 天").tag(7); Text("30 天").tag(30); Text("90 天").tag(90)
                }
                .pickerStyle(.segmented)
                HStack {
                    metric("训练", "\(recent.count) 次")
                    Spacer()
                    metric("工作组", "\(recent.flatMap(\.sets).filter { $0.kind != .warmup }.count) 组")
                    Spacer()
                    metric("已记外加容量", "\(JournalSet.weightText(recent.reduce(0) { $0 + $1.volumeKg })) kg")
                }
                .padding(.vertical, 5)
            }
            if !dayTotals.isEmpty {
                Section("每日完成组数") {
                    Chart(dayTotals, id: \.day) { item in
                        BarMark(x: .value("训练日", item.day, unit: .day), y: .value("组", item.sets))
                    }
                    .frame(height: 115)
                }
            }
            if !groups.isEmpty {
                Section("各部位工作组") {
                    ForEach(groups, id: \.name) { group in
                        LabeledContent(group.name, value: "\(group.sets) 组")
                    }
                }
            }
            Section("训练日历") {
                Toggle("按日期查看", isOn: $filteringDay)
                if filteringDay {
                    TrainingCalendar(selected: $day, trainingDays: store.history.map(\.trainingDay))
                }
            }
            Section("训练记录") {
                if store.history.isEmpty {
                    ContentUnavailableView("还没有完成的训练", systemImage: "calendar",
                                           description: Text("完成一堂训练后，可在这里查看每一组和相机观测。"))
                }
                if filteringDay && visibleHistory.isEmpty && !store.history.isEmpty {
                    Text("这一天没有训练记录。").foregroundStyle(.secondary)
                }
                ForEach(visibleHistory) { session in
                    NavigationLink {
                        JournalSessionDetail(store: store, sessionID: session.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(session.name).font(.headline)
                                Spacer()
                                Text("\(session.sets.count) 组").font(.caption)
                            }
                            Text(session.startedAt, format: .dateTime.year().month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !store.history.isEmpty {
                Section("动作纪录") {
                    ForEach(store.catalog.filter { ex in store.history.contains { $0.sets.contains { $0.exerciseID == ex.id } } }) { exercise in
                        NavigationLink(exercise.name) {
                            JournalExerciseHistory(store: store, exercise: exercise)
                        }
                    }
                }
            }
        }
        .navigationTitle("记录")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    do {
                        document = try JournalExport(data: store.exportJSON())
                        exporting = true
                    } catch { store.errorMessage = error.localizedDescription }
                } label: { Label("导出训练日志", systemImage: "square.and.arrow.up") }
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "GoodGym-训练日志") { result in
            if case .failure(let error) = result { store.errorMessage = error.localizedDescription }
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct JournalExport: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let raw = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = raw
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct JournalSessionDetail: View {
    @ObservedObject var store: TrainingStore
    let sessionID: UUID
    @State private var edit: JournalSet?
    @State private var delete = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let session = store.sessions.first(where: { $0.id == sessionID }) {
            List {
                Section {
                    LabeledContent("开始时间") { Text(session.startedAt, format: .dateTime.month().day().hour().minute()) }
                    if let end = session.endedAt {
                        LabeledContent("训练时长", value: "\(max(1, Int(end.timeIntervalSince(session.startedAt) / 60))) 分钟")
                    }
                    LabeledContent("已记外加容量", value: "\(JournalSet.weightText(session.volumeKg)) kg")
                }
                ForEach(session.targets) { target in
                    let sets = session.sets.filter { $0.exerciseID == target.exerciseID }
                    if !sets.isEmpty {
                        Section(store.name(for: target.exerciseID)) {
                            ForEach(sets) { entry in
                                Button { edit = entry } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(entry.kind.rawValue)
                                            Spacer()
                                            Text(entry.summary).foregroundStyle(.secondary)
                                        }
                                        if entry.observation != nil {
                                            Label("相机观测", systemImage: "camera").font(.caption)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Section { HealthExportButton(session: session) }
                Button("删除本堂训练", role: .destructive) { delete = true }
            }
            .navigationTitle(session.name)
            .sheet(item: $edit) { JournalSetEditor(store: store, sessionID: sessionID, initial: $0) }
            .confirmationDialog("删除这堂训练及所有训练组？", isPresented: $delete) {
                Button("删除记录", role: .destructive) { if store.deleteSession(sessionID) { dismiss() } }
            }
        }
    }
}

private struct JournalExerciseHistory: View {
    @ObservedObject var store: TrainingStore
    let exercise: JournalExercise

    private var entries: [JournalSet] {
        store.history.flatMap(\.sets).filter { $0.exerciseID == exercise.id }
    }

    var body: some View {
        List {
            ForEach(JournalSide.allCases, id: \.self) { side in
                let sideSets = entries.filter { $0.side == side }
                if !sideSets.isEmpty {
                    Section("\(side.rawValue)纪录") {
                        LabeledContent("已完成", value: "\(sideSets.count) 组")
                        if let maxReps = sideSets.filter({ $0.seconds == nil && $0.load == .bodyweight }).map(\.reps).max() {
                            LabeledContent("徒手单组最多次数", value: "\(maxReps) 次")
                        }
                        if let weight = sideSets.filter({ $0.load == .external }).compactMap(\.weightKg).max() {
                            LabeledContent("最大外加重量", value: "\(JournalSet.weightText(weight)) kg")
                        }
                        if let hold = sideSets.compactMap(\.seconds).max() {
                            LabeledContent("最长保持", value: "\(hold) 秒")
                        }
                    }
                }
            }
            ForEach(store.history) { session in
                let matching = session.sets.filter { $0.exerciseID == exercise.id }
                if !matching.isEmpty {
                    Section(session.startedAt.formatted(date: .abbreviated, time: .omitted)) {
                        ForEach(matching) { entry in
                            LabeledContent(entry.kind.rawValue, value: entry.summary)
                        }
                    }
                }
            }
        }
        .navigationTitle(exercise.name)
    }
}
