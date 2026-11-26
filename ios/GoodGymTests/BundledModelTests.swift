import CoreML
import XCTest

final class BundledModelTests: XCTestCase {
    func testCompiledPoseModelAgreesWithRepositoryWeights() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "RTMPoseTiny", withExtension: "mlmodelc"))
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: url, configuration: config)
        let input = try MLMultiArray(shape: [1, 3, 256, 192], dataType: .float32)
        let values = input.dataPointer.bindMemory(to: Float.self, capacity: input.count)
        for i in 0..<input.count { values[i] = Float(((i * 17 + 11) % 127) - 63) / 32 }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["crop": input]))
        let points = try XCTUnwrap(output.featureValue(for: "keypoints")?.multiArrayValue)
        XCTAssertEqual(points.shape.map(\.intValue), [17, 3])
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "pose-reference", withExtension: "json"))
        let reference = try JSONDecoder().decode([[Double]].self, from: Data(contentsOf: fixture))
        XCTAssertEqual(reference.count, 17)
        for (joint, xyz) in reference.enumerated() {
            for (axis, expected) in xyz.enumerated() {
                let indices = [NSNumber(value: joint), NSNumber(value: axis)]
                XCTAssertEqual(points[indices].doubleValue, expected,
                               accuracy: axis == 2 ? 0.005 : 1.0 / 192,
                               "joint \(joint), component \(axis)")
            }
        }
    }
}
