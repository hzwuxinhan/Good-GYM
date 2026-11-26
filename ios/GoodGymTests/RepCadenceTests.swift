import Foundation
import XCTest
@testable import GoodGym

final class RepCadenceTests: XCTestCase {
    func testTargetsAndInclusiveTolerance() throws {
        for target in [2.0, 4.0, 6.0, 8.0] {
            var tracker = RepCadenceTracker()
            tracker.updateSelectedTarget(target)
            let tolerance = max(0.3, 0.15 * target)
            var time = 9_000.5
            XCTAssertNil(tracker.recordAutomaticRep(at: time, elapsedSessionSeconds: 2, repIndex: 1))
            for (i, interval) in [target - tolerance, target + tolerance].enumerated() {
                time += interval
                let value = try XCTUnwrap(tracker.recordAutomaticRep(at: time, elapsedSessionSeconds: time - 8_998.5,
                                                                      repIndex: i + 2))
                XCTAssertEqual(value.actualInterval, interval, accuracy: 0.000000001)
                XCTAssertEqual(value.tolerance, tolerance, accuracy: 0.000000001)
                XCTAssertEqual(value.assessment, "within_target")
                XCTAssertNil(value.cue)
            }
        }
    }

    func testDeviationCuesAndRecovery() throws {
        var tracker = RepCadenceTracker()
        tracker.updateSelectedTarget(4)
        XCTAssertNil(tracker.recordAutomaticRep(at: 0, elapsedSessionSeconds: 0, repIndex: 1))
        let keys = ["too_fast", "too_fast", "too_slow", "too_slow", "within_target", "within_target"]
        let speaks = [true, false, true, false, true, false]
        var time = 0.0
        for (i, duration) in [2.1, 2.1, 6, 6, 4, 4].enumerated() {
            time += duration
            let event = try XCTUnwrap(tracker.recordAutomaticRep(at: time, elapsedSessionSeconds: time,
                                                                 repIndex: i + 2))
            XCTAssertEqual(event.assessment, keys[i])
            XCTAssertEqual(event.cue != nil, speaks[i])
            XCTAssertEqual(event.repIndex, i + 2)
            XCTAssertEqual(event.source, "camera_rule")
            XCTAssertEqual(event.elapsedSessionSeconds, time)
            XCTAssertEqual(try JSONDecoder().decode(RepCadenceEvidence.self, from: JSONEncoder().encode(event)), event)
        }
    }

    func testResetSkippedCountAndTargetChanges() throws {
        var tracker = RepCadenceTracker()
        tracker.updateSelectedTarget(4)
        XCTAssertNil(tracker.recordAutomaticRep(at: 5, elapsedSessionSeconds: 2, repIndex: 1))
        XCTAssertNotNil(tracker.recordAutomaticRep(at: 7, elapsedSessionSeconds: 4, repIndex: 2)?.cue)
        tracker.resetContinuity()
        XCTAssertNil(tracker.recordAutomaticRep(at: 67, elapsedSessionSeconds: 10, repIndex: 3))
        XCTAssertNil(tracker.recordAutomaticRep(at: 71, elapsedSessionSeconds: 14, repIndex: 4)?.cue)
        // An intervening manual/unseen rep breaks the sequence even if no reset arrived.
        XCTAssertNil(tracker.recordAutomaticRep(at: 75, elapsedSessionSeconds: 18, repIndex: 6))
        tracker.updateSelectedTarget(4)
        XCTAssertEqual(tracker.recordAutomaticRep(at: 79, elapsedSessionSeconds: 22, repIndex: 7)?.assessment,
                       "within_target")
        tracker.updateSelectedTarget(2)
        XCTAssertNil(tracker.recordAutomaticRep(at: 85, elapsedSessionSeconds: 28, repIndex: 8))
        let pair = try XCTUnwrap(tracker.recordAutomaticRep(at: 87, elapsedSessionSeconds: 30, repIndex: 9))
        XCTAssertTrue(pair.summary.contains("2.00 ± 0.30 秒"))
        tracker.updateSelectedTarget(nil)
        XCTAssertNil(tracker.recordAutomaticRep(at: 89, elapsedSessionSeconds: 32, repIndex: 10))
    }

    func testInvalidTargetsAndTimestampJump() {
        for invalid in [0.5, 10.1, .nan, .infinity] {
            var tracker = RepCadenceTracker()
            tracker.updateSelectedTarget(invalid)
            XCTAssertNil(tracker.recordAutomaticRep(at: 3, elapsedSessionSeconds: 3, repIndex: 1))
            XCTAssertNil(tracker.recordAutomaticRep(at: 5, elapsedSessionSeconds: 5, repIndex: 2))
        }
        var tracker = RepCadenceTracker()
        tracker.updateSelectedTarget(3)
        XCTAssertNil(tracker.recordAutomaticRep(at: 5, elapsedSessionSeconds: 5, repIndex: 1))
        XCTAssertNil(tracker.recordAutomaticRep(at: 1, elapsedSessionSeconds: 6, repIndex: 2))
        XCTAssertEqual(tracker.recordAutomaticRep(at: 4, elapsedSessionSeconds: 9, repIndex: 3)?.actualInterval, 3)
    }
}
