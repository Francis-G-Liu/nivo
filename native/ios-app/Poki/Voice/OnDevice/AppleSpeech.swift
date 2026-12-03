import AVFoundation
import Foundation
import Speech

/// Turns a spoken turn into text on this iPhone. The recognizer only ever runs on device: a locale
/// whose assets are missing reports itself unavailable instead of quietly sending audio to Apple.
protocol SpeechTranscribing: Sendable {
    func prepare() async throws
    func transcribe(_ pcm: Data, language: String) async throws -> String
    func close() async
}

actor AppleSpeechRecognizer: SpeechTranscribing {
    private let language: String
    private let recognizer: SFSpeechRecognizer
    private var task: SFSpeechRecognitionTask?
    private var waiter: Waiter?
    private var timeout: Task<Void, Never>?
    private var closed = false

    init(language: String) throws {
        guard let identifier = Self.localeIdentifier(for: language),
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)) else {
            throw VoiceError.onDevice(AppLocalization.text(LocalizedStringResource("On-device speech recognition is not available for this language.")))
        }
        self.language = language
        self.recognizer = recognizer
    }

    static func localeIdentifier(for language: String) -> String? {
        switch language {
        case "en": "en-US"
        case "zh-Hans": "zh-CN"
        case "zh-Hant": "zh-TW"
        default: language.isEmpty ? nil : language
        }
    }

    static func level(language: String) -> OnDeviceCapability.Level {
        guard let identifier = localeIdentifier(for: language),
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)) else {
            return .unavailable(AppLocalization.text(LocalizedStringResource("On-device speech recognition is not available for this language.")))
        }
        guard recognizer.isAvailable else {
            return .unavailable(AppLocalization.text(LocalizedStringResource("Speech recognition is not available right now.")))
        }
        guard recognizer.supportsOnDeviceRecognition else {
            return .unavailable(AppLocalization.text(LocalizedStringResource("On-device speech recognition is not installed for this language. Download it in Settings › General › Keyboard › Dictation.")))
        }
        return .ready
    }

    func prepare() async throws {
        let status = SFSpeechRecognizer.authorizationStatus()
        let allowed: Bool
        if status == .notDetermined {
            allowed = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { answer in
                    continuation.resume(returning: answer == .authorized)
                }
            }
        } else {
            allowed = status == .authorized
        }
        guard allowed else {
            throw VoiceError.onDevice(AppLocalization.text(LocalizedStringResource("Poki needs speech recognition: allow it in Settings › Poki.")))
        }
        guard !closed else { throw CancellationError() }
        guard recognizer.supportsOnDeviceRecognition else { throw VoiceError.onDevice(Self.level(language: language).reason) }
    }

    func transcribe(_ pcm: Data, language: String) async throws -> String {
        guard !closed else { throw CancellationError() }
        cancelCurrent()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        if let buffer = Self.buffer(from: pcm) { request.append(buffer) }
        request.endAudio()

        let recognizer = self.recognizer
        do {
            let text = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let waiter = Waiter(continuation)
                    self.waiter = waiter
                    let task = recognizer.recognitionTask(with: request) { result, error in
                        if let error {
                            waiter.finish(.failure(error))
                        } else if let result, result.isFinal {
                            waiter.finish(.success(result.bestTranscription.formattedString))
                        }
                    }
                    self.task = task
                    self.timeout = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(10))
                        guard !Task.isCancelled else { return }
                        waiter.finish(.failure(VoiceError.timeout(AppLocalization.text(LocalizedStringResource("On-device speech recognition")))))
                        await self?.cancelCurrent()
                    }
                }
            } onCancel: {
                Task { await self.cancelCurrent() }
            }
            clearRecognition()
            return text
        } catch {
            clearRecognition()
            throw error
        }
    }

    func close() async {
        closed = true
        cancelCurrent()
    }

    private func clearRecognition() {
        timeout?.cancel()
        timeout = nil
        task = nil
        waiter = nil
    }

    private func cancelCurrent() {
        task?.cancel()
        waiter?.finish(.failure(CancellationError()))
        clearRecognition()
    }

    /// 24 kHz mono Int16 to the Float32 buffer SFSpeechRecognizer takes. No second audio engine and no
    /// second tap: the session already has the microphone's frames.
    static func buffer(from pcm: Data) -> AVAudioPCMBuffer? {
        let frames = pcm.count / 2
        guard frames > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            channel[i] = Float(OnDeviceProtocol.int16(pcm, at: i * 2)) / 32768
        }
        return buffer
    }
}

/// Resumes a continuation exactly once, whichever of the result, the timeout, or a cancel arrives first.
private final class Waiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?

    init(_ continuation: CheckedContinuation<String, Error>) {
        self.continuation = continuation
    }

    func finish(_ result: Result<String, Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<String, Error>? in
            let value = self.continuation
            self.continuation = nil
            return value
        }
        continuation?.resume(with: result)
    }
}

