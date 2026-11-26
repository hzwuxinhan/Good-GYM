import SwiftUI

private struct CoachMessage: Identifiable {
    let id: UUID
    let question: String
    let reply: CoachReply
    let received: Date
    var local = false
}

private struct CoachSubmission: Identifiable {
    let id = UUID()
    let connection: CoachConnection
    let question: String
    let evidence: [CoachEvidence]
    let history: [CoachExchange]
}

struct CoachScreen: View {
    let evidence: [CoachEvidence]
    var onConfirm: ((CoachProposal) -> Bool)? = nil

    @AppStorage("coach.cloudEnabled") private var cloudEnabled = false
    @State private var connection: CoachConnection?
    @State private var selected = Set<String>()
    @State private var stepText = ""
    @State private var question = ""
    @State private var messages: [CoachMessage] = []
    @State private var submission: CoachSubmission?
    @State private var showingSettings = false
    @State private var note: String?
    @State private var accepted = Set<UUID>()

    private var available: [CoachEvidence] { Array(evidence.prefix(12)) }
    private var chosen: [CoachEvidence] {
        var rows = available.filter { selected.contains($0.id) }
        if rows.count == 1, rows[0].weightKg != nil, !stepText.isEmpty {
            rows[0].equipmentStepKg = Double(stepText.replacingOccurrences(of: ",", with: "."))
        }
        return rows
    }

    var body: some View {
        List {
            Section {
                Button { showingSettings = true } label: {
                    HStack {
                        Label(cloudEnabled && connection != nil ? "云端教练已启用" : "启用云端教练",
                              systemImage: "bubble.left.and.bubble.right")
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                }
            }
            Section {
                if available.isEmpty {
                    Text("完成一组训练后，可以在这里选择记录。").foregroundStyle(.secondary)
                } else {
                    ForEach(available) { row in
                        Button {
                            if !selected.insert(row.id).inserted { selected.remove(row.id) }
                            stepText = ""
                            resetDialogue()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.summary).foregroundStyle(.primary)
                                    if let observation = row.observation {
                                        Text(observation.summary).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(row.id) ? Color.accentColor : Color.secondary)
                            }
                        }
                        .accessibilityValue(selected.contains(row.id) ? "已选择" : "未选择")
                    }
                }
            } header: { Text("本机训练记录") } footer: {
                Text("只分享勾选的组。更改选择会清空本次对话。")
            }
            if !messages.isEmpty {
                Section("本次对话") {
                    ForEach(messages) { message in
                        VStack(alignment: .leading, spacing: 9) {
                            Text(message.question).font(.headline)
                            if message.local { Text("本机摘要").font(.caption).foregroundStyle(.secondary) }
                            Text(message.reply.answer).textSelection(.enabled)
                            if !message.reply.evidenceIDs.isEmpty {
                                let cites = chosen.filter { message.reply.evidenceIDs.contains($0.id) }.map(\.summary)
                                Text("引用 · " + cites.joined(separator: " / ")).font(.footnote).foregroundStyle(.secondary)
                            }
                            if let proposal = message.reply.proposal, onConfirm != nil {
                                Text("下一组建议 · " + proposal.summary).font(.callout)
                                Button(accepted.contains(message.id) ? "已加入下一组" : "确认加入下一组") {
                                    confirm(proposal, message: message)
                                }.buttonStyle(.bordered).disabled(accepted.contains(message.id))
                            }
                        }.padding(.vertical, 4)
                    }
                    Button("清空对话", role: .destructive) { resetDialogue() }
                }
            }
            Section {
                if chosen.count == 1, chosen.first?.weightKg != nil {
                    TextField("器械最小调重档位（kg，可选）", text: $stepText)
                        .keyboardType(.decimalPad)
                        .onChange(of: stepText) { _, _ in resetDialogue() }
                }
                TextField("想和教练讨论什么？", text: $question, axis: .vertical)
                    .lineLimit(2...5)
                    .onChange(of: question) { _, value in
                        if value.count > 500 { question = String(value.prefix(500)) }
                    }
                if submission != nil {
                    HStack { ProgressView(); Text("教练正在回答"); Spacer(); Button("取消") { submission = nil } }
                } else {
                    Button { submit() } label: {
                        Label(cloudEnabled && connection != nil ? "发送问题" : "查看本机摘要",
                              systemImage: cloudEnabled && connection != nil ? "arrow.up.circle.fill" : "list.bullet.rectangle")
                    }
                        .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                                  (cloudEnabled && connection != nil || chosen.isEmpty))
                }
                if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
            } footer: {
                if let connection, cloudEnabled {
                    Text("发送给 \(connection.provider.provider) · \(connection.provider.model)，包括勾选组、本次问题和最近三轮对话。")
                } else {
                    Text("未启用云端时，训练摘要保留在本机。")
                }
            }
        }
        .navigationTitle("教练")
        .task { if cloudEnabled { connection = CoachClient.credential.load() } }
        .task(id: submission?.id) {
            guard let pending = submission else { return }
            do {
                let result = try await CoachClient.turn(connection: pending.connection, question: pending.question,
                                                        evidence: pending.evidence, history: pending.history)
                guard !Task.isCancelled, submission?.id == pending.id, cloudEnabled else { return }
                messages.append(CoachMessage(id: pending.id, question: pending.question, reply: result, received: Date()))
                question = ""
                submission = nil
            } catch {
                guard !Task.isCancelled, submission?.id == pending.id else { return }
                addLocalSummary(pending.question, rows: pending.evidence)
                note = (error as? CoachError)?.errorDescription ?? CoachError.unavailable.errorDescription
                submission = nil
            }
        }
        .onDisappear { submission = nil }
        .onChange(of: available) { old, new in
            if old != new {
                selected.formIntersection(Set(new.map(\.id)))
                resetDialogue()
            }
        }
        .sheet(isPresented: $showingSettings) {
            CoachConnectionSheet(current: cloudEnabled ? connection : nil) { updated in
                resetDialogue()
                cloudEnabled = updated != nil
                connection = updated
            }
        }
    }

    private func resetDialogue() {
        submission = nil
        messages.removeAll()
        accepted.removeAll()
        note = nil
    }

    private func submit() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 500, submission == nil else { return }
        guard cloudEnabled, let connection else {
            addLocalSummary(text.isEmpty ? "勾选的训练组" : text, rows: chosen)
            question = ""
            return
        }
        guard !text.isEmpty else { return }
        if !stepText.isEmpty, chosen.count == 1, chosen.first?.weightKg != nil {
            guard let step = chosen.first?.equipmentStepKg, step.isFinite, (0.01...100).contains(step) else {
                note = "请检查器械档位，或留空让教练先讨论组次。"
                return
            }
        }
        note = nil
        submission = CoachSubmission(connection: connection, question: text, evidence: chosen,
                                     history: messages.filter { !$0.local }.suffix(3).map {
                                         CoachExchange(question: $0.question, answer: $0.reply.answer)
                                     })
    }

    private func addLocalSummary(_ text: String, rows: [CoachEvidence]) {
        let facts = rows.map { row in
            [row.summary, row.observation?.summary].compactMap { $0 }.joined(separator: "\n")
        }
        let summary = facts.isEmpty ? "选择本机训练记录后，可以在这里回看完成的组次。" : facts.joined(separator: "\n")
        let reply = CoachReply(answer: summary, evidenceIDs: rows.map(\.id), proposal: nil)
        messages.append(CoachMessage(id: UUID(), question: text, reply: reply, received: Date(), local: true))
    }

    private func confirm(_ proposal: CoachProposal, message: CoachMessage) {
        guard Date().timeIntervalSince(message.received) < 300, chosen.contains(where: proposal.matches),
              let onConfirm, onConfirm(proposal) else {
            note = "训练记录或下一组已变更，请根据当前记录重新提问。"
            return
        }
        accepted.insert(message.id)
    }
}

private struct CoachConnectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let current: CoachConnection?
    let update: (CoachConnection?) -> Void
    @State private var base: String
    @State private var token: String
    @State private var verified: CoachConnection?
    @State private var attempt: UUID?
    @State private var problem: String?

    init(current: CoachConnection?, update: @escaping (CoachConnection?) -> Void) {
        self.current = current
        self.update = update
        _base = State(initialValue: current?.base.absoluteString ?? "")
        _token = State(initialValue: current?.token ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("研究服务连接") {
                    TextField("HTTPS 服务地址", text: $base)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("服务访问令牌", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button { attempt = UUID() } label: {
                        if attempt != nil { ProgressView() } else { Text("验证连接和接收方") }
                    }.disabled(attempt != nil || base.isEmpty || token.isEmpty)
                }
                if let verified {
                    Section("数据接收方") {
                        LabeledContent("研究服务", value: verified.base.host ?? "")
                        LabeledContent("模型服务", value: verified.provider.provider)
                        LabeledContent("模型", value: verified.provider.model)
                        Text("发送问题时，研究服务会转发问题、最近三轮对话和勾选的训练组。摄像头画面、骨架与其他健康记录保留在本机。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("同意并启用") {
                            do {
                                try CoachClient.credential.save(verified)
                                update(verified)
                                dismiss()
                            } catch {
                                problem = error.localizedDescription
                            }
                        }
                    }
                }
                if current != nil {
                    Button("关闭云教练并移除令牌", role: .destructive) {
                        do { try CoachClient.credential.clear(); update(nil); dismiss() }
                        catch { update(nil); problem = error.localizedDescription }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.secondary) }
            }
            .navigationTitle("云教练连接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onChange(of: base) { _, _ in invalidate() }
            .onChange(of: token) { _, _ in invalidate() }
            .task(id: attempt) {
                guard let active = attempt else { return }
                do {
                    let url = try ResearchTransport.address(base)
                    let result = try await CoachClient.verify(base: url, token: token)
                    guard !Task.isCancelled, attempt == active else { return }
                    verified = result
                    problem = nil
                    attempt = nil
                } catch {
                    guard !Task.isCancelled, attempt == active else { return }
                    verified = nil
                    problem = (error as? CoachError)?.errorDescription ?? CoachError.unavailable.errorDescription
                    attempt = nil
                }
            }
        }
    }

    private func invalidate() { verified = nil; attempt = nil; problem = nil }
}
