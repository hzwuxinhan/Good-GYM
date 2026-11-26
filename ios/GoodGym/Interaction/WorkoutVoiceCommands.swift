import AVFoundation
import Speech
import SwiftUI

enum WorkoutVoiceCommand {
    case pause, resume, finish

    init?(transcript: String) {
        let text = transcript.components(separatedBy: .punctuationCharacters.union(.whitespacesAndNewlines)).joined()
        switch text {
        case "暂停", "暂停训练": self = .pause
        case "继续", "继续训练", "恢复训练": self = .resume
        case "结束这组", "结束本组", "完成这组": self = .finish
        default: return nil
        }
    }
}

@MainActor
struct VoiceWorkoutCommandsButton: View {
    let onListeningChanged: (Bool) -> Void
    let onCommand: (WorkoutVoiceCommand) -> Void
    @StateObject private var listener = WorkoutCommandListener()

    init(onListeningChanged: @escaping (Bool) -> Void = { _ in },
         onCommand: @escaping (WorkoutVoiceCommand) -> Void) {
        self.onListeningChanged = onListeningChanged
        self.onCommand = onCommand
    }

    var body: some View {
        Button {
            if listener.listening { listener.cancel() }
            else { Task { await listener.listen(onCommand: onCommand) } }
        } label: {
            Label(listener.listening ? "取消聆听" : "语音口令",
                  systemImage: listener.listening ? "waveform.circle.fill" : "mic")
        }
        .accessibilityHint("可说暂停、继续或结束这组")
        .alert("语音口令", isPresented: Binding(get: { listener.message != nil },
                                               set: { if !$0 { listener.message = nil } })) {
            Button("好") { listener.message = nil }
        } message: { Text(listener.message ?? "") }
        .onChange(of: listener.listening) { _, value in onListeningChanged(value) }
        .onDisappear {
            listener.cancel()
            onListeningChanged(false)
        }
    }
}

@MainActor
private final class WorkoutCommandListener: ObservableObject {
    @Published private(set) var listening = false
    @Published var message: String?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let engine = AVAudioEngine()
    private var generation = UUID()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var tapInstalled = false
    private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    func listen(onCommand: @escaping (WorkoutVoiceCommand) -> Void) async {
        guard !listening else { return }
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            message = "此设备当前无法使用本机中文识别，可以用屏幕按钮控制训练。"
            return
        }
        let token = UUID()
        generation = token
        listening = true
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard token == generation else { return }
        guard speech == .authorized else { cancel(); message = "请在系统设置中允许语音识别。"; return }
        let mic = await AVAudioApplication.requestRecordPermission()
        guard token == generation else { return }
        guard mic else { cancel(); message = "请在系统设置中允许麦克风访问。"; return }
        do {
            let session = AVAudioSession.sharedInstance()
            previousAudio = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.contextualStrings = ["暂停", "继续", "结束这组"]
            self.request = request
            let node = engine.inputNode
            let format = node.outputFormat(forBus: 0)
            guard format.sampleRate > 0 && format.channelCount > 0 else {
                cancel(); message = "当前麦克风不可用。"; return
            }
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
            tapInstalled = true
            recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    if final, let text, let command = WorkoutVoiceCommand(transcript: text) {
                        self.cancel()
                        onCommand(command)
                    } else if final || failed {
                        self.cancel()
                        self.message = "没有识别到训练口令，可再次点按后说“暂停”“继续”或“结束这组”。"
                    }
                }
            }
            engine.prepare()
            try engine.start()
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, self?.generation == token else { return }
                self?.request?.endAudio()
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, self?.generation == token else { return }
                self?.cancel()
                self?.message = "本次聆听已结束。"
            }
        } catch {
            cancel()
            message = error.localizedDescription
        }
    }

    func cancel() {
        generation = UUID()
        timeout?.cancel(); timeout = nil
        if engine.isRunning { engine.stop() }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        request?.endAudio()
        recognition?.cancel()
        request = nil; recognition = nil
        if let previousAudio {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(previousAudio.0, mode: previousAudio.1, options: previousAudio.2)
            self.previousAudio = nil
        }
        listening = false
    }
}
