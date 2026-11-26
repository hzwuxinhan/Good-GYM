import Foundation
import XCTest
@testable import GoodGym

final class DetectorGeometryTests: XCTestCase {
    func testLetterboxColorOrderPaddingAndInverse() throws {
        let landscape = try XCTUnwrap(DetectorLetterbox(sourceWidth: 2, sourceHeight: 1))
        XCTAssertEqual(landscape.width, 416)
        XCTAssertEqual(landscape.height, 208)
        let pixels: [UInt8] = [10, 20, 40, 255, 70, 100, 180, 0]
        let plane = 416 * 416
        var data = [Float](repeating: -1, count: 3 * plane)
        pixels.withUnsafeBufferPointer { src in
            data.withUnsafeMutableBufferPointer { dst in
                landscape.prepare(src.baseAddress!, rowBytes: 8, into: dst.baseAddress!)
            }
        }
        XCTAssertEqual([data[0], data[plane], data[2 * plane]], [10, 20, 40])
        XCTAssertEqual([data[415], data[plane + 415], data[2 * plane + 415]], [70, 100, 180])
        XCTAssertEqual(data[208 * 416], 114)
        let portrait = try XCTUnwrap(DetectorLetterbox(sourceWidth: 720, sourceHeight: 1280))
        XCTAssertEqual([portrait.width, portrait.height], [234, 416])
        let outside = portrait.normalized(CGRect(x: -23.4, y: 20.8, width: 234, height: 208))
        XCTAssertEqual(outside.minX, -0.1, accuracy: 1e-6)
        XCTAssertEqual(outside.minY, 0.05, accuracy: 1e-6)
        XCTAssertEqual(outside.width, 1, accuracy: 1e-6)
        XCTAssertEqual(outside.height, 0.5, accuracy: 1e-6)
    }

    func testNMSAllowsSecondPersonButDoesNotPromoteOtherClasses() {
        let a = CGRect(x: 0, y: 0, width: 35, height: 80)
        let b = CGRect(x: 40, y: 0, width: 35, height: 80)
        let c = DetectorNMS.Candidate.self
        let boxes = DetectorNMS.people(in: [
            c.init(box: a, score: 0.98, label: 12, anchor: 0),
            c.init(box: a, score: 0.90, label: 0, anchor: 0),
            c.init(box: a.offsetBy(dx: 1, dy: 1), score: 0.89, label: 0, anchor: 1),
            c.init(box: b, score: 0.85, label: 0, anchor: 2)
        ])
        XCTAssertEqual(boxes, [a, b])
    }

    func testPoseCropKeepsOutsideBoxAndUsesOriginalBGRAPixels() throws {
        let box = CGRect(x: -0.25, y: 0, width: 0.75, height: 1)
        let crop = try XCTUnwrap(PoseCrop(bounds: box, sourceWidth: 16, sourceHeight: 16))
        XCTAssertEqual(crop.pixels.midX, 2, accuracy: 0.00001)
        XCTAssertEqual(crop.fullImagePoint(x: 0.5, y: 0.5), CGPoint(x: 0.125, y: 0.5))
        let pixel: [UInt8] = [10, 50, 200, 255]
        let bytes = Array(repeating: pixel, count: 256).flatMap { $0 }
        let plane = 192 * 256
        var out = [Float](repeating: -100, count: 3 * plane)
        bytes.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in crop.prepare(src.baseAddress!, rowBytes: 64, into: dst.baseAddress!) }
        }
        let center = 128 * 192 + 96
        XCTAssertEqual(out[center], (200 - 123.675) / 58.395, accuracy: 1e-5)
        XCTAssertEqual(out[center + 2 * plane], (10 - 103.53) / 57.375, accuracy: 1e-5)
        XCTAssertEqual(out[0], -123.675 / 58.395, accuracy: 1e-5)
    }

    func testPersonBelowGlobalLimitDoesNotEnterTop100() {
        let person = DetectorNMS.Candidate(box: CGRect(x: 0, y: 0, width: 10, height: 15),
                                           score: 0.31, label: 0, anchor: 0)
        var others = (1...100).map { i in
            DetectorNMS.Candidate(box: CGRect(x: i * 3, y: 0, width: 2, height: 10), score: 0.8,
                                  label: 1, anchor: i)
        }
        XCTAssertTrue(DetectorNMS.people(in: others + [person]).isEmpty)
        others.removeLast()
        XCTAssertEqual(DetectorNMS.people(in: others + [person]), [person.box])
    }
}
