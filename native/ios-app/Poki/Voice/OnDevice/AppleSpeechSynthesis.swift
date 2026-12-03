import AVFoundation
import Foundation

/// Says Poki's answer with the iPhone's own voice. Sampling the synthesizer instead of writing its
/// buffers keeps the events tied to what the person actually hears: the session sends `stopped` only
/// once the voice has finished, and a barge-in stops it mid-sentence.
protocol SpeechSynthesizing: Sendable {
    func speak(_ text: String, language: String) async throws
    func stop() async
    func setVolume(_ value: Double) async
    func close() async
}

@MainActor
final class AppleSpeechSynthesizer: SpeechSynthesizing {
    private let synthesizer = AVSpeechSynthesizer()
    private let language: String
    private let voiceID: String?
    private var volume: Double = 1
    private var closed = false

    init(language: String, voiceID: String?) {
        self.language = language
        self.voiceID = voiceID
        synthesizer.usesApplicationAudioSession = true
    }

    func speak(_ text: String, language: String) async throws {
        guard !closed else { throw CancellationError() }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(language: language, id: voiceID)
        utterance.volume = Float(max(0, min(1, volume)))
        synthesizer.speak(utterance)

        // A voice that never starts (or a personal voice that cannot be used in an app) must not hold
        // the turn for ever. The estimate is generous: speaking takes longer than reading.
        let deadline = Date().addingTimeInterval(5 + Double(text.count) * 0.25)
        var began = false
        while true {
            if synthesizer.isSpeaking {
                began = true
            } else if began {
                return
            }
            guard !closed else {
                synthesizer.stopSpeaking(at: .immediate)
                throw CancellationError()
            }
            if Date() > deadline {
                synthesizer.stopSpeaking(at: .immediate)
                return
            }
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    func stop() async {
        synthesizer.stopSpeaking(at: .immediate)
    }

    func setVolume(_ value: Double) async {
        volume = value
    }

    func close() async {
        closed = true
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.delegate = nil
    }

    // MARK: Voices

    nonisolated static func identifier(for language: String) -> String {
        switch language {
        case "en": "en-US"
        case "zh-Hans": "zh-CN"
        case "zh-Hant": "zh-TW"
        default: language.isEmpty ? Locale.current.language.languageCode?.identifier ?? "en-US" : language
        }
    }

    nonisolated static func voice(language: String, id: String?) -> AVSpeechSynthesisVoice? {
        if let id, let voice = AVSpeechSynthesisVoice(identifier: id) { return voice }
        return AVSpeechSynthesisVoice(language: identifier(for: language))
    }

    /// The voices this iPhone can say the interface language in, best first.
    nonisolated static func voices(language: String) -> [AVSpeechSynthesisVoice] {
        let wanted = identifier(for: language)
        let short = String(wanted.prefix(2))
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == wanted || $0.language.hasPrefix(short + "-") }
            .sorted {
                if ($0.language == wanted) != ($1.language == wanted) { return $0.language == wanted }
                if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
                return $0.name < $1.name
            }
    }

    nonisolated static func level(language: String) -> OnDeviceCapability.Level {
        voices(language: language).isEmpty
            ? .unavailable(AppLocalization.text(LocalizedStringResource("No voice is installed for this language.")))
            : .ready
    }
}
