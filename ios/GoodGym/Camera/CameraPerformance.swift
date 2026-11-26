import Foundation

enum WorkoutHeat: String {
    case nominal, fair, serious, critical

    var runsInference: Bool { self != .critical }
    var permitsGuidance: Bool { self == .nominal || self == .fair }
    var minimumInterval: Double { self == .serious ? 0.125 : 0.060 }
    var label: String {
        switch self {
        case .nominal: return "正常"
        case .fair: return "轻度升温"
        case .serious: return "较热 · 降低采样，仅计次"
        case .critical: return "过热 · 暂停识别"
        }
    }
}

struct WorkoutPerformanceSnapshot {
    var activeSeconds = 0.0
    var attempted = 0
    var valid = 0
    var skeletonHz: Double? { activeSeconds > 0 ? Double(valid) / activeSeconds : nil }
    var p50UpperMs: Double?
    var p95UpperMs: Double?
    var heat = WorkoutHeat.nominal
    var highestHeat = WorkoutHeat.nominal
    var detection = ""
}

struct WorkoutPerformanceMeter {
    // Wall time to acquire the person's joints, for successful inference attempts only.
    // Millisecond bins up to 1 s, with coarser bins for slow frames and a final overflow bin.
    private static let tail: [Double] = [1250, 1500, 2000, 3000, 5000, 10000]
    private var bins = Array(repeating: 0, count: 1001 + tail.count + 1)
    private var maximumMs = 0.0
    private var attempts = 0
    private var valid = 0
    private var accumulated = 0.0
    private var activeSince: Double?
    private var worst = WorkoutHeat.nominal

    mutating func resume(at now: Double) {
        if activeSince == nil && now.isFinite { activeSince = now }
    }

    mutating func pause(at now: Double) {
        if let start = activeSince { accumulated += max(0, now - start) }
        activeSince = nil
    }

    mutating func observeHeat(_ value: WorkoutHeat) {
        switch value {
        case .critical: worst = .critical
        case .serious where worst != .critical: worst = .serious
        case .fair where worst == .nominal: worst = .fair
        default: break
        }
    }

    mutating func record(seconds: Double, validPose: Bool) {
        guard activeSince != nil, seconds.isFinite, seconds >= 0 else { return }
        attempts += 1
        guard validPose else { return }
        valid += 1
        let ms = seconds * 1000
        maximumMs = max(maximumMs, ms)
        let index: Int
        if ms <= 1000 { index = Int(ceil(ms)) }
        else { index = 1001 + (Self.tail.firstIndex(where: { $0 >= ms }) ?? Self.tail.count) }
        bins[index] += 1
    }

    private func upperBound(_ percentile: Double) -> Double? {
        guard valid > 0 else { return nil }
        let rank = Int(ceil(Double(valid) * percentile))
        var counted = 0
        for (i, frequency) in bins.enumerated() {
            counted += frequency
            guard counted >= rank else { continue }
            if i <= 1000 { return Double(i) }
            let j = i - 1001
            return j < Self.tail.count ? Self.tail[j] : maximumMs
        }
        return nil
    }

    func snapshot(at now: Double, heat: WorkoutHeat, detection: String) -> WorkoutPerformanceSnapshot {
        let elapsed = accumulated + (activeSince.map { max(0, now - $0) } ?? 0)
        return WorkoutPerformanceSnapshot(activeSeconds: elapsed, attempted: attempts, valid: valid,
            p50UpperMs: upperBound(0.5), p95UpperMs: upperBound(0.95),
            heat: heat, highestHeat: worst, detection: detection)
    }
}
