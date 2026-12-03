import Foundation

/// Which live voice Poki talks through: OpenAI's Realtime API (the one it has always used), a voice
/// server of the person's own (`bin/local-voice.mjs`), or Qwen Realtime at Alibaba Cloud with the
/// account saved in Settings › Models. The choice is kept in UserDefaults, survives a reinstall with
/// the other settings (SettingsVault), and is read when a conversation starts.
enum VoiceEngine: String, CaseIterable, Identifiable {
    case openAI = "openai"
    case local
    case qwen

    var id: String { rawValue }

    static let key = "voice.engine"

    static var saved: VoiceEngine {
        get { UserDefaults.standard.string(forKey: key).flatMap(VoiceEngine.init(rawValue:)) ?? .openAI }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    /// Shown in the settings picker, in Poki's language.
    var title: String {
        switch self {
        case .openAI: AppLocalization.text(LocalizedStringResource("OpenAI Realtime"))
        case .local: AppLocalization.text(LocalizedStringResource("Local Server"))
        case .qwen: AppLocalization.text(LocalizedStringResource("Qwen Realtime"))
        }
    }
}
