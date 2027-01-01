import AVFoundation
import Speech
import Observation

@MainActor @Observable
final class Dictation {
    var listening = false
    var busy = false
    var notice = ""
    private var token = UUID()
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var submitWhenFinal = false
    private var callback: ((String, Bool) -> Void)?

    func start(final: @escaping (String, Bool) -> Void) {
        guard !busy else { return }
        callback = final
        busy = true
        notice = "Preparing microphone…"
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-dictation-test") {
            listening = true
            notice = "Listening…"
            return
        }
        #endif
        let current = token
        Task { [self] in
            let permission = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard token == current else { return }
            guard permission == .authorized, let recognizer = SFSpeechRecognizer(locale: .current),
                  recognizer.isAvailable, recognizer.supportsOnDeviceRecognition,
                  await AVAudioApplication.requestRecordPermission() else {
                if token == current { stop("On-device speech unavailable. Type your idea below.") }
                return
            }
            guard token == current else { return }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .measurement)
                try session.setActive(true)
                let engine = AVAudioEngine()
                let input = engine.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.channelCount > 0, format.sampleRate > 0 else { throw URLError(.cannotDecodeRawData) }
                let request = SFSpeechAudioBufferRecognitionRequest()
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = false
                self.request = request
                self.engine = engine
                try input.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                    request.append(AVAudioPCMBuffer(copying: buffer))
                }
                recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    let transcript = result?.isFinal == true ? result?.bestTranscription.formattedString : nil
                    Task { @MainActor in
                        guard let self, self.token == current else { return }
                        if let transcript, !transcript.isEmpty {
                            self.complete(transcript)
                        } else if error != nil {
                            self.stop("Couldn’t hear that. Try again or type.")
                        }
                    }
                }
                engine.prepare()
                try engine.start()
                listening = true
                notice = "Listening…"
                timeout = Task {
                    try? await Task.sleep(for: .seconds(16))
                    if !Task.isCancelled { endAudio() }
                }
            } catch { stop("Microphone unavailable. Type your idea below.") }
        }
    }

    func create() {
        guard listening else { return }
        submitWhenFinal = true
        endAudio()
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-dictation-test") {
            complete("An amber moon")
        }
        #endif
    }

    private func complete(_ transcript: String) {
        let deliver = callback
        let shouldSubmit = submitWhenFinal
        stop()
        deliver?(transcript, shouldSubmit)
    }

    private func endAudio() {
        guard listening else { return }
        listening = false
        notice = "Finishing…"
        engine?.stop()
        request?.endAudio()
        timeout?.cancel()
        timeout = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { stop("No speech detected. Try again or type.") }
        }
    }

    func stop(_ message: String = "") {
        token = UUID()
        timeout?.cancel()
        timeout = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        recognition?.cancel()
        if engine != nil { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        engine = nil
        recognition = nil
        request = nil
        callback = nil
        submitWhenFinal = false
        listening = false
        busy = false
        notice = message
    }
}
