import Foundation

/// Version 1 uses absolute Unix seconds for dates and UUIDs for user actions.
enum WatchWire {
    static func pack<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(value)
    }

    static func unpack<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(type, from: data)
    }
}

struct WatchExercise: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let reps: Int
    let weightKg: Double?
    let completedSets: Int
    let targetSets: Int?
    let restSeconds: Int
}

struct WatchReceipt: Codable, Equatable {
    let id: UUID
    let accepted: Bool
    let detail: String?
}

struct WatchProjection: Codable, Equatable {
    let version: Int
    let updatedAt: Date
    let sessionID: UUID?
    let sessionName: String?
    let exercises: [WatchExercise]
    let selectedExerciseID: String?
    let restUntil: Date?
    let receipts: [WatchReceipt]
}

struct WatchCommand: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case recordSet, setRest }
    let version: Int
    let id: UUID
    let sessionID: UUID
    let kind: Kind
    let issuedAt: Date
    var exerciseID: String? = nil
    var reps: Int? = nil
    var weightKg: Double? = nil
    var restUntil: Date? = nil
}
