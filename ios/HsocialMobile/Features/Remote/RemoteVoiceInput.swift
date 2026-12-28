import AVFoundation
import Foundation
import Observation
import Speech

/// iPhone 纯本机离线语音转文字引擎，供 4K 远程桌面悬浮指令栏直接输入自然语言或终端文本。
///
/// 安全与生命周期保障（P1-11）：
/// 1. 严格要求 `supportsOnDeviceRecognition == true` 且强制 `requiresOnDeviceRecognition = true`，
///    不支持端侧识别时直接中止并提示，绝不静默降级至云端识别。
/// 2. `.record` 类别不附加无效的 `.duckOthers` 选项。
/// 3. 显式状态机 (`idle / authorizing / listening / stopping`) + 单调 `recordingGeneration`：
///    任何异步授权期间的 `cancel()` / 页面离开 / 断线都会立即作废旧代际，旧识别回调绝不覆盖或重启录音。
@MainActor
@Observable
final class RemoteVoiceInput {
    enum State: Equatable {
        case idle
        case authorizing
        case listening
        case stopping
    }

    private(set) var state: State = .idle
    var transcript = ""
    private(set) var errorMessage: String?

    var isListening: Bool { state == .listening }
    var isAuthorizing: Bool { state == .authorizing }
    var isActive: Bool { state == .authorizing || state == .listening }
    /// 发生识别错误时禁止一键发送（尤其是「填入并回车」），避免把不完整或旧草稿发到终端。
    var canSendTranscript: Bool {
        errorMessage == nil && !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ObservationIgnored private var recordingGeneration: Int = 0
    @ObservationIgnored private var authTask: Task<Void, Never>?
    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?

    func toggle() {
        switch state {
        case .listening, .authorizing:
            stop()
        case .idle, .stopping:
            beginStartTask()
        }
    }

    private func beginStartTask() {
        authTask?.cancel()
        recordingGeneration += 1
        let gen = recordingGeneration
        errorMessage = nil
        transcript = ""
        state = .authorizing
        authTask = Task { [weak self] in
            await self?.start(gen: gen)
        }
    }

    private func start(gen: Int) async {
        guard recordingGeneration == gen, state == .authorizing else { return }

        let speechAllowed = await requestSpeechAuth()
        guard !Task.isCancelled, recordingGeneration == gen, state == .authorizing else { return }
        guard speechAllowed else {
            errorMessage = "请在系统设置中允许 hsocial 使用「语音识别」"
            state = .idle
            return
        }

        let micAllowed = await requestMicAuth()
        guard !Task.isCancelled, recordingGeneration == gen, state == .authorizing else { return }
        guard micAllowed else {
            errorMessage = "请在系统设置中允许 hsocial 使用「麦克风」"
            state = .idle
            return
        }

        let preferredLocale = Locale(identifier: Locale.preferredLanguages.first ?? "zh-CN")
        guard let rec = SFSpeechRecognizer(locale: preferredLocale) ?? SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              rec.isAvailable else {
            errorMessage = "当前设备语音识别暂不可用"
            state = .idle
            return
        }

        // P1-11A: 严格恪守本机离线识别隐私承诺，不支持端侧识别时绝不静默走云端网络。
        guard rec.supportsOnDeviceRecognition else {
            errorMessage = "当前设备或语言不支持本机离线语音识别，为保护隐私已停止录音"
            state = .idle
            return
        }

        tearDownAudioPipeline()
        recognizer = rec
        transcript = ""

        do {
            let session = AVAudioSession.sharedInstance()
            // P1-11B: `.record` 类别下不可传入仅用于播放类别的 `.duckOthers`。
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.requiresOnDeviceRecognition = true

            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                req.append(buffer)
            }

            engine.prepare()
            try engine.start()

            guard !Task.isCancelled, recordingGeneration == gen, state == .authorizing else {
                engine.stop()
                inputNode.removeTap(onBus: 0)
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                return
            }

            audioEngine = engine
            request = req
            state = .listening

            recognitionTask = rec.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self, self.recordingGeneration == gen else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                    }
                    if let error {
                        if self.state == .listening {
                            self.errorMessage = error.localizedDescription
                            self.finishPipeline(for: gen)
                        }
                    } else if result?.isFinal == true {
                        self.finishPipeline(for: gen)
                    }
                }
            }
        } catch {
            guard recordingGeneration == gen else { return }
            errorMessage = "无法启动麦克风：\(error.localizedDescription)"
            finishPipeline(for: gen)
        }
    }

    func stop() {
        recordingGeneration += 1
        authTask?.cancel()
        authTask = nil
        state = .stopping
        tearDownAudioPipeline()
        state = .idle
    }

    func cancel() {
        stop()
        transcript = ""
        errorMessage = nil
    }

    private func finishPipeline(for gen: Int) {
        guard recordingGeneration == gen else { return }
        state = .stopping
        tearDownAudioPipeline()
        state = .idle
    }

    private func tearDownAudioPipeline() {
        recognitionTask?.cancel()
        recognitionTask = nil
        request?.endAudio()
        request = nil
        if let engine = audioEngine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        audioEngine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func requestSpeechAuth() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    private func requestMicAuth() async -> Bool {
        await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
    }
}
