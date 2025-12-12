import Foundation
import UIKit
import AVFoundation
import Vision
import CoreML

@objc
public class GoodGymPose: NSObject {
    @objc public static let shared = GoodGymPose()

    private var running = false
    private var captureSession: AVCaptureSession?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var coreMLModel: VNCoreMLModel?

    // Pose state tracking for rep detection
    private var lastPoseConfidence: Float = 0.0
    private var isInDownPosition = false
    private var lastRepTime: TimeInterval = 0.0
    private let minRepInterval: TimeInterval = 0.5 // min 0.5s between reps

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(start), name: Notification.Name("GoodGymPoseStartNotification"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stop), name: Notification.Name("GoodGymPoseStopNotification"), object: nil)
        setupModel()
    }

    private func setupModel() {
        // Load the first available CoreML model from the app bundle
        // Look for .mlmodelc in the app bundle (compiled CoreML format)
        if let modelURL = Bundle.main.urls(forResourcesWithExtension: "mlmodelc", subdirectory: nil)?.first {
            do {
                let compiledModelURL = modelURL
                let model = try VNCoreMLModel(for: MLModel(contentsOf: compiledModelURL))
                self.coreMLModel = model
            } catch {
                print("Failed to load CoreML model: \(error)")
            }
        }
    }

    @objc public func start() {
        guard !running else { return }
        running = true
        setupCaptureSession()
    }

    @objc public func stop() {
        running = false
        captureSession?.stopRunning()
        captureSession = nil
    }

    private func setupCaptureSession() {
        let session = AVCaptureSession()
        session.sessionPreset = .hd1280x720

        guard let frontCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
            print("No front camera available")
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: frontCamera)
            if session.canAddInput(input) {
                session.addInput(input)
            }

            let output = AVCaptureVideoDataOutput()
            output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "GoodGymPose.video"))
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            if session.canAddOutput(output) {
                session.addOutput(output)
            }

            self.captureSession = session
            self.videoOutput = output
            session.startRunning()
        } catch {
            print("Failed to setup capture session: \(error)")
        }
    }

    // MARK: - Pose Inference
    private func processSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard running, let model = coreMLModel else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNCoreMLRequest(model: model) { [weak self] request, error in
            if let error = error {
                print("Inference error: \(error)")
                return
            }
            self?.handleInferenceResults(request.results)
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .upMirrored)
        try? handler.perform([request])
    }

    private func handleInferenceResults(_ results: [Any]?) {
        guard let results = results else { return }

        // Parse pose keypoints from model output
        // This is a simplified example; adjust based on your model's output format
        // Typically RTMPose outputs confidence scores + keypoint coordinates
        var keypoints: [[Float]] = [] // Array of [x, y, confidence]

        for result in results {
            if let observation = result as? VNCoreMLFeatureValueObservation {
                // Extract and parse keypoints from the model output
                // This depends on your specific model output shape
                if let multiArray = observation.featureValue.multiArrayValue {
                    let flatArray = multiArray.dataPointer.assumingMemoryBound(to: Float.self)
                    let count = multiArray.count

                    // Parse based on model output format (e.g., RTMPose outputs [num_keypoints * 3])
                    for i in stride(from: 0, to: count, by: 3) {
                        if i + 2 < count {
                            let x = flatArray[i]
                            let y = flatArray[i + 1]
                            let conf = flatArray[i + 2]
                            keypoints.append([x, y, conf])
                        }
                    }
                }
            }
        }

        // Detect rep based on angle thresholds (simplified example)
        detectRepFromPose(keypoints)
    }

    private func detectRepFromPose(_ keypoints: [[Float]]) {
        // Example: detect squat using knee angle (keypoints 13 & 14 for knees)
        // This is a simplified heuristic; adapt based on your exercise requirements

        guard keypoints.count >= 17 else { return }

        // Get knee positions (example indices for COCO format)
        let leftKneeIdx = 13
        let rightKneeIdx = 14
        let leftHipIdx = 11
        let rightHipIdx = 12
        let leftAnkleIdx = 15
        let rightAnkleIdx = 16

        // Calculate knee angle (simplified: check if person is in "down" position)
        if keypoints[leftKneeIdx][2] > 0.5 && keypoints[rightKneeIdx][2] > 0.5 {
            let angle = estimateAngle(
                hip: [keypoints[leftHipIdx][0], keypoints[leftHipIdx][1]],
                knee: [keypoints[leftKneeIdx][0], keypoints[leftKneeIdx][1]],
                ankle: [keypoints[leftAnkleIdx][0], keypoints[leftAnkleIdx][1]]
            )

            let now = Date().timeIntervalSince1970

            // Simple state machine: if angle < 110 (down), if angle > 160 (up) -> rep
            if angle < 110 {
                isInDownPosition = true
            } else if angle > 160 && isInDownPosition && (now - lastRepTime) > minRepInterval {
                isInDownPosition = false
                lastRepTime = now
                emitRep()
            }
        }
    }

    private func estimateAngle(hip: [Float], knee: [Float], ankle: [Float]) -> Float {
        // Vector from hip to knee
        let v1 = (knee[0] - hip[0], knee[1] - hip[1])
        // Vector from knee to ankle
        let v2 = (ankle[0] - knee[0], ankle[1] - knee[1])

        // Dot product and magnitudes
        let dot = v1.0 * v2.0 + v1.1 * v2.1
        let mag1 = sqrt(v1.0 * v1.0 + v1.1 * v1.1)
        let mag2 = sqrt(v2.0 * v2.0 + v2.1 * v2.1)

        guard mag1 > 0 && mag2 > 0 else { return 0 }

        // Cosine of angle
        let cosAngle = dot / (mag1 * mag2)
        let angleRadians = acos(max(-1.0, min(1.0, cosAngle)))
        let angleDegrees = angleRadians * 180.0 / Float.pi

        return angleDegrees
    }

    private func emitRep() {
        let info: [String: Any] = ["reps": 1, "timestamp": Date().timeIntervalSince1970]
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name("GoodGymPoseRepNotification"), object: nil, userInfo: info)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate
extension GoodGymPose: AVCaptureVideoDataOutputSampleBufferDelegate {
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        processSampleBuffer(sampleBuffer)
    }
}
