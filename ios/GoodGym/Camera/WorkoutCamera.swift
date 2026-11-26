import AVFoundation
import Combine
import CoreMedia
import UIKit
import Vision

extension WorkoutOrientation {
    var captureValue: AVCaptureVideoOrientation {
        switch self {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        }
    }
}

enum WorkoutCameraAccess: Equatable {
    case starting, denied, ready, unavailable(String)
}

/// Session changes, Vision, temporal state and counters share one serial queue.
final class WorkoutCamera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let observationID = UUID()
    let exerciseID: String
    let rule: WorkoutRepCounter.Rule?
    @Published private(set) var access = WorkoutCameraAccess.starting
    @Published private(set) var frame = WorkoutFrame()
    @Published private(set) var mirrored = false
    @Published private(set) var canSwitch = false
    @Published private(set) var isPaused = false
    @Published private(set) var performance = WorkoutPerformanceSnapshot()
    @Published var voiceOn = true {
        didSet { if !voiceOn { speaker.stopSpeaking(at: .immediate) } }
    }
    private var listeningForCommand = false
    private var screenActive = false

    private let worker = DispatchQueue(label: "goodgym.camera.session", qos: .userInitiated)
    private let video = AVCaptureVideoDataOutput()
    private let pose = VNDetectHumanBodyPoseRequest()
    private let people = VNDetectHumanRectanglesRequest()
    private let speaker = AVSpeechSynthesizer()
    private var runner: CombinedPoseRunner?
    private var boxDetector: PersonBoxDetector?
    private var attemptedModelLoad = false
    private var input: AVCaptureDeviceInput?
    private var visible = false
    private var pendingPermission = false
    private var paused = false
    private var interrupted = false
    private var viewID = "side"
    private var selectedVariant: String?
    private var counter = WorkoutRepCounter()
    private var cadence = RepCadenceTracker()
    private var cadenceEvidence: [RepCadenceEvidence] = []
    private let openedAt = ProcessInfo.processInfo.systemUptime
    private var lastCadenceSpokenAt = -Double.infinity
    private var visibleSides: [Int]?
    private var lastSourceTime: Double?
    private var lastBounds: CGRect?
    private var lastObservationSource: String?
    private var lastAnnouncedCue: String?
    private var visibleCue: String?
    private var lastSpokenAt = -Double.infinity
    private var lastCueAt = -Double.infinity
    private var autoCount = 0
    private var manualCount = 0
    private var profile = WorkoutPerformanceMeter()
    private var heat = WorkoutHeat.nominal
    private var lastProfileTime = -Double.infinity
    private var sampled = 0
    private var observable = 0
    private var observedSources = Set<String>()
    private var cues: [String] = []
    private var current = WorkoutFrame()

    init(exerciseID: String) {
        self.exerciseID = exerciseID
        rule = WorkoutRepCounter.rules[exerciseID]
        super.init()
        people.upperBodyOnly = false
        NotificationCenter.default.addObserver(self, selector: #selector(sessionInterrupted), name: AVCaptureSession.wasInterruptedNotification, object: session)
        NotificationCenter.default.addObserver(self, selector: #selector(sessionResumed), name: AVCaptureSession.interruptionEndedNotification, object: session)
        NotificationCenter.default.addObserver(self, selector: #selector(runtimeError), name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func activate(_ active: Bool) {
        screenActive = active
        if !active { speaker.stopSpeaking(at: .immediate) }
        worker.async {
            self.visible = active
            if active { self.synchronize() } else { self.stopCapture() }
        }
    }

    func setListening(_ value: Bool) {
        listeningForCommand = value
        if value { speaker.stopSpeaking(at: .immediate) }
    }

    func setPaused(_ desired: Bool) {
        speaker.stopSpeaking(at: .immediate)
        worker.async {
            guard self.paused != desired else { return }
            self.paused = desired
            let value = self.paused
            DispatchQueue.main.async { self.isPaused = value }
            if value { self.stopCapture() } else { self.synchronize() }
        }
    }

    func setView(_ value: String) {
        worker.async {
            guard self.viewID != value else { return }
            self.viewID = value
            self.clearTracking()
            self.publish()
        }
    }

    func setOrientation(_ orientation: WorkoutOrientation) {
        worker.async {
            guard self.current.orientation != orientation else { return }
            self.current.orientation = orientation
            self.orientOutput()
            self.clearTracking()
            self.publish()
        }
    }

    func setVariant(_ variant: String?) {
        worker.async {
            self.selectedVariant = variant
            self.clearTracking()
            self.publish()
        }
    }

    func setCadenceTarget(_ seconds: Double?) {
        worker.async {
            self.cadence.updateSelectedTarget(seconds)
            self.resetMotion()
            self.publish()
        }
    }

    func adjustManual(_ amount: Int) {
        worker.async {
            self.manualCount = max(0, self.manualCount + amount)
            self.resetMotion()
            self.publish()
        }
    }

    func finish(_ completion: @escaping (CameraSetObservation) -> Void) {
        speaker.stopSpeaking(at: .immediate)
        worker.async {
            var sources = self.observedSources
            if self.manualCount > 0 { sources.insert("manual") }
            let source = sources.count > 1 ? "mixed" : sources.first ?? "manual"
            let result = CameraSetObservation(
                id: self.observationID, reps: self.autoCount + self.manualCount, cameraReps: self.autoCount, manualReps: self.manualCount,
                sampledFrames: self.sampled, observableFrames: self.observable, source: source, modelCues: self.cues,
                cadence: self.cadenceEvidence
            )
            DispatchQueue.main.async { completion(result) }
        }
    }

    func switchCamera() {
        worker.async {
            guard let old = self.input else { return }
            let position: AVCaptureDevice.Position = old.device.position == .back ? .front : .back
            guard let device = Self.device(position), let newInput = try? AVCaptureDeviceInput(device: device) else { return }
            self.session.beginConfiguration()
            self.session.removeInput(old)
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.input = newInput
            } else if self.session.canAddInput(old) {
                self.session.addInput(old)
                self.input = old
            } else { self.input = nil }
            self.orientOutput()
            self.session.commitConfiguration()
            self.clearTracking()
            self.publish()
            self.publishLens()
            if self.input == nil { self.setAccess(.unavailable("镜头暂不可用，可继续手记本组。")) }
        }
    }

    private static func device(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    private func synchronize() {
        guard visible, !paused, !interrupted else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            guard !pendingPermission else { return }
            pendingPermission = true
            AVCaptureDevice.requestAccess(for: .video) { _ in
                self.worker.async { self.pendingPermission = false; self.synchronize() }
            }
        case .authorized:
            if input == nil, !configure() { return }
            if !attemptedModelLoad {
                attemptedModelLoad = true
                runner = CombinedPoseRunner.loadIfAvailable()
                if runner != nil { boxDetector = PersonBoxDetector.loadIfAvailable() }
                current.coreMLActive = runner != nil
                publish()
            }
            if !session.isRunning { session.startRunning() }
            if session.isRunning {
                profile.resume(at: ProcessInfo.processInfo.systemUptime)
                updateHeat()
                publishProfile(force: true)
            }
            setAccess(session.isRunning ? .ready : .unavailable("相机暂未启动，请重试或手记本组。"))
        default: setAccess(.denied)
        }
    }

    private func configure() -> Bool {
        guard let device = Self.device(.back) ?? Self.device(.front),
              let captureInput = try? AVCaptureDeviceInput(device: device) else {
            setAccess(.unavailable("没有可用摄像头。可用手记完成本组。"))
            return false
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard session.canAddInput(captureInput) else {
            setAccess(.unavailable("无法连接摄像头，可继续手记。"))
            return false
        }
        session.addInput(captureInput)
        if !session.outputs.contains(where: { $0 === video }) {
            guard session.canAddOutput(video) else {
                session.removeInput(captureInput)
                setAccess(.unavailable("无法读取视频，可继续手记。"))
                return false
            }
            video.alwaysDiscardsLateVideoFrames = true
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            video.setSampleBufferDelegate(self, queue: worker)
            session.addOutput(video)
        }
        input = captureInput
        orientOutput()
        publishLens()
        return true
    }

    private func orientOutput() {
        guard let connection = video.connection(with: .video) else { return }
        if connection.isVideoOrientationSupported { connection.videoOrientation = current.orientation.captureValue }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }

    private func publishLens() {
        let isFront = input?.device.position == .front
        let both = Self.device(.back) != nil && Self.device(.front) != nil
        DispatchQueue.main.async { self.mirrored = isFront; self.canSwitch = both }
    }

    private func setAccess(_ value: WorkoutCameraAccess) {
        DispatchQueue.main.async { self.access = value }
    }

    private func stopCapture() {
        profile.pause(at: ProcessInfo.processInfo.systemUptime)
        publishProfile(force: true)
        if session.isRunning { session.stopRunning() }
        clearTracking()
        publish()
    }

    private func resetMotion() {
        counter.resetMotion()
        cadence.resetContinuity()
        visibleSides = nil
        current.cadenceSummary = nil
    }

    private func clearTracking() {
        resetMotion()
        runner?.reset()
        lastBounds = nil
        lastObservationSource = nil
        lastSourceTime = nil
        lastAnnouncedCue = nil
        visibleCue = nil
        current.joints = [:]
        current.message = "请将手机放稳，让全身进入画面"
    }

    @objc private func sessionInterrupted(_ notification: Notification) {
        worker.async {
            self.interrupted = true
            self.profile.pause(at: ProcessInfo.processInfo.systemUptime)
            self.publishProfile(force: true)
            self.clearTracking()
            self.publish()
            self.setAccess(.unavailable("摄像头被系统暂停，恢复后将继续本组。"))
        }
    }

    @objc private func sessionResumed(_ notification: Notification) {
        worker.async { self.interrupted = false; self.synchronize() }
    }

    @objc private func runtimeError(_ notification: Notification) {
        let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
        worker.async {
            self.clearTracking()
            self.publish()
            self.profile.pause(at: ProcessInfo.processInfo.systemUptime)
            self.publishProfile(force: true)
            if error?.code == .mediaServicesWereReset { self.synchronize() }
            else { self.setAccess(.unavailable("视频采集中断，可重试或手记本组。")) }
        }
    }

    private static let jointNames: [VNHumanBodyPoseObservation.JointName] = [
        .nose, .leftEye, .rightEye, .leftEar, .rightEar, .leftShoulder, .rightShoulder,
        .leftElbow, .rightElbow, .leftWrist, .rightWrist, .leftHip, .rightHip,
        .leftKnee, .rightKnee, .leftAnkle, .rightAnkle
    ]

    private func detectVision(_ handler: VNImageRequestHandler) throws -> [Int: CGPoint]? {
        try handler.perform([pose])
        let results = pose.results ?? []
        guard results.count == 1 else {
            current.message = results.isEmpty ? "请让全身进入画面" : "画面中有多人，请让训练者单独入镜"
            return nil
        }
        let recognized = try results[0].recognizedPoints(.all)
        var points: [Int: CGPoint] = [:]
        for (idx, name) in Self.jointNames.enumerated() {
            guard let point = recognized[name], point.confidence >= 0.45 else { continue }
            points[idx] = CGPoint(x: point.location.x, y: 1 - point.location.y)
        }
        return points
    }

    private func checkBounds(_ bounds: CGRect) {
        if let previous = lastBounds {
            let overlap = previous.intersection(bounds)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            let union = previous.width * previous.height + bounds.width * bounds.height - area
            if union <= 0 || area / union < 0.22 {
                resetMotion()
                runner?.reset()
                lastAnnouncedCue = nil
            }
        }
        lastBounds = bounds
    }

    private func personBoxes(buffer: CVPixelBuffer, handler: VNImageRequestHandler) throws -> [CGRect] {
        if let boxDetector {
            do { return try boxDetector.boxes(in: buffer) }
            catch {
                self.boxDetector = nil
                clearTracking()
            }
        }
        try handler.perform([people])
        return (people.results ?? []).filter { $0.confidence >= 0.45 }.map {
            let box = $0.boundingBox
            return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
    }

    private func estimate(buffer: CVPixelBuffer, time: Double) throws -> (points: [Int: CGPoint], cue: String?, source: String)? {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        if let runner {
            let candidates = try personBoxes(buffer: buffer, handler: handler)
            guard candidates.count == 1 else {
                current.message = candidates.isEmpty ? "请让全身进入画面" : "画面中有多人，请让训练者单独入镜"
                return nil
            }
            let bounds = candidates[0]
            checkBounds(bounds)
            do {
                if let result = try runner.predict(pixelBuffer: buffer, personBounds: bounds, exerciseID: selectedVariant ?? exerciseID, viewID: viewID, timestamp: time) {
                    let learned = !runner.isPoseOnly && boxDetector != nil
                    return (result.joints, learned ? result.cue : nil, learned ? "rtmpose" : "rtmpose_pose")
                }
            } catch {
                self.runner = runner.usesCombinedGraph ? CombinedPoseRunner.loadPoseOnlyIfAvailable() : nil
                resetMotion()
                lastAnnouncedCue = nil
            }
        }
        guard let joints = try detectVision(handler), !joints.isEmpty else { return nil }
        if let minX = joints.values.map(\.x).min(), let maxX = joints.values.map(\.x).max(),
           let minY = joints.values.map(\.y).min(), let maxY = joints.values.map(\.y).max() {
            checkBounds(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        }
        return (joints, nil, "vision")
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard visible, !paused, !interrupted, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let portrait = current.orientation == .portrait || current.orientation == .portraitUpsideDown
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        // Discard old-orientation buffers that were already in flight during rotation.
        guard (portrait && height >= width) || (!portrait && width >= height) else { return }
        let now = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard now.isFinite else { return }
        updateHeat()
        if !heat.runsInference {
            current.message = "设备温度高，识别已暂停，可继续手记。"
            if publishProfile() { publish() }
            return
        }
        if let previous = lastSourceTime {
            if now <= previous || now - previous > 0.5 { clearTracking() }
            else if now - previous < heat.minimumInterval { return }
            else if now - previous > 0.2 { resetMotion() }
        }
        lastSourceTime = now
        sampled += 1
        current.size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        current.message = "请让全身进入画面"
        var speech: String?
        let began = ProcessInfo.processInfo.systemUptime
        let estimate = try? self.estimate(buffer: buffer, time: now)
        let duration = ProcessInfo.processInfo.systemUptime - began
        let usableSkeleton = estimate.map { $0.points.keys.filter { $0 >= 5 }.count >= 4 } ?? false
        profile.record(seconds: duration, validPose: usableSkeleton)
        publishProfile()
        if let estimate {
            if let old = lastObservationSource, old != estimate.source {
                resetMotion()
                visibleCue = nil
                lastAnnouncedCue = nil
            }
            lastObservationSource = estimate.source
            current.joints = estimate.points
            current.coreMLActive = estimate.source.hasPrefix("rtmpose")
            current.supportsCues = heat.permitsGuidance && estimate.source == "rtmpose" && runner?.supportsCues(exerciseID: selectedVariant ?? exerciseID, viewID: viewID) == true
            var canHoldCue = false
            if let rule {
                let sides = rule.joints.indices.filter { i in rule.joints[i].allSatisfy { estimate.points[$0] != nil } }
                if let previous = visibleSides, previous != sides { resetMotion() }
                visibleSides = sides
                let result = counter.update(points: estimate.points, size: current.size, rule: rule, now: now)
                if result.visible {
                    canHoldCue = true
                    observedSources.insert(estimate.source)
                    observable += 1
                    current.message = current.supportsCues ? "正在观察动作" : "按关节角度计次"
                    if !heat.permitsGuidance { current.message = "设备较热，已降频，仅计次" }
                    if result.rep {
                        autoCount += 1
                        if now - lastCueAt >= 2 && now - lastCadenceSpokenAt >= 2 {
                            speech = "第\(autoCount + manualCount)次"
                        }
                        if heat.permitsGuidance, let event = cadence.recordAutomaticRep(at: now, elapsedSessionSeconds: ProcessInfo.processInfo.systemUptime - openedAt, repIndex: autoCount) {
                            cadenceEvidence.append(event)
                            current.cadenceSummary = event.summary
                            if let cue = event.cue, now - lastCueAt >= 2, now - lastCadenceSpokenAt >= 3 {
                                speech = cue
                                lastCadenceSpokenAt = now
                            }
                        }
                    }
                } else {
                    cadence.resetContinuity()
                    current.cadenceSummary = nil
                    current.message = rule.framing
                }
            } else { current.message = "本动作支持骨架预览，请手记次数" }
            if heat.permitsGuidance, let cue = estimate.cue {
                observedSources.insert(estimate.source)
                current.message = cue
                visibleCue = cue
                if lastAnnouncedCue != cue && now - lastSpokenAt >= 3 {
                    lastAnnouncedCue = cue
                    lastSpokenAt = now
                    cues.append(cue)
                    speech = cue
                }
                lastCueAt = now
            } else if let cue = visibleCue, canHoldCue && current.supportsCues && now - lastCueAt < 2.4 {
                current.message = cue
            } else {
                visibleCue = nil
                if now - lastCueAt > 1 { lastAnnouncedCue = nil }
            }
        } else {
            if !current.joints.isEmpty {
                DispatchQueue.main.async { self.speaker.stopSpeaking(at: .immediate) }
            }
            current.joints = [:]
            current.supportsCues = false
            resetMotion()
            runner?.reset()
            lastBounds = nil
            lastAnnouncedCue = nil
            visibleCue = nil
        }
        publish(speech: speech)
    }

    private func updateHeat() {
        let value: WorkoutHeat
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: value = .nominal
        case .fair: value = .fair
        case .serious: value = .serious
        case .critical: value = .critical
        @unknown default: value = .critical
        }
        profile.observeHeat(value)
        if value.runsInference != heat.runsInference || value.permitsGuidance != heat.permitsGuidance {
            clearTracking()
            current.supportsCues = false
            lastProfileTime = -.infinity
            DispatchQueue.main.async { self.speaker.stopSpeaking(at: .immediate) }
        }
        heat = value
    }

    @discardableResult
    private func publishProfile(force: Bool = false) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastProfileTime >= 1 else { return false }
        lastProfileTime = now
        let detector = runner == nil ? "Vision 身体姿态" : (boxDetector == nil ? "Vision 人体框 + RTMPose" : "YOLOX-nano + RTMPose")
        let report = profile.snapshot(at: now, heat: heat, detection: detector)
        DispatchQueue.main.async { self.performance = report }
        return true
    }

    private func publish(speech: String? = nil) {
        current.reps = autoCount + manualCount
        current.manualReps = manualCount
        let value = current
        DispatchQueue.main.async {
            self.frame = value
            guard let speech, self.screenActive, self.voiceOn, !self.listeningForCommand, !self.isPaused else { return }
            self.speaker.stopSpeaking(at: .immediate)
            let utterance = AVSpeechUtterance(string: speech)
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            self.speaker.speak(utterance)
        }
    }
}
