import SwiftUI

struct SyncConflictList: View {
    @ObservedObject var store: TrainingStore
    @State private var decision: Selection?
    @State private var errorMessage: String?

    private struct Selection: Identifiable {
        let issue: JournalSyncIssue
        let local: Bool
        var id: String { issue.id + (local ? "-local" : "-remote") }
    }

    var body: some View {
        List {
            if store.syncConflicts.isEmpty {
                Text("当前没有同步冲突。").foregroundStyle(.secondary)
            }
            ForEach(store.syncConflicts) { item in
                Section {
                    LabeledContent("本机", value: item.local)
                    LabeledContent("云端", value: item.remote)
                    Button("保留本机版本") { decision = Selection(issue: item, local: true) }
                    Button("采用云端版本") { decision = Selection(issue: item, local: false) }
                } header: {
                    Text(item.entityType == "session" ? "训练记录" : item.entityType == "plan" ? "训练模板" : "自建动作")
                }
            }
        }
        .navigationTitle("同步冲突")
        .confirmationDialog("用选定版本解决这项冲突？", isPresented: Binding(get: { decision != nil }, set: { if !$0 { decision = nil } }), presenting: decision) { value in
            Button(value.local ? "保留本机，下次同步到云端" : "用云端版本覆盖本机", role: .destructive) {
                do { try store.resolveSync(value.issue, keepLocal: value.local) }
                catch { errorMessage = error.localizedDescription }
                decision = nil
            }
        }
        .alert("无法解决冲突", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}
