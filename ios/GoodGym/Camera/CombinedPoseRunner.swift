import CoreGraphics
import CoreML
import CoreVideo
import CryptoKit
import Foundation

/// Coordinates are normalized to the original, upright and unmirrored camera image.
struct CombinedPoseResult {
    let joints: [Int: CGPoint]
    let cue: String?
}

/// Confine the runner to the camera's serial processing queue.
final class CombinedPoseRunner {
    private struct Manifest: Decodable {
        let schema_version: Int
        let preprocessing: String
        let model_id: String
        let pose_sha256: String
        let detector_sha256: String?
        let detector_preprocessing: String?
        let detector_selection: String?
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
              manifest.detector_sha256 == PersonBoxDetector.sha256, metadata["detector_sha256"] == manifest.detector_sha256,
              manifest.detector_preprocessing == PersonBoxDetector.preprocessing,
              metadata["detector_preprocessing"] == manifest.detector_preprocessing,
              manifest.detector_selection == PersonBoxDetector.selection, metadata["detector_selection"] == manifest.detector_selection,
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
        guard timestamp.isFinite, let crop = PoseCrop(bounds: personBounds, sourceWidth: CVPixelBufferGetWidth(pixelBuffer),
                                                      sourceHeight: CVPixelBufferGetHeight(pixelBuffer)) else {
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

        try fillCrop(pixelBuffer, crop: crop)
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

    private func fillCrop(_ buffer: CVPixelBuffer, crop: PoseCrop) throws {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw PredictionError.invalidBuffer
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(buffer) else { throw PredictionError.invalidBuffer }
        crop.prepare(source.assumingMemoryBound(to: UInt8.self), rowBytes: CVPixelBufferGetBytesPerRow(buffer),
                     into: cropTensor.dataPointer.assumingMemoryBound(to: Float.self))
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
