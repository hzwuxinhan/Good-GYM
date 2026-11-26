import Foundation

struct JournalExercise: Codable, Identifiable, Hashable {
    var id: String
    var name: String

    static func loadCatalog(in bundle: Bundle = .main) throws -> [Self] {
        struct Definition: Decodable { let name_zh: String }
        struct Catalog: Decodable { let exercises: [String: Definition] }
        guard let url = bundle.url(forResource: "exercises", withExtension: "json") else {
            throw JournalFailure("缺少动作目录，暂时无法读取训练数据。")
        }
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
        return catalog.exercises.map { Self(id: $0.key, name: $0.value.name_zh) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

enum JournalSetKind: String, Codable, CaseIterable {
    case work = "正式组", warmup = "热身组", drop = "递减组"
}
enum JournalLoad: String, Codable, CaseIterable {
    case unspecified = "未填", bodyweight = "徒手", external = "外加负重", assisted = "辅助重量"
}
enum JournalSide: String, Codable, CaseIterable {
    case both = "双侧", left = "左侧", right = "右侧"
}

struct JournalObservation: Codable, Equatable {
    let reps: Int
    var cameraReps: Int? = nil
    var manualReps: Int? = nil
    let sampledFrames: Int
    let observableFrames: Int
    let source: String
    let modelCues: [String]
    var cadence: [RepCadenceEvidence]? = nil
}

struct JournalSet: Identifiable, Codable, Equatable {
    var id = UUID()
    var exerciseID: String
    var createdAt = Date()
    var reps: Int
    var seconds: Int?
    var weightKg: Double?
    var load: JournalLoad = .bodyweight
    var side: JournalSide = .both
    var kind: JournalSetKind = .work
    var rir: Int?
    var superset: String = ""
    var note: String = ""
    var observation: JournalObservation?
    var lastEditedAt: Date?

    var volumeKg: Double {
        guard load == .external, seconds == nil else { return 0 }
        return Double(reps) * (weightKg ?? 0)
    }

    var summary: String {
        let quantity = seconds.map { "\($0) 秒" } ?? "\(reps) 次"
        let resistance = weightKg.map { "\(Self.weightText($0)) kg\(load == .assisted ? " 辅助" : "")" } ?? (load == .unspecified ? "负重未填" : "徒手")
        return "\(quantity) · \(resistance)"
    }

    static func weightText(_ kg: Double) -> String {
        kg.formatted(.number.precision(.fractionLength(0...2)))
    }
}

struct JournalTarget: Identifiable, Codable, Equatable {
    var id = UUID()
    var exerciseID: String
    var sets: Int = 3
    var reps: Int = 8
    var weightKg: Double?
    var restSeconds: Int = 90
}

struct JournalCycle: Codable, Equatable {
    var start = Date()
    var length = 7
    var trainingOffsets: [Int] = [0]
}

struct JournalDateMove: Codable, Equatable, Identifiable {
    var id = UUID()
    var from: String
    var to: String
}

struct TrainingPlan: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var items: [JournalTarget]
    var weekdays: [Int] = []
    var cycle: JournalCycle?
    var movedDates: [JournalDateMove]?

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func occurs(on date: Date, calendar: Calendar = .current) -> Bool {
        let key = Self.dayKey(date, calendar: calendar)
        if movedDates?.contains(where: { $0.to == key }) == true { return true }
        if movedDates?.contains(where: { $0.from == key }) == true { return false }
        if let cycle {
            let start = calendar.startOfDay(for: cycle.start), day = calendar.startOfDay(for: date)
            guard cycle.length > 0, day >= start, let distance = calendar.dateComponents([.day], from: start, to: day).day else { return false }
            return cycle.trainingOffsets.contains(distance % cycle.length)
        }
        return weekdays.contains(calendar.component(.weekday, from: date))
    }
}

struct NextSetDraft: Codable, Equatable {
    let evidenceID: UUID
    let exerciseID: String
    let reps: Int
    let weightKg: Double?
}

struct TrainingSession: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var startedAt = Date()
    var timeZoneIdentifier: String? = TimeZone.current.identifier
    var endedAt: Date?
    var planID: UUID?
    var targets: [JournalTarget] = []
    var sets: [JournalSet] = []
    var restUpdatedAt: Date?
    var removedSetIDs: [UUID]?
    var restUntil: Date?
    var nextDraft: NextSetDraft?
    var volumeKg: Double { sets.reduce(0) { $0 + $1.volumeKg } }
    // Keep a workout on its recorded calendar day even when the user travels.
    var trainingDay: Date {
        var original = Calendar.current
        if let id = timeZoneIdentifier, let zone = TimeZone(identifier: id) { original.timeZone = zone }
        let day = original.dateComponents([.year, .month, .day], from: startedAt)
        return Calendar.current.date(from: day) ?? Calendar.current.startOfDay(for: startedAt)
    }
}

struct JournalFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
