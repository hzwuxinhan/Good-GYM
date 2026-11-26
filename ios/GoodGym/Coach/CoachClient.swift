import Foundation
import Security

struct CoachCadence: Codable, Equatable {
    let repIndex: Int
    let actualInterval: Double
    let targetInterval: Double
    let tolerance: Double
    let assessment: String
    let source: String
}

struct CoachObservation: Codable, Equatable {
    let sampledFrames: Int
    let observableFrames: Int
    let cues: [String]
    let cameraReps: Int?
    let manualReps: Int?

    let cadence: [CoachCadence]

    init(sampledFrames: Int, observableFrames: Int, cues: [String], cameraReps: Int? = nil, manualReps: Int? = nil,
         cadence: [CoachCadence] = []) {
        self.sampledFrames = sampledFrames
        self.observableFrames = observableFrames
        self.cues = cues
        self.cameraReps = cameraReps
        self.manualReps = manualReps
        self.cadence = cadence
    }

    var summary: String {
        var text = "本机可观察画面 \(observableFrames)/\(sampledFrames)"
        if let cameraReps { text += " · 摄像头 \(cameraReps) 次" }
        if let manualReps { text += " · 手补 \(manualReps) 次" }
        if let last = cadence.last {
            text += " · 计数间隔 \(last.actualInterval.formatted(.number.precision(.fractionLength(1)))) 秒"
        }
        if !cues.isEmpty { text += " · " + cues.joined(separator: "、") }
        return text
    }
}

struct CoachEvidence: Codable, Equatable, Identifiable {
    let id: String
    let exercise: String
    let reps: Int
    let weightKg: Double?
    let rir: Int?
    let observation: CoachObservation?
    var equipmentStepKg: Double?

    init(id: String, exercise: String, reps: Int, weightKg: Double?, rir: Int? = nil, observation: CoachObservation? = nil,
         equipmentStepKg: Double? = nil) {
        self.id = id
        self.exercise = exercise
        self.reps = reps
        self.weightKg = weightKg
        self.rir = rir
        self.observation = observation
        self.equipmentStepKg = equipmentStepKg
    }

    var summary: String {
        var parts = ["\(exercise) · \(reps) 次"]
        if let weightKg { parts.append("\(weightKg.formatted(.number.precision(.fractionLength(0...2)))) kg") }
        if let rir { parts.append("剩余 \(rir) 次") }
        return parts.joined(separator: " · ")
    }
}

struct CoachProposal: Codable, Equatable {
    let evidenceID: String
    let exercise: String
    let reps: Int
    let weightKg: Double?

    let action: String
    let sourceReps: Int
    let sourceWeightKg: Double?
    let sourceRIR: Int
    let equipmentStepKg: Double?

    var summary: String {
        CoachEvidence(id: evidenceID, exercise: exercise, reps: reps, weightKg: weightKg).summary
    }

    func matches(_ evidence: CoachEvidence) -> Bool {
        guard evidence.id == evidenceID, evidence.exercise == exercise,
              sourceReps == evidence.reps, sourceWeightKg == evidence.weightKg,
              sourceRIR == evidence.rir, (1...999).contains(reps), equipmentStepKg == evidence.equipmentStepKg else { return false }
        switch action {
        case "keep": return sourceRIR >= 2 && reps == sourceReps && weightKg == sourceWeightKg
        case "add_rep": return sourceRIR >= 3 && reps == sourceReps + 1 && weightKg == sourceWeightKg
        case "remove_rep": return sourceRIR <= 1 && reps == sourceReps - 1 && weightKg == sourceWeightKg
        case "raise_load", "lower_load":
            guard reps == sourceReps, let step = equipmentStepKg, let weight = sourceWeightKg, let weightKg,
                  (0.01...100).contains(step), step <= weight * 0.1, weightKg > 0, weightKg <= 2000 else { return false }
            let raising = action == "raise_load"
            guard raising ? sourceRIR >= 3 : sourceRIR <= 1 else { return false }
            return abs(weightKg - (raising ? weight + step : weight - step)) < 0.000001
        default: return false
        }
    }
}

struct CoachProvider: Codable, Equatable {
    let providerID: String
    let provider: String
    let model: String
}

struct CoachConnection: Codable, Equatable {
    let base: URL
    let token: String
    let provider: CoachProvider
}

struct DeviceCredential<Value: Codable>: Sendable {
    let service: String
    private var key: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: "research-service"
    ] }

    func load() -> Value? {
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    func save(_ config: Value) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(config),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updated = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if updated == errSecItemNotFound {
            let newItem = key.merging(attributes) { _, new in new }
            guard SecItemAdd(newItem as CFDictionary, nil) == errSecSuccess else { throw CoachError.keychain }
        } else if updated != errSecSuccess {
            throw CoachError.keychain
        }
    }

    func clear() throws {
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CoachError.keychain }
    }
}

struct CoachExchange: Codable, Equatable {
    let question: String
    let answer: String
}

struct CoachReply: Decodable, Equatable {
    let answer: String
    let evidenceIDs: [String]
    let proposal: CoachProposal?
}

enum CoachError: LocalizedError {
    case address, auth, providerChanged, tokenPlan, unavailable, invalidReply, keychain

    var errorDescription: String? {
        switch self {
        case .address: return "请输入有效的 HTTPS 服务地址和访问令牌。"
        case .auth: return "服务拒绝了访问令牌，请检查连接设置。"
        case .providerChanged: return "接收方已更改，请到连接设置重新验证并确认。"
        case .tokenPlan: return "研究服务配置了 Token Plan。请管理员改用支持应用后端的百炼按量 API。"
        case .unavailable: return "云端教练暂时未连接，可以查看本机训练记录。"
        case .invalidReply: return "回复未能对应本次选中的记录，请重新提问。"
        case .keychain: return "无法更新本机钥匙串，请在设备解锁时重试。"
        }
    }
}

private final class CoachTransportDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum ResearchTransport {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 16
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration, delegate: CoachTransportDelegate(), delegateQueue: nil)
    }()

    static func address(_ raw: String) throws -> URL {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw CoachError.address }
        return url
    }

}

enum CoachClient {
    static let credential = DeviceCredential<CoachConnection>(service: "GoodGym.CloudCoach")

    private static func data(at url: URL, token: String, body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await ResearchTransport.session.data(for: request)
        if (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-GoodGym-Error") == "token-plan" {
            throw CoachError.tokenPlan
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 401, 403: throw CoachError.auth
        case 409: throw CoachError.providerChanged
        default: throw CoachError.unavailable
        }
    }

    static func verify(base: URL, token: String) async throws -> CoachConnection {
        guard !token.isEmpty, token.count <= 4096, !token.contains(where: { $0.isWhitespace }) else { throw CoachError.address }
        let url = base.appendingPathComponent("coach").appendingPathComponent("info")
        let value = try await data(at: url, token: token)
        let info = try JSONDecoder().decode(CoachProvider.self, from: value)
        return CoachConnection(base: base, token: token, provider: info)
    }

    static func turn(connection: CoachConnection, question: String, evidence: [CoachEvidence],
                     history: [CoachExchange]) async throws -> CoachReply {
        struct Payload: Encodable {
            let providerID: String
            let question: String
            let evidence: [CoachEvidence]
            let history: [CoachExchange]
        }
        let payload = Payload(providerID: connection.provider.providerID, question: question, evidence: evidence,
                              history: Array(history.suffix(3)))
        let url = connection.base.appendingPathComponent("coach").appendingPathComponent("turn")
        let result = try await data(at: url, token: connection.token, body: JSONEncoder().encode(payload))
        let reply = try JSONDecoder().decode(CoachReply.self, from: result)
        let ids = Set(evidence.map(\.id))
        guard !reply.answer.isEmpty, reply.answer.count <= 1500, reply.evidenceIDs.count <= 3,
              Set(reply.evidenceIDs).count == reply.evidenceIDs.count,
              Set(reply.evidenceIDs).isSubset(of: ids) else { throw CoachError.invalidReply }
        if let proposal = reply.proposal {
            guard reply.evidenceIDs.contains(proposal.evidenceID), evidence.contains(where: proposal.matches) else {
                throw CoachError.invalidReply
            }
        }
        return reply
    }
}
