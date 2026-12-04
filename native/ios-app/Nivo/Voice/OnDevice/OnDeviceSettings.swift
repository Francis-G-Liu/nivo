import Foundation

/// Whether the local engine runs inside this app or keeps talking to the Mac's `bin/local-voice.mjs`.
/// The first read after an update keeps an existing server address in remote mode.
enum LocalVoiceMode: String, CaseIterable, Identifiable {
    case builtin
    case remote

    var id: String { rawValue }
    static let key = "voice.local.mode"

    static var saved: LocalVoiceMode {
        get {
            if let raw = UserDefaults.standard.string(forKey: key), let mode = LocalVoiceMode(rawValue: raw) {
                return mode
            }
            return LocalVoice.saved == nil ? .builtin : .remote
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    /// Writes the decision once, so a later read cannot disagree with the screen the person saw.
    static func migrate() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: key) == nil else { return }
        defaults.set((LocalVoice.saved == nil ? LocalVoiceMode.builtin : .remote).rawValue, forKey: key)
    }

    var title: String {
        switch self {
        case .builtin: AppLocalization.text(LocalizedStringResource("On This iPhone"))
        case .remote: AppLocalization.text(LocalizedStringResource("Remote Mac"))
        }
    }
}

/// Which model runs the built-in conversation: Apple's on-device speech and Apple Intelligence, the
/// model already chosen in Settings › Models, or a scripted conversation for tests and demos.
enum LocalVoiceBackend: String, CaseIterable, Identifiable {
    case apple
    case configured
    case mock

    var id: String { rawValue }
    static let key = "voice.local.backend"

    static var saved: LocalVoiceBackend {
        get { UserDefaults.standard.string(forKey: key).flatMap(LocalVoiceBackend.init(rawValue:)) ?? .apple }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    var title: String {
        switch self {
        case .apple: AppLocalization.text(LocalizedStringResource("Apple On-Device"))
        case .configured: AppLocalization.text(LocalizedStringResource("Configured Model"))
        case .mock: AppLocalization.text(LocalizedStringResource("Mock"))
        }
    }

    /// The model named in the session and the log.
    var model: String {
        switch self {
        case .apple: return "apple-on-device"
        case .configured:
            let provider = ModelKeys.selectedProvider
            let id = provider.piModel(ModelKeys.selectedModel)?.id ?? ModelKeys.selectedModel
            return "\(provider.rawValue)/\(id)"
        case .mock: return "mock-realtime"
        }
    }
}

/// What the built-in service found when it looked at this iPhone, for the settings page.
struct OnDeviceCapability: Sendable {
    enum Level: Sendable, Equatable {
        case ready
        case unavailable(String)

        var isReady: Bool { self == .ready }
        var reason: String {
            switch self {
            case .ready: ""
            case .unavailable(let reason): reason
            }
        }
    }

    let speech: Level
    let model: Level
    let voice: Level

    var canTalk: Bool { speech.isReady && model.isReady }
}

enum OnDeviceSettings {
    /// The synthesizer's chosen voice identifier; empty asks for the language's default.
    static let voiceKey = "voice.apple.voice"

    static var voiceID: String {
        get {
            let id = UserDefaults.standard.string(forKey: voiceKey) ?? ""
            // A voice saved for another app language (or uninstalled since) must not keep speaking:
            // a cross-language voice reads the new language badly, so fall back to the default.
            guard !id.isEmpty,
                  AppleSpeechSynthesizer.voices(language: AppLocalization.language).contains(where: { $0.identifier == id })
            else { return "" }
            return id
        }
        set { UserDefaults.standard.set(newValue, forKey: voiceKey) }
    }

    static var isOnDevice: Bool {
        VoiceEngine.saved == .local && LocalVoiceMode.saved == .builtin
    }

    static var ios26Reason: String {
        AppLocalization.text(LocalizedStringResource("The on-device voice needs iOS 26 or later with Apple Intelligence turned on."))
    }

    /// The model chosen in Settings › Models, as the owner reads it ("DeepSeek · deepseek-flash").
    static var configuredModelName: String {
        "\(ModelKeys.selectedAccountName) · \(ModelKeys.selectedModelName)"
    }

    static func token() -> VoiceBridge.Token {
        let backend = LocalVoiceBackend.saved
        // The configured model is a text model with the phone's tools: like the Realtime voice, it
        // can act (do), not only open apps.
        let tools = backend == .configured ? ["get_ios_version", "look", "open_app", "do"] : OnDeviceProtocol.localTools
        return VoiceBridge.Token(value: "on-device", model: backend.model, local_tools: tools)
    }

    /// Builds the conversation's backend. Apple's needs iOS 26 and Apple Intelligence; the configured
    /// model needs a key and the phone's speech assets; the mock needs nothing, and is chosen only when
    /// the person picked it (or in tests).
    @MainActor
    static func makeBackend() throws -> VoiceBackend {
        switch LocalVoiceBackend.saved {
        case .mock:
            return MockVoiceBackend()
        case .configured:
            return try ConfiguredVoiceBackend.make(language: AppLocalization.language, voiceID: voiceID)
        case .apple:
            if #available(iOS 26.0, *) {
                return try AppleVoiceBackend.make(language: AppLocalization.language, voiceID: voiceID)
            }
            throw VoiceError.onDevice(ios26Reason)
        }
    }

    static func capability(language: String = AppLocalization.language) -> OnDeviceCapability {
        switch LocalVoiceBackend.saved {
        case .mock:
            return OnDeviceCapability(speech: .ready, model: .ready, voice: .ready)
        case .configured:
            // Speech in and out stay Apple's; only the thinking moves to the configured provider.
            return OnDeviceCapability(speech: AppleSpeechRecognizer.level(language: language),
                                      model: ConfiguredVoiceBackend.modelLevel(),
                                      voice: AppleSpeechSynthesizer.level(language: language))
        case .apple:
            if #available(iOS 26.0, *) {
                return AppleVoiceBackend.capability(language: language)
            }
            return OnDeviceCapability(speech: AppleSpeechRecognizer.level(language: language),
                                      model: .unavailable(ios26Reason),
                                      voice: AppleSpeechSynthesizer.level(language: language))
        }
    }
}
