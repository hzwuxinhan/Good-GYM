import Foundation

/// A user-selected target for time between two consecutive automatic counts.
struct RepCadenceEvidence: Codable, Equatable {
    let repIndex: Int
    let elapsedSessionSeconds: Double
    let actualInterval: Double
    let targetInterval: Double
    let tolerance: Double
    let assessment: String
    let source: String
    let cue: String?

    var summary: String {
        let status: String
        switch assessment {
        case "too_fast": status = "间隔偏短"
        case "too_slow": status = "间隔偏长"
        default: status = "在目标范围内"
        }
        return "第 \(repIndex) 次距上次自动计数 \(Self.seconds(actualInterval)) 秒，目标 \(Self.seconds(targetInterval)) ± \(Self.seconds(tolerance)) 秒，\(status)。"
    }

    private static func seconds(_ value: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

struct RepCadenceTracker {
    private var target: Double?
    private var previous: (time: Double, elapsed: Double, rep: Int)?
    private var previousAssessment: String?

    static func tolerance(for target: Double) -> Double { max(0.3, target * 0.15) }

    mutating func updateSelectedTarget(_ seconds: Double?) {
        let valid = seconds.flatMap { (1...10).contains($0) && $0.isFinite ? $0 : nil }
        if valid != target {
            target = valid
            resetContinuity()
        }
    }

    /// Start a new sequence after visibility loss, manual edits, camera switch or pause.
    mutating func resetContinuity() {
        previous = nil
        previousAssessment = nil
    }

    mutating func recordAutomaticRep(at time: Double, elapsedSessionSeconds: Double,
                                     repIndex: Int) -> RepCadenceEvidence? {
        guard let target, time.isFinite, elapsedSessionSeconds.isFinite,
              elapsedSessionSeconds >= 0, repIndex > 0 else {
            resetContinuity()
            return nil
        }
        let last = previous
        previous = (time, elapsedSessionSeconds, repIndex)
        guard let last, repIndex > last.rep, repIndex - last.rep == 1,
              time > last.time, elapsedSessionSeconds >= last.elapsed else {
            previousAssessment = nil
            return nil
        }
        let interval = time - last.time
        guard interval.isFinite else {
            previousAssessment = nil
            return nil
        }
        let tolerance = Self.tolerance(for: target)
        // Account for subtraction of two large monotonic timestamps on a boundary.
        let rounding = max(time.ulp, last.time.ulp)
        let assessment: String
        if interval < target - tolerance - rounding { assessment = "too_fast" }
        else if interval > target + tolerance + rounding { assessment = "too_slow" }
        else { assessment = "within_target" }

        let cue: String?
        if assessment == previousAssessment {
            cue = nil
        } else {
            switch assessment {
            case "too_fast": cue = "两次动作之间比目标快了，下一次放慢一点。"
            case "too_slow": cue = "两次动作之间比目标慢了，可以按自己的节奏调整。"
            default: cue = previousAssessment == nil ? nil : "这两次动作的间隔回到了你的目标范围。"
            }
        }
        previousAssessment = assessment
        return RepCadenceEvidence(repIndex: repIndex, elapsedSessionSeconds: elapsedSessionSeconds,
                                  actualInterval: interval, targetInterval: target, tolerance: tolerance,
                                  assessment: assessment, source: "camera_rule", cue: cue)
    }
}
