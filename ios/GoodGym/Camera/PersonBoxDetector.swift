import CoreGraphics
import CoreML
import CoreVideo
import Foundation

/// Serial worker only. Returns all retained person boxes in unmirrored top-left source coordinates.
final class PersonBoxDetector {
    static let sha256 = "1450966de24902b18aada1a78913d7efd8fc8dcd51bd4d0d5591476bd4a38821"
    static let preprocessing = "yolox_bgr416_top_left_v1"
    static let selection = "coco_person_score030_nms065_top100_v2"
    private enum DetectorError: Error { case invalidFrame, invalidOutput }
    private let model: MLModel
    private let tensor: MLMultiArray
    private var geometry: DetectorLetterbox?

    static func loadIfAvailable() -> PersonBoxDetector? {
        guard let url = Bundle.main.url(forResource: "YOLOXNano", withExtension: "mlmodelc"),
              let model = try? MLModel(contentsOf: url, configuration: MLModelConfiguration()),
              let info = model.modelDescription.metadata[MLModelMetadataKey.creatorDefinedKey] as? [String: String],
              info["detector_sha256"] == sha256, info["preprocessing"] == preprocessing,
              info["selection"] == selection else { return nil }
        let description = model.modelDescription
        let required = [(description.inputDescriptionsByName["image"], [1, 3, 416, 416]),
                        (description.outputDescriptionsByName["boxes"], [3549, 4]),
                        (description.outputDescriptionsByName["scores"], [3549, 80])]
        guard required.allSatisfy({ feature, expected in
            guard let array = feature?.multiArrayConstraint else { return false }
            return array.dataType == .float32 && array.shape.map(\.intValue) == expected
        }) else { return nil }
        return try? PersonBoxDetector(model: model)
    }

    private init(model: MLModel) throws {
        self.model = model
        tensor = try MLMultiArray(shape: [1, 3, 416, 416], dataType: .float32)
    }

    func boxes(in buffer: CVPixelBuffer) throws -> [CGRect] {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        if geometry?.sourceWidth != w || geometry?.sourceHeight != h {
            geometry = DetectorLetterbox(sourceWidth: w, sourceHeight: h)
        }
        guard let geometry, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else {
            throw DetectorError.invalidFrame
        }
        try fillInput(buffer, geometry: geometry)
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: tensor)])
        let outputs = try model.prediction(from: input)
        guard let boxes = outputs.featureValue(for: "boxes")?.multiArrayValue,
              let scores = outputs.featureValue(for: "scores")?.multiArrayValue else { throw DetectorError.invalidOutput }
        let xy = boxes.dataPointer.assumingMemoryBound(to: Float.self)
        let probabilities = scores.dataPointer.assumingMemoryBound(to: Float.self)
        let bs = boxes.strides.map(\.intValue), ss = scores.strides.map(\.intValue)
        var candidates = [DetectorNMS.Candidate]()
        for anchor in 0..<3549 {
            let b = anchor * bs[0]
            let x1 = xy[b], y1 = xy[b + bs[1]], x2 = xy[b + bs[1] * 2], y2 = xy[b + bs[1] * 3]
            guard x1.isFinite, y1.isFinite, x2.isFinite, y2.isFinite, x2 > x1, y2 > y1 else { continue }
            let start = anchor * ss[0]
            for label in 0..<80 {
                let score = probabilities[start + label * ss[1]]
                if score > 0.3 && score.isFinite {
                    let box = CGRect(x: CGFloat(x1), y: CGFloat(y1), width: CGFloat(x2 - x1), height: CGFloat(y2 - y1))
                    candidates.append(.init(box: box, score: score, label: label, anchor: anchor))
                }
            }
        }
        return DetectorNMS.people(in: candidates).map { geometry.normalized($0) }
    }

    private func fillInput(_ buffer: CVPixelBuffer, geometry: DetectorLetterbox) throws {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw DetectorError.invalidFrame }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw DetectorError.invalidFrame }
        geometry.prepare(address.assumingMemoryBound(to: UInt8.self), rowBytes: CVPixelBufferGetBytesPerRow(buffer),
                         into: tensor.dataPointer.assumingMemoryBound(to: Float.self))
    }
}
