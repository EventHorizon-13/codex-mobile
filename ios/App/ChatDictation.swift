@preconcurrency import AVFoundation
@preconcurrency import Speech
import Combine
import Foundation
import UIKit

// The tap runs on an audio thread, never on the main actor. Only append and
// endAudio cross that boundary. A late buffer must not reopen a finished stream.
private final class DictationFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard lock.try() else { return }
        defer { lock.unlock() }
        request?.append(buffer)
    }

    func finish() {
        lock.lock()
        let pending = request
        request = nil
        lock.unlock()
        pending?.endAudio()
    }
}

@MainActor
final class ChatDictation: ObservableObject {
    enum Phase: Equatable { case idle, authorizing, recording, finishing }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var localeIdentifier: String?
    @Published private(set) var needsSettings = false
    var listening: Bool { phase != .idle }

    private var generation = UUID()
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var engine: AVAudioEngine?
    private var feed: DictationFeed?
    private var audioActive = false
    private var observers: [NSObjectProtocol] = []
    private var deadline: Task<Void, Never>?
    private var update: (@MainActor (String) -> Void)?
    private var failure: (@MainActor (String) -> Void)?
    private var lastTranscript = ""

    // update receives the complete hypothesis, not a delta. Nothing here can
    // initiate a turn, send audio, write a file or append text to another draft.
    func start(localeIdentifier preferred: String? = nil,
               update: @escaping @MainActor (String) -> Void,
               failure: @escaping @MainActor (String) -> Void) async {
        guard phase == .idle, !Task.isCancelled else { return }
        let id = UUID()
        generation = id
        self.update = update
        self.failure = failure
        needsSettings = false
        phase = .authorizing
        observeInterruptions(id)

        guard let recognizer = Self.localRecognizer(preferred) else {
            fail(String(localized: "On-device dictation is unavailable for this language."))
            return
        }
        let authorized = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                continuation.resume(returning: status == .authorized)
            }
        }
        guard stillStarting(id) else { return }
        let microphone = authorized ? await microphoneAllowed() : false
        guard stillStarting(id) else { return }
        guard authorized, microphone else {
            needsSettings = true
            fail(String(localized: "Allow microphone and speech recognition access in Settings."))
            return
        }
        // Availability can change while system permission sheets are open.
        guard recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            fail(String(localized: "On-device dictation is unavailable for this language."))
            return
        }
        self.recognizer = recognizer
        localeIdentifier = recognizer.locale.identifier

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
            audioActive = true

            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                fail(String(localized: "The microphone is unavailable."))
                return
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            request.taskHint = .dictation
            let feed = DictationFeed(request)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
                feed.append(buffer)
            }
            self.feed = feed
            self.engine = engine

            recognizer.queue = .main
            recognition = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let ended = result?.isFinal == true || error != nil
                Task { @MainActor in
                    guard let self, self.generation == id else { return }
                    if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       text != self.lastTranscript {
                        self.lastTranscript = text
                        self.update?(text)
                    }
                    if ended, self.generation == id { self.complete() }
                }
            }
            engine.prepare()
            try engine.start()
            phase = .recording
            // Bound accidental open-mic time even when the recognizer stalls.
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.generation == id else { return }
                self.stop()
            }
        } catch {
            fail(String(localized: "The microphone is unavailable."))
        }
    }

    // An intentional stop closes capture immediately but allows the recognizer
    // to finalize the last syllables before returning control to the editor.
    func stop() {
        if phase == .authorizing { cancel(); return }
        guard phase == .recording else { return }
        phase = .finishing
        let id = generation
        deadline?.cancel()
        stopCapture()
        recognition?.finish()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.generation == id else { return }
            self.complete()
        }
    }

    // Context changes never wait for Speech. Keep already inserted editable
    // text but invalidate pending permissions, callbacks and final results.
    func cancel() {
        generation = UUID()
        deadline?.cancel()
        deadline = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        stopCapture()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
        update = nil
        failure = nil
        lastTranscript = ""
        localeIdentifier = nil
        phase = .idle
    }

    private func stillStarting(_ id: UUID) -> Bool {
        guard generation == id, phase == .authorizing else { return false }
        if Task.isCancelled { cancel(); return false }
        return true
    }

    private func stopCapture() {
        if let engine {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        feed?.finish()
        feed = nil
        if audioActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioActive = false
        }
    }

    private func complete() {
        if lastTranscript.isEmpty {
            fail(String(localized: "Dictation stopped before recognizing speech."))
        } else {
            cancel()
        }
    }

    private func fail(_ message: String) {
        let report = failure
        cancel()
        report?(message)
    }

    private func microphoneAllowed() async -> Bool {
        if #available(iOS 17, *) { return await AVAudioApplication.requestRecordPermission() }
        return await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { @Sendable allowed in
                continuation.resume(returning: allowed)
            }
        }
    }

    private func observeInterruptions(_ id: UUID) {
        let route = AVAudioSession.routeChangeNotification
        let oldDevice = AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        let names = [UIApplication.didEnterBackgroundNotification, AVAudioSession.interruptionNotification,
                     AVAudioSession.mediaServicesWereResetNotification, route]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { @Sendable [weak self] event in
                if name == route,
                   event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt != oldDevice {
                    return
                }
                Task { @MainActor in
                    guard let self, self.generation == id else { return }
                    self.cancel()
                }
            }
        }
    }

    // Match supported locales instead of relying on the region in .current
    // (a Chinese UI can have a non-Chinese region). Explicit language choices
    // never silently switch to a different language or a network recognizer.
    private static func localRecognizer(_ preferred: String?) -> SFSpeechRecognizer? {
        var candidates: [String]
        if let preferred, !preferred.isEmpty {
            candidates = [preferred]
        } else {
            candidates = Array(Locale.preferredLanguages.prefix(4)) + [Locale.current.identifier]
            if Bundle.main.preferredLocalizations.first == "zh-Hans" { candidates.insert("zh-CN", at: 0) }
        }
        let locales = SFSpeechRecognizer.supportedLocales().sorted { $0.identifier < $1.identifier }
        var attempted = Set<String>()
        for candidate in candidates {
            let desired = Locale(identifier: candidate)
            guard let language = desired.language.languageCode else { continue }
            let matching = locales.filter { available in
                available.language.languageCode == language &&
                (available.language.script == desired.language.script || desired.language.script == nil)
            }
            let region = desired.region ?? (language.identifier == "zh" ? Locale.Region("CN") : nil)
            let ordered = matching.filter { $0.region == region } + matching.filter { $0.region != region }
            for locale in ordered where attempted.insert(locale.identifier).inserted {
                if let recognizer = SFSpeechRecognizer(locale: locale),
                   recognizer.supportsOnDeviceRecognition, recognizer.isAvailable {
                    return recognizer
                }
            }
        }
        return nil
    }
}
