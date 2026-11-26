import Foundation
import SwiftUI

private struct AccountGrant: Codable {
    let base: URL
    let accountID: String
    let token: String
}

private enum SyncFailure: LocalizedError {
    case credentials, accountMismatch, version, size, unavailable, malformed
    var errorDescription: String? {
        switch self {
        case .credentials: return "账户同步令牌无效，请检查设置。"
        case .accountMismatch: return "这份本机日志已关联另一账户或服务地址。请连接原账户。"
        case .version: return "服务端与本机的同步版本不一致，本地更改仍保留。"
        case .size: return "同步内容超过服务限制，本地更改仍保留。"
        case .unavailable: return "同步服务暂时不可用，前台恢复连接后会重试。"
        case .malformed: return "服务返回的同步记录格式有误，本地更改仍保留。"
        }
    }
}

private enum AccountService {
    static let credential = DeviceCredential<AccountGrant>(service: "GoodGym.AccountSync")

    static func call<T: Decodable>(_ type: T.Type, grant: AccountGrant, path: String, body: Data? = nil) async throws -> T {
        let url = grant.base.appendingPathComponent("sync").appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.setValue("Bearer " + grant.token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await ResearchTransport.session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200:
            guard let value = try? JSONDecoder().decode(type, from: data) else { throw SyncFailure.malformed }
            return value
        case 401: throw SyncFailure.credentials
        case 403: throw SyncFailure.accountMismatch
        case 409: throw SyncFailure.version
        case 413: throw SyncFailure.size
        default: throw SyncFailure.unavailable
        }
    }

    static func identify(base: String, token: String) async throws -> AccountGrant {
        struct Info: Decodable { let accountID: String }
        let url = try ResearchTransport.address(base).standardized
        guard !token.isEmpty, token.count <= 4096, !token.contains(where: { $0.isWhitespace }) else { throw SyncFailure.credentials }
        let provisional = AccountGrant(base: url, accountID: "", token: token)
        let info = try await call(Info.self, grant: provisional, path: "info")
        guard UUID(uuidString: info.accountID) != nil else { throw SyncFailure.malformed }
        return AccountGrant(base: url, accountID: info.accountID, token: token)
    }
}

@MainActor
private final class AccountSyncRunner: ObservableObject {
    static let shared = AccountSyncRunner()
    @Published private(set) var grant: AccountGrant?
    @Published private(set) var running = false
    @Published private(set) var status: String?
    @Published private(set) var lastSuccess: Date?
    private var work: Task<Void, Never>?
    private var generation = UUID()
    private let defaults = UserDefaults.standard

    private init() {
        if defaults.bool(forKey: "journalSync.enabled") { grant = AccountService.credential.load() }
        lastSuccess = defaults.object(forKey: "journalSync.lastSuccess") as? Date
    }

    func enable(_ candidate: AccountGrant, store: TrainingStore) throws {
        if let base = defaults.string(forKey: "journalSync.boundBase"), base != candidate.base.absoluteString {
            throw SyncFailure.accountMismatch
        }
        if let account = defaults.string(forKey: "journalSync.boundAccount"), account != candidate.accountID {
            throw SyncFailure.accountMismatch
        }
        // Bind the SQLite journal before saving a reusable grant. This call performs no network I/O.
        _ = try store.syncRequest(accountID: candidate.accountID)
        try AccountService.credential.save(candidate)
        cancel()
        defaults.set(candidate.base.absoluteString, forKey: "journalSync.boundBase")
        defaults.set(candidate.accountID, forKey: "journalSync.boundAccount")
        defaults.set(true, forKey: "journalSync.enabled")
        grant = candidate
        start(store)
    }

    func disable() {
        cancel()
        grant = nil
        defaults.set(false, forKey: "journalSync.enabled")
        do {
            try AccountService.credential.clear()
            status = "已关闭同步，日志保留在本机。"
        } catch { status = error.localizedDescription }
    }

    private func cancel() {
        generation = UUID()
        work?.cancel()
        work = nil
        running = false
    }

    func start(_ store: TrainingStore) {
        guard let grant, !running else { return }
        running = true
        status = nil
        let current = generation
        work = Task {
            defer {
                if generation == current {
                    running = false
                    work = nil
                }
            }
            do {
                // Bound each foreground task; large backlogs continue on the next automatic pass.
                for _ in 0..<100 {
                    try Task.checkCancellation()
                    let request = try store.syncRequest(accountID: grant.accountID)
                    let response = try await AccountService.call(SyncExchangeResponse.self, grant: grant, path: "exchange",
                                                                 body: JSONEncoder().encode(request))
                    guard generation == current, !Task.isCancelled else { return }
                    guard response.accountID == grant.accountID, response.cursor >= request.cursor,
                          !response.hasMore || response.cursor > request.cursor else { throw SyncFailure.malformed }
                    try store.acceptSync(response)
                    if !response.hasMore && !store.hasPendingSync {
                        let now = Date()
                        lastSuccess = now
                        defaults.set(now, forKey: "journalSync.lastSuccess")
                        return
                    }
                }
                status = "正在分批同步，稍后继续。"
            } catch {
                guard generation == current, !Task.isCancelled else { return }
                status = (error as? URLError) != nil ? SyncFailure.unavailable.localizedDescription : error.localizedDescription
            }
        }
    }
}

@MainActor
private struct AccountSyncMonitor: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @ObservedObject var store: TrainingStore
    func body(content: Content) -> some View {
        content.task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                AccountSyncRunner.shared.start(store)
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }
}

extension View {
    @MainActor func accountJournalSync(store: TrainingStore) -> some View {
        modifier(AccountSyncMonitor(store: store))
    }
}

@MainActor
struct SyncScreen: View {
    @ObservedObject var store: TrainingStore
    @ObservedObject private var runner = AccountSyncRunner.shared
    @State private var base = ""
    @State private var token = ""
    @State private var candidate: AccountGrant?
    @State private var attempt: UUID?
    @State private var validationError: String?

    var body: some View {
        Form {
            if let grant = runner.grant {
                Section("已连接账户") {
                    LabeledContent("服务", value: grant.base.host ?? "")
                    LabeledContent("账户", value: grant.accountID).textSelection(.enabled)
                    if let date = runner.lastSuccess { LabeledContent("最近完成", value: date.formatted()) }
                    Button { runner.start(store) } label: {
                        if runner.running { ProgressView() } else { Label("立即同步", systemImage: "arrow.triangle.2.circlepath") }
                    }.disabled(runner.running)
                    NavigationLink("处理版本冲突") { SyncConflictList(store: store) }
                    Button("关闭账户同步", role: .destructive) { runner.disable(); token = ""; candidate = nil }
                }
            } else {
                Section("连接账户") {
                    TextField("HTTPS 同步服务地址", text: $base)
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField("账户同步令牌", text: $token)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button { attempt = UUID() } label: {
                        if attempt == nil { Text("验证账户") } else { ProgressView() }
                    }.disabled(base.isEmpty || token.isEmpty || attempt != nil)
                }
                if let candidate {
                    Section("确认同步范围") {
                        LabeledContent("接收方", value: candidate.base.host ?? "")
                        LabeledContent("账户", value: candidate.accountID).textSelection(.enabled)
                        Text("启用后将向此账户同步已有及后续的训练日志、备注、组次观测、计划和自建动作。删除会同步到其他设备，冲突版本由你选择。视频和逐帧骨架保留在本机。")
                        Button("同意并同步训练日志") {
                            do {
                                try runner.enable(candidate, store: store)
                                self.candidate = nil
                                token = ""
                                validationError = nil
                            } catch { validationError = error.localizedDescription }
                        }
                    }
                }
            }
            if let note = validationError ?? runner.status { Text(note).foregroundStyle(.secondary) }
        }
        .navigationTitle("账户同步")
        .onChange(of: base) { _, _ in invalidate() }
        .onChange(of: token) { _, _ in invalidate() }
        .task(id: attempt) {
            guard let active = attempt else { return }
            do {
                let result = try await AccountService.identify(base: base, token: token)
                guard attempt == active, !Task.isCancelled else { return }
                candidate = result
                validationError = nil
            } catch {
                guard attempt == active, !Task.isCancelled else { return }
                validationError = error.localizedDescription
            }
            attempt = nil
        }
    }

    private func invalidate() {
        candidate = nil
        validationError = nil
        attempt = nil
    }
}
