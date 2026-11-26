import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import CryptoKit
import Foundation

/// Coordinates are normalized to the original, upright and unmirrored camera image.
struct CombinedPoseResult {
    let joints: [Int: CGPoint]
    let cue: String?
}

private struct PoseCrop {
    let pixels: CGRect  // Full-frame pixels, origin at the upper left.
    let imageSize: CGSize

    init?(bounds: CGRect, buffer: CVPixelBuffer) {
        let clip = bounds.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clip.isNull, clip.width > 0, clip.height > 0 else { return nil }
        let size = CGSize(width: CGFloat(CVPixelBufferGetWidth(buffer)), height: CGFloat(CVPixelBufferGetHeight(buffer)))
        let width = clip.width * size.width
        let height = clip.height * size.height
        let cropWidth = max(width, height * 192 / 256) * 1.25
        let cropHeight = cropWidth * 256 / 192
        guard size.width > 0, size.height > 0, cropWidth.isFinite, cropHeight.isFinite else { return nil }
        pixels = CGRect(x: clip.midX * size.width - cropWidth / 2,
                        y: clip.midY * size.height - cropHeight / 2,
                        width: cropWidth, height: cropHeight)
        imageSize = size
    }

    func fullImagePoint(x: Double, y: Double) -> CGPoint {
        CGPoint(x: (pixels.minX + CGFloat(x) * pixels.width) / imageSize.width,
                y: (pixels.minY + CGFloat(y) * pixels.height) / imageSize.height)
    }

    func resizedImage(_ buffer: CVPixelBuffer) -> CIImage {
        // Core Image uses a lower-left origin. Zero-fill outside the captured frame.
        let bottom = imageSize.height - pixels.maxY
        let move = CGAffineTransform(translationX: -pixels.minX, y: -bottom)
        let resize = CGAffineTransform(scaleX: 192 / pixels.width, y: 256 / pixels.height)
        let area = CGRect(x: 0, y: 0, width: 192, height: 256)
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: area)
        return CIImage(cvPixelBuffer: buffer).transformed(by: move).transformed(by: resize)
            .composited(over: black).cropped(to: area)
    }
}

/// Confine the runner to the camera's serial processing queue.
final class CombinedPoseRunner {
    private struct Manifest: Decodable {
        let schema_version: Int
        let preprocessing: String
        let model_id: String
        let pose_sha256: String
        let exercise: String
        let view: String
        let criterion: String
        let required_joints: [Int]
        let threshold: Double
        let validated_for_cues: Bool?
        let release_approval_sha256: String?
    }

    private enum PredictionError: Error { case invalidBuffer, invalidOutput }

    private let model: MLModel
    private let manifest: Manifest?
    let usesCombinedGraph: Bool
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let canvas: CVPixelBuffer
    private let cropTensor: MLMultiArray
    private let emptyHistory: MLMultiArray
    private var history: MLMultiArray
    private var samples = 0
    private var lastTime: Double?
    private var previousBounds: CGRect?
    private var previousExercise: String?
    private var previousView: String?
    private var aboveSince: Double?
    private var belowSince: Double?
    private var announced = false
    private var lastCue: Double?

    var isPoseOnly: Bool { manifest == nil }

    static func loadIfAvailable() -> CombinedPoseRunner? {
        loadCombined() ?? loadPoseOnlyIfAvailable()
    }

    static func loadPoseOnlyIfAvailable() -> CombinedPoseRunner? {
        guard let url = Bundle.main.url(forResource: "RTMPoseTiny", withExtension: "mlmodelc"),
              let model = try? MLModel(contentsOf: url, configuration: MLModelConfiguration()),
              let metadata = model.modelDescription.metadata[MLModelMetadataKey.creatorDefinedKey] as? [String: String],
              metadata["preprocessing"] == "rtmpose_rgb_coco17_v1",
              metadata["pose_sha256"] == "a6c2f6a3896a4d51131d14d7a80a3d08b50f559af5a58a45d5b098aef510a70f",
              Self.matches(model.modelDescription.inputDescriptionsByName, ["crop": [1, 3, 256, 192]]),
              Self.matches(model.modelDescription.outputDescriptionsByName, ["keypoints": [17, 3]]) else { return nil }
        return try? CombinedPoseRunner(model: model, manifest: nil)
    }

    private static func loadCombined() -> CombinedPoseRunner? {
        guard let modelURL = Bundle.main.url(forResource: "FormCoach", withExtension: "mlmodelc"),
              let model = try? MLModel(contentsOf: modelURL, configuration: MLModelConfiguration()),
              let metadata = model.modelDescription.metadata[MLModelMetadataKey.creatorDefinedKey] as? [String: String],
              metadata["preprocessing"] == "rtmpose_rgb_coco17_v1",
              metadata["pose_sha256"] == "a6c2f6a3896a4d51131d14d7a80a3d08b50f559af5a58a45d5b098aef510a70f" else { return nil }

        let inputs = ["crop": [1, 3, 256, 192], "history": [31, 51]]
        let outputs = ["keypoints": [17, 3], "next_history": [31, 51],
                       "error_probability": [1], "observable": [1]]
        guard Self.matches(model.modelDescription.inputDescriptionsByName, inputs),
              Self.matches(model.modelDescription.outputDescriptionsByName, outputs) else { return nil }
        let url = Bundle.main.url(forResource: "FormCoachModel", withExtension: "json")
        let manifest = url.flatMap { try? Data(contentsOf: $0) }.flatMap { approvedManifest($0, metadata: metadata) }
        return try? CombinedPoseRunner(model: model, manifest: manifest)
    }

    private static func approvedManifest(_ data: Data, metadata: [String: String]) -> Manifest? {
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.schema_version == 1, manifest.validated_for_cues == true,
              metadata["validated_for_cues"] == "true",
              let digest = manifest.release_approval_sha256, metadata["release_approval_sha256"] == digest,
              digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              metadata["cue_manifest_sha256"] == SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined(),
              manifest.model_id.count == 64, metadata["model_id"] == manifest.model_id,
              metadata["preprocessing"] == manifest.preprocessing, metadata["pose_sha256"] == manifest.pose_sha256,
              !manifest.exercise.isEmpty, metadata["exercise"] == manifest.exercise,
              !manifest.view.isEmpty, metadata["view"] == manifest.view, metadata["criterion"] == manifest.criterion,
              !manifest.required_joints.isEmpty, manifest.required_joints.allSatisfy({ (0..<17).contains($0) }),
              manifest.threshold > 0, manifest.threshold <= 1 else { return nil }
        return manifest
    }

    private static func matches(_ features: [String: MLFeatureDescription], _ shapes: [String: [Int]]) -> Bool {
        Set(features.keys) == Set(shapes.keys) && shapes.allSatisfy { name, expected in
            guard let constraint = features[name]?.multiArrayConstraint else { return false }
            return constraint.shape.map(\.intValue) == expected && constraint.dataType == .float32
        }
    }

    private init(model: MLModel, manifest: Manifest?) throws {
        self.model = model
        self.manifest = manifest
        usesCombinedGraph = model.modelDescription.inputDescriptionsByName["history"] != nil
        let zeros = try MLMultiArray(shape: [31, 51], dataType: .float32)
        for i in 0..<zeros.count { zeros[i] = 0 }
        emptyHistory = zeros
        history = zeros
        cropTensor = try MLMultiArray(shape: [1, 3, 256, 192], dataType: .float32)
        var canvas: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        let status = CVPixelBufferCreate(nil, 192, 256, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &canvas)
        guard status == kCVReturnSuccess, let canvas else { throw PredictionError.invalidBuffer }
        self.canvas = canvas
    }

    func reset() {
        history = emptyHistory
        samples = 0
        lastTime = nil
        previousExercise = nil
        previousView = nil
        previousBounds = nil
        aboveSince = nil
        belowSince = nil
        announced = false
        lastCue = nil
    }

    func supportsCues(exerciseID: String, viewID: String) -> Bool {
        guard let manifest else { return false }
        return manifest.validated_for_cues == true && manifest.exercise == exerciseID &&
            manifest.view == viewID && manifest.criterion == "knee_moves_inward"
    }

    func predict(pixelBuffer: CVPixelBuffer, personBounds: CGRect, exerciseID: String,
                 viewID: String, timestamp: Double) throws -> CombinedPoseResult? {
        guard timestamp.isFinite, let crop = PoseCrop(bounds: personBounds, buffer: pixelBuffer) else {
            reset()
            return nil
        }
        let lostTrack = previousBounds.map { !$0.intersects(personBounds) } ?? false
        let timeJump = lastTime.map { timestamp <= $0 || timestamp - $0 > 0.2 } ?? false
        if lostTrack || timeJump || previousExercise != exerciseID || previousView != viewID {
            reset()
        }
        previousExercise = exerciseID
        previousView = viewID
        previousBounds = personBounds
        lastTime = timestamp

        try fillCrop(crop.resizedImage(pixelBuffer))
        var inputs = ["crop": MLFeatureValue(multiArray: cropTensor)]
        if usesCombinedGraph { inputs["history"] = MLFeatureValue(multiArray: history) }
        let features = try MLDictionaryFeatureProvider(dictionary: inputs)
        let outputs = try model.prediction(from: features)
        guard let points = outputs.featureValue(for: "keypoints")?.multiArrayValue else {
            throw PredictionError.invalidOutput
        }
        var joints = [Int: CGPoint]()
        for index in 0..<17 {
            let x = points[[NSNumber(value: index), 0]].doubleValue
            let y = points[[NSNumber(value: index), 1]].doubleValue
            let score = points[[NSNumber(value: index), 2]].doubleValue
            guard score.isFinite, score >= 0.30, (0...1).contains(x), (0...1).contains(y) else { continue }
            let point = crop.fullImagePoint(x: x, y: y)
            if (0...1).contains(point.x), (0...1).contains(point.y) { joints[index] = point }
        }
        guard let manifest else { return CombinedPoseResult(joints: joints, cue: nil) }
        guard let next = outputs.featureValue(for: "next_history")?.multiArrayValue,
              let probability = outputs.featureValue(for: "error_probability")?.multiArrayValue?[0].doubleValue,
              let observable = outputs.featureValue(for: "observable")?.multiArrayValue?[0].doubleValue,
              probability.isFinite, observable.isFinite else { throw PredictionError.invalidOutput }
        history = next
        samples = min(samples + 1, 32)
        let eligible = supportsCues(exerciseID: exerciseID, viewID: viewID) && samples == 32 && observable >= 0.5 &&
            manifest.required_joints.allSatisfy { joints[$0] != nil }
        let cue = feedback(manifest: manifest, eligible: eligible, probability: probability, at: timestamp)
        return CombinedPoseResult(joints: joints, cue: cue)
    }

    private func fillCrop(_ image: CIImage) throws {
        let bounds = CGRect(x: 0, y: 0, width: 192, height: 256)
        context.render(image, to: canvas, bounds: bounds, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        guard CVPixelBufferLockBaseAddress(canvas, .readOnly) == kCVReturnSuccess else {
            throw PredictionError.invalidBuffer
        }
        defer { CVPixelBufferUnlockBaseAddress(canvas, .readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(canvas) else { throw PredictionError.invalidBuffer }
        let bytes = source.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(canvas)
        let strides = cropTensor.strides.map(\.intValue)
        let out = cropTensor.dataPointer.assumingMemoryBound(to: Float32.self)
        for y in 0..<256 {
            let row = y * rowBytes
            for x in 0..<192 {
                let pixel = row + x * 4
                let offset = y * strides[2] + x * strides[3]
                out[offset] = (Float32(bytes[pixel + 2]) - 123.675) / 58.395
                out[offset + strides[1]] = (Float32(bytes[pixel + 1]) - 116.28) / 57.12
                out[offset + 2 * strides[1]] = (Float32(bytes[pixel]) - 103.53) / 57.375
            }
        }
    }

    private func feedback(manifest: Manifest, eligible: Bool, probability: Double, at time: Double) -> String? {
        guard eligible else {
            aboveSince = nil
            belowSince = nil
            return nil
        }
        if probability < manifest.threshold {
            aboveSince = nil
            belowSince = belowSince ?? time
            if let since = belowSince, time - since >= 0.5 { announced = false }
            return nil
        }
        belowSince = nil
        aboveSince = aboveSince ?? time
        guard let since = aboveSince, time - since >= 0.3, !announced,
              lastCue.map({ time - $0 >= 6 }) ?? true else { return nil }
        let cue: String
        switch manifest.criterion {
        case "knee_moves_inward":
            cue = "下次下蹲时，让膝盖沿脚尖方向移动。"
        default:
            return nil
        }
        announced = true
        lastCue = time
        return cue
    }
}
