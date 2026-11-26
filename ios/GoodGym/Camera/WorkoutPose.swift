import Foundation

/// Counts are confirmed on return to the starting position, across continuous visible frames.
struct WorkoutRepCounter {
    struct Rule {
        let title: String
        let joints: [[Int]]
        let startAngle: Double
        let turnAngle: Double
        let framing: String
    }

    static let rules: [String: Rule] = [
        "squat": .init(title: "深蹲", joints: [[11, 13, 15], [12, 14, 16]], startAngle: 160, turnAngle: 110, framing: "请让髋、膝、踝全部入镜"),
        "pushup": .init(title: "俯卧撑", joints: [[5, 7, 9], [6, 8, 10]], startAngle: 160, turnAngle: 130, framing: "请让肩、肘、腕全部入镜"),
        "bicep_curl": .init(title: "弯举", joints: [[5, 7, 9], [6, 8, 10]], startAngle: 160, turnAngle: 60, framing: "请让肩、肘、腕全部入镜"),
        "lateral_raise": .init(title: "侧平举", joints: [[11, 5, 7], [12, 6, 8]], startAngle: 30, turnAngle: 80, framing: "请让髋、肩、肘全部入镜"),
        "overhead_press": .init(title: "推举", joints: [[11, 5, 7], [12, 6, 8]], startAngle: 100, turnAngle: 150, framing: "请让髋、肩、肘全部入镜"),
        "pullup": .init(title: "引体向上", joints: [[5, 7, 9], [6, 8, 10]], startAngle: 140, turnAngle: 70, framing: "请让肩、肘、腕全部入镜")
    ]
    static let additionalTitles = ["situp": "仰卧起坐", "leg_raise": "抬腿", "knee_raise": "抬膝", "knee_press": "压膝", "crunch": "卷腹"]
    private enum Phase { case findingStart, seekingTurn, returning }
    private var phase = Phase.findingStart
    private var filteredAngle: Double?
    private var lastRepTime: Double?

    mutating func resetMotion() {
        phase = .findingStart
        filteredAngle = nil
        lastRepTime = nil
    }

    mutating func update(points: [Int: CGPoint], size: CGSize, rule: Rule, now: Double) -> (visible: Bool, rep: Bool) {
        let angles = rule.joints.compactMap { indices -> Double? in
            guard let a = points[indices[0]], let b = points[indices[1]], let c = points[indices[2]] else { return nil }
            let x1 = (a.x - b.x) * size.width, y1 = (a.y - b.y) * size.height
            let x2 = (c.x - b.x) * size.width, y2 = (c.y - b.y) * size.height
            let length = hypot(x1, y1) * hypot(x2, y2)
            guard length > 1 else { return nil }
            let cosine = Double((x1 * x2 + y1 * y2) / length)
            return acos(min(1, max(-1, cosine))) * 180 / .pi
        }
        guard !angles.isEmpty else {
            resetMotion()
            return (false, false)
        }
        let angle = angles.reduce(0, +) / Double(angles.count)
        let filtered = filteredAngle.map { 0.45 * $0 + 0.55 * angle } ?? angle
        filteredAngle = filtered
        let startsExtended = rule.startAngle > rule.turnAngle
        let atStart = startsExtended ? filtered >= rule.startAngle : filtered <= rule.startAngle
        let atTurn = startsExtended ? filtered <= rule.turnAngle : filtered >= rule.turnAngle
        switch phase {
        case .findingStart where atStart: phase = .seekingTurn
        case .seekingTurn where atTurn: phase = .returning
        case .returning where atStart:
            phase = .seekingTurn
            if let lastRepTime, now - lastRepTime < 0.5 { return (true, false) }
            lastRepTime = now
            return (true, true)
        default: break
        }
        return (true, false)
    }
}

struct CameraSetObservation {
    let id: UUID
    let reps: Int
    let cameraReps: Int
    let manualReps: Int
    let sampledFrames: Int
    let observableFrames: Int
    let source: String
    let modelCues: [String]
    var cadence: [RepCadenceEvidence] = []
}

enum WorkoutOrientation { case portrait, portraitUpsideDown, landscapeLeft, landscapeRight }

struct WorkoutFrame {
    var orientation = WorkoutOrientation.portrait
    var joints: [Int: CGPoint] = [:]
    var size: CGSize = .zero
    var message = "请将手机放稳，让全身进入画面"
    var reps = 0
    var manualReps = 0
    var cadenceSummary: String?
    var coreMLActive = false
    var supportsCues = false
}
