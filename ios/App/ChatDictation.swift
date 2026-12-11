@preconcurrency import AVFoundation
@preconcurrency import Speech
import Combine
import Foundation

@MainActor
final class ChatDictation: ObservableObject {
    @Published private(set) var listening = false
    private let engine = AVAudioEngine()
    private var recognition: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var installedTap = false
    private var audioActive = false
    private var generation = UUID()

    func start(update: @escaping @MainActor (String) -> Void,
               failure: @escaping @MainActor (String) -> Void) async {
        guard !listening else { return }
        self.generation = UUID()
        let generation = self.generation
        guard let recognizer = SFSpeechRecognizer(locale: .current), recognizer.supportsOnDeviceRecognition else {
            failure(String(localized: "On-device dictation is unavailable for this language."))
            return
        }
        let authorized = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
        guard self.generation == generation else { return }
        guard authorized, await microphoneAllowed() else {
            failure(String(localized: "Allow microphone and speech recognition access in Settings."))
            return
        }
        guard self.generation == generation else { return }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            audioActive = true
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                throw DictationError.unavailable
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            self.request = request
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
            installedTap = true
            engine.prepare()
            try engine.start()
            listening = true
            recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    if let text { update(text) }
                    if failed && text == nil && self.listening {
                        failure(String(localized: "Dictation stopped before recognizing speech."))
                    }
                    if final || failed { self.stop() }
                }
            }
        } catch {
            stop()
            failure(error.localizedDescription)
        }
    }

    func stop() {
        generation = UUID()
        if engine.isRunning { engine.stop() }
        if installedTap {
            engine.inputNode.removeTap(onBus: 0)
            installedTap = false
        }
        request?.endAudio()
        recognition?.cancel()
        recognition = nil
        request = nil
        listening = false
        if audioActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioActive = false
        }
    }

    private func microphoneAllowed() async -> Bool {
        if #available(iOS 17, *) {
            return await AVAudioApplication.requestRecordPermission()
        }
        return await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { allowed in continuation.resume(returning: allowed) }
        }
    }

    private enum DictationError: LocalizedError {
        case unavailable
        var errorDescription: String? { String(localized: "The microphone is unavailable.") }
    }
}
