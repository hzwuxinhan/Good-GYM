import XCTest
@testable import GoodGym

final class CameraPerformanceTests: XCTestCase {
    func testInferenceQuantilesAndEffectiveRateExcludePauses() {
        var meter = WorkoutPerformanceMeter()
        meter.resume(at: 100)
        for _ in 0..<18 { meter.record(seconds: 0.010, validPose: true) }
        meter.record(seconds: 0.020, validPose: true)
        meter.record(seconds: 0.030, validPose: true)
        meter.record(seconds: 0.150, validPose: false)
        let active = meter.snapshot(at: 102, heat: .nominal, detection: "fixture")
        XCTAssertEqual(active.attempted, 21)
        XCTAssertEqual(active.valid, 20)
        XCTAssertEqual(active.p50UpperMs, 10)
        XCTAssertEqual(active.p95UpperMs, 20)
        XCTAssertEqual(active.skeletonHz, 10)
        meter.pause(at: 102)
        meter.record(seconds: 4, validPose: true)
        XCTAssertEqual(meter.snapshot(at: 400, heat: .fair, detection: "fixture").skeletonHz, 10)
        meter.resume(at: 400)
        XCTAssertEqual(meter.snapshot(at: 402, heat: .fair, detection: "fixture").skeletonHz, 5)
    }

    func testThermalPolicyAndLongFrameUpperBound() {
        var meter = WorkoutPerformanceMeter()
        meter.resume(at: 0)
        XCTAssertNil(meter.snapshot(at: 0, heat: .nominal, detection: "").p95UpperMs)
        meter.record(seconds: 11.25, validPose: true)
        meter.observeHeat(.critical)
        meter.observeHeat(.fair)
        let sample = meter.snapshot(at: 12, heat: .fair, detection: "")
        XCTAssertEqual(sample.p95UpperMs, 11250)
        XCTAssertEqual(sample.highestHeat, .critical)
        XCTAssertTrue(WorkoutHeat.fair.permitsGuidance)
        XCTAssertTrue(WorkoutHeat.serious.runsInference)
        XCTAssertFalse(WorkoutHeat.serious.permitsGuidance)
        XCTAssertGreaterThan(WorkoutHeat.serious.minimumInterval, WorkoutHeat.nominal.minimumInterval)
        XCTAssertFalse(WorkoutHeat.critical.runsInference)
    }
}
