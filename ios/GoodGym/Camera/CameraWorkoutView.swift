import AVFoundation
import SwiftUI
import UIKit

struct CameraWorkoutView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.openURL) private var openURL
    @StateObject private var camera: WorkoutCamera
    @State private var viewID = "side"
    @State private var displayedOrientation = WorkoutOrientation.portrait
    @State private var bodyweightSquat = false
    @State private var cadenceTarget: Int?
    @State private var finishing = false
    @State private var showPerformance = false
    private let onObservation: (CameraSetObservation) -> Void
    private var dismissOnFinish = false

    init(exerciseID: String, onFinish: @escaping (Int) -> Void) {
        self.init(exerciseID: exerciseID, onObservation: { observation in onFinish(observation.reps) })
        dismissOnFinish = true
    }

    init(exerciseID: String, onObservation: @escaping (CameraSetObservation) -> Void) {
        _camera = StateObject(wrappedValue: WorkoutCamera(exerciseID: exerciseID))
        self.onObservation = onObservation
    }

    var body: some View {
        ZStack {
            ZStack {
                Color.black
                CameraPreview(session: camera.session, mirrored: camera.mirrored, ready: camera.access == .ready) { orientation in
                    displayedOrientation = orientation
                    camera.setOrientation(orientation)
                }
                if camera.access == .ready && !camera.isPaused && displayedOrientation == camera.frame.orientation {
                    JointOverlay(frame: camera.frame, mirrored: camera.mirrored)
                }
            }
            .ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(CameraToolButton()).accessibilityLabel("取消本组")
                    Button { showPerformance = true } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(camera.rule?.title ?? WorkoutRepCounter.additionalTitles[camera.exerciseID] ?? "动作训练")
                                .font(.headline)
                            HStack(spacing: 3) {
                                Text(engineDescription)
                                Image(systemName: "chevron.down")
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("查看本机推理性能")
                    .popover(isPresented: $showPerformance) {
                        WorkoutPerformancePanel(report: camera.performance)
                            .presentationCompactAdaptation(.popover)
                    }
                    Spacer()
                    Button {
                        camera.voiceOn.toggle()
                    } label: {
                        Image(systemName: camera.voiceOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    }
                    .buttonStyle(CameraToolButton())
                    .accessibilityLabel(camera.voiceOn ? "关闭语音" : "开启语音")
                    VoiceWorkoutCommandsButton(onListeningChanged: { camera.setListening($0) }) { command in
                        switch command {
                        case .pause: camera.setPaused(true)
                        case .resume: camera.setPaused(false)
                        case .finish: finishSet()
                        }
                    }
                    if camera.canSwitch {
                        Button { camera.switchCamera() } label: { Image(systemName: "camera.rotate.fill") }
                            .buttonStyle(CameraToolButton())
                            .accessibilityLabel("切换前后摄像头")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.black.opacity(0.68))

                Spacer()
                if camera.access != .ready {
                    statusPanel
                }
                Spacer()

                VStack(alignment: .leading, spacing: 14) {
                    if camera.access == .ready {
                        HStack {
                            Picker("拍摄角度", selection: $viewID) {
                                Text("侧面").tag("side")
                                Text("正面").tag("front")
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 155)
                            .onChange(of: viewID) { _, value in camera.setView(value) }
                            if camera.exerciseID == "squat" {
                                Menu {
                                    Button("徒手深蹲") { bodyweightSquat = true; camera.setVariant("bodyweight_squat") }
                                    Button("其他深蹲") { bodyweightSquat = false; camera.setVariant(nil) }
                                } label: {
                                    Text(bodyweightSquat ? "徒手" : "变式").font(.subheadline)
                                }.accessibilityLabel("选择深蹲变式")
                            }
                            Spacer()
                            Button(camera.isPaused ? "继续" : "暂停", systemImage: camera.isPaused ? "play.fill" : "pause.fill") {
                                camera.setPaused(!camera.isPaused)
                            }.buttonStyle(.bordered)
                        }
                        if camera.rule != nil {
                            HStack(alignment: .top) {
                                Menu {
                                    Button("关闭节奏目标") { selectCadence(nil) }
                                    ForEach(1...10, id: \.self) { seconds in
                                        Button("每 \(seconds) 秒完成一次") { selectCadence(seconds) }
                                    }
                                } label: {
                                    Label(cadenceTarget == nil ? "设节奏目标" : "节奏目标", systemImage: "metronome")
                                        .font(.subheadline)
                                }
                                if let target = cadenceTarget {
                                    Text(camera.frame.cadenceSummary ?? String(format: "两次计数间隔目标 %d 秒，容差 ±%.2g 秒", target, RepCadenceTracker.tolerance(for: Double(target))))
                                        .font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        Text(camera.isPaused ? "采集已暂停" : camera.frame.message)
                            .font(.callout.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(alignment: .center) {
                        Text("\(camera.frame.reps)").font(.system(size: 46, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("次").foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            camera.adjustManual(-1)
                        } label: { Image(systemName: "minus") }
                            .buttonStyle(CameraToolButton())
                            .disabled(camera.frame.manualReps == 0)
                            .accessibilityLabel("撤回一次手记")
                        Button("手记 +1") { camera.adjustManual(1) }.buttonStyle(.bordered)
                    }
                    Button(action: finishSet) {
                        Text("完成本组").fontWeight(.semibold).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.mint).foregroundStyle(.black)
                    .controlSize(.large).disabled(finishing)
                }
                .padding(20)
                .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 22))
                .padding(.horizontal, 12).padding(.bottom, 10)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { camera.activate(scene == .active) }
        .onDisappear { camera.activate(false) }
        .onChange(of: scene) { _, phase in camera.activate(phase == .active && !finishing) }
    }

    private func selectCadence(_ value: Int?) {
        cadenceTarget = value
        camera.setCadenceTarget(value.map(Double.init))
    }

    private func finishSet() {
        guard !finishing else { return }
        finishing = true
        camera.finish { observation in
            onObservation(observation)
            finishing = false
            if dismissOnFinish { dismiss() }
        }
    }

    private var engineDescription: String {
        guard camera.access == .ready else { return "训练现场" }
        if camera.frame.coreMLActive {
            if camera.frame.supportsCues { return "RTMPose 骨架 · 动作指导" }
            return camera.rule == nil ? "RTMPose 骨架 · 手动计次" : "RTMPose 骨架 · 规则计次"
        }
        return camera.rule == nil ? "Vision 骨架 · 手动计次" : "Vision 骨架 · 规则计次"
    }

    private var statusPanel: some View {
        VStack(spacing: 12) {
            switch camera.access {
            case .starting:
                ProgressView()
                Text("正在打开摄像头")
            case .denied:
                Image(systemName: "camera").font(.title)
                Text("允许使用摄像头，即可查看实时骨架。")
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }.buttonStyle(.bordered)
            case .unavailable(let reason):
                Text(reason)
                Button("重试") { camera.activate(true) }.buttonStyle(.bordered)
            case .ready: EmptyView()
            }
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 24)
    }
}

private struct WorkoutPerformancePanel: View {
    let report: WorkoutPerformanceSnapshot

    private func upper(_ value: Double?) -> String {
        value.map { "≤ \(Int(ceil($0))) ms" } ?? "—"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本组运行数据").font(.headline)
            if !report.detection.isEmpty { Text(report.detection).font(.caption).foregroundStyle(.secondary) }
            LabeledContent("运行时间", value: "\(Int(report.activeSeconds)) 秒")
            LabeledContent("有效骨架帧率", value: report.skeletonHz.map { String(format: "%.1f Hz", $0) } ?? "—")
            LabeledContent("有效 / 处理帧", value: "\(report.valid) / \(report.attempted)")
            LabeledContent("骨架推理 P50", value: upper(report.p50UpperMs))
            LabeledContent("骨架推理 P95", value: upper(report.p95UpperMs))
            LabeledContent("热状态", value: report.heat.label)
            if report.highestHeat != report.heat { LabeledContent("本组最高", value: report.highestHeat.label) }
            Text("按本组相机运行时间累计。有效帧需至少 4 个可见身体关节。推理耗时涵盖人体定位到骨架解码，显示和语音起播延迟需单独测量。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.subheadline).monospacedDigit().padding(16)
        .frame(idealWidth: 285, maxWidth: 310)
    }
}

private struct CameraToolButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).frame(width: 44, height: 44)
            .background(.white.opacity(configuration.isPressed ? 0.3 : 0.13), in: Circle())
    }
}

private final class WorkoutPreviewContainer: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var videoLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    var orientationChanged: ((WorkoutOrientation) -> Void)?
    private var orientation: WorkoutOrientation?

    override func layoutSubviews() {
        super.layoutSubviews()
        synchronizeOrientation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        synchronizeOrientation()
    }

    private func synchronizeOrientation() {
        guard let uiOrientation = window?.windowScene?.interfaceOrientation else { return }
        let value: WorkoutOrientation
        switch uiOrientation {
        case .portrait: value = .portrait
        case .portraitUpsideDown: value = .portraitUpsideDown
        case .landscapeLeft: value = .landscapeLeft
        case .landscapeRight: value = .landscapeRight
        default: return
        }
        if let connection = videoLayer.connection, connection.isVideoOrientationSupported,
           connection.videoOrientation != value.captureValue { connection.videoOrientation = value.captureValue }
        if value != orientation {
            orientation = value
            DispatchQueue.main.async { [weak self] in self?.orientationChanged?(value) }
        }
    }

    func configure(session: AVCaptureSession, mirror: Bool) {
        if videoLayer.session !== session {
            videoLayer.videoGravity = .resizeAspectFill
            videoLayer.session = session
        }
        guard let connection = videoLayer.connection else { return }
        synchronizeOrientation()
        if connection.isVideoMirroringSupported {
            if connection.automaticallyAdjustsVideoMirroring { connection.automaticallyAdjustsVideoMirroring = false }
            if connection.isVideoMirrored != mirror { connection.isVideoMirrored = mirror }
        }
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let mirrored: Bool
    let ready: Bool
    let orientationChanged: (WorkoutOrientation) -> Void
    func makeUIView(context: Context) -> WorkoutPreviewContainer { WorkoutPreviewContainer() }
    func updateUIView(_ uiView: WorkoutPreviewContainer, context: Context) {
        uiView.orientationChanged = orientationChanged
        if ready { uiView.configure(session: session, mirror: mirrored) }
    }
}

private struct JointOverlay: View {
    let frame: WorkoutFrame
    let mirrored: Bool
    private static let limbs = [(5, 6), (5, 7), (7, 9), (6, 8), (8, 10), (5, 11), (6, 12), (11, 12), (11, 13), (13, 15), (12, 14), (14, 16)]

    var body: some View {
        Canvas { context, size in
            guard frame.size.width > 0, frame.size.height > 0 else { return }
            let scale = max(size.width / frame.size.width, size.height / frame.size.height)
            let width = scale * frame.size.width, height = scale * frame.size.height
            func project(_ p: CGPoint) -> CGPoint {
                CGPoint(x: (mirrored ? 1 - p.x : p.x) * width + (size.width - width) / 2,
                        y: p.y * height + (size.height - height) / 2)
            }
            var lines = Path()
            for (a, b) in Self.limbs {
                guard let start = frame.joints[a], let end = frame.joints[b] else { continue }
                lines.move(to: project(start))
                lines.addLine(to: project(end))
            }
            context.stroke(lines, with: .color(.black.opacity(0.65)), lineWidth: 6)
            context.stroke(lines, with: .color(.mint), lineWidth: 3)
            for (idx, joint) in frame.joints where idx >= 5 {
                let p = project(joint)
                let circle = Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
                context.fill(circle, with: .color(.white))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
