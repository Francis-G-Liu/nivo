import AVFoundation
import SwiftUI

/// One voice in the spoken-voice gallery: a voice this iPhone installed, or the system default.
struct SpokenVoiceCard: Identifiable, Equatable {
    /// The voice's identifier. Empty is the phone's default voice for the language.
    let id: String
    let name: String
    /// The voice's language and, for a better-than-default voice, its quality.
    let detail: String
}

/// The gallery's cards, pure so they are tested without the phone's installed voices.
enum SpokenVoiceCatalog {
    /// The system default first, then the iPhone's voices for the interface language, best first.
    static func cards(language: String,
                      defaultName: String,
                      defaultDetail: String,
                      enhanced: String,
                      premium: String) -> [SpokenVoiceCard] {
        var cards = [SpokenVoiceCard(id: "", name: defaultName, detail: defaultDetail)]
        cards += AppleSpeechSynthesizer.voices(language: language).map { voice in
            SpokenVoiceCard(id: voice.identifier,
                            name: voice.name,
                            detail: detail(language: voice.language, quality: voice.quality,
                                           enhanced: enhanced, premium: premium))
        }
        return cards
    }

    static func detail(language: String, quality: AVSpeechSynthesisVoiceQuality,
                       enhanced: String, premium: String) -> String {
        switch quality {
        case .premium: "\(language) · \(premium)"
        case .enhanced: "\(language) · \(enhanced)"
        default: language
        }
    }
}

/// Plays a voice's sample without touching the conversation's own synthesizer, so a preview and a
/// running talk never share one. It speaks only when asked to; the gallery stops it on the way out.
final class SpokenVoicePreviewer: ObservableObject {
    private let synthesizer = AVSpeechSynthesizer()

    init() {
        synthesizer.usesApplicationAudioSession = true
    }

    func speak(_ text: String, language: String, voiceID: String? = nil) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AppleSpeechSynthesizer.voice(language: language, id: voiceID)
        utterance.volume = 1
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}

/// Choose the voice Poki speaks in, the way ChatGPT's voice picker works: swipe left or right and
/// each voice says a sample in the interface's language. The voice the person stops on is chosen for
/// the next conversation; tapping a card says it again.
struct SpokenVoicePicker: View {
    @Binding var selection: String
    let language: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var previewer = SpokenVoicePreviewer()
    @State private var current: String
    /// Loaded once, when the sheet first appears: the phone's voice list is slow to read and does not
    /// change while the sheet is open, and reading it on every parent render would jank the swiping.
    @State private var cards: [SpokenVoiceCard] = []

    init(selection: Binding<String>, language: String) {
        _selection = selection
        self.language = language
        _current = State(initialValue: selection.wrappedValue)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Text(verbatim: AppLocalization.text(LocalizedStringResource("Swipe left or right to hear each voice.")))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 28)
                    .padding(.top, 8)

                if cards.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TabView(selection: $current) {
                        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                            SpokenVoiceCardView(card: card,
                                                tint: Self.tints[index % Self.tints.count],
                                                isSelected: current == card.id) {
                                speak(card)
                            }
                            .padding(.horizontal, 24)
                            .padding(.bottom, 38)
                            .tag(card.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .always))
                }

                Text(verbatim: AppLocalization.text(LocalizedStringResource("The voice you stop on is used for the next conversation.")))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 8)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(AppLocalization.text(LocalizedStringResource("Spoken Voice")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.text(LocalizedStringResource("Done"))) { dismiss() }
                }
            }
            // Like the chat surfaces: a fixed sheet has no room past the standard sizes.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        // Swiping stays in the sheet's own state: the parent (whose body re-reads the phone's
        // voice list) re-renders once at dismissal, not on every page turn.
        .onChange(of: current) { _, new in
            speak(cards.first { $0.id == new })
        }
        .onAppear { load() }
        .onDisappear {
            if selection != current {
                selection = current
                // Now, not a second later: a sheet swiped away must keep the voice it landed on.
                SettingsVault.save()
            }
            previewer.stop()
        }
    }

    private func load() {
        guard cards.isEmpty else { return }
        cards = SpokenVoiceCatalog.cards(
            language: language,
            defaultName: AppLocalization.text(LocalizedStringResource("System Default")),
            defaultDetail: AppLocalization.text(LocalizedStringResource("This iPhone's default voice")),
            enhanced: AppLocalization.text(LocalizedStringResource("Enhanced")),
            premium: AppLocalization.text(LocalizedStringResource("Premium")))
        // A saved voice that is gone from this language's list (uninstalled, or another app
        // language's) stays saved: the sheet just opens on the first card, and nothing is
        // written until the person actually lands on a voice. Resetting `current` here would
        // write the binding at dismissal and erase the saved voice without any action.
        speak(cards.first { $0.id == current } ?? cards.first)
    }

    /// The sample is in the interface language, the language the gallery lists voices for.
    private var sample: String {
        AppLocalization.text(LocalizedStringResource("Hi, I'm Poki. What would you like me to do today?"))
    }

    private func speak(_ card: SpokenVoiceCard?) {
        guard let card else { return }
        previewer.speak(sample, language: language, voiceID: card.id.isEmpty ? nil : card.id)
    }

    private static let tints: [[Color]] = [
        [Color(red: 0.29, green: 0.36, blue: 0.90), Color(red: 0.55, green: 0.32, blue: 0.92)],
        [Color(red: 0.10, green: 0.58, blue: 0.72), Color(red: 0.13, green: 0.40, blue: 0.80)],
        [Color(red: 0.88, green: 0.40, blue: 0.33), Color(red: 0.82, green: 0.22, blue: 0.55)],
        [Color(red: 0.18, green: 0.60, blue: 0.42), Color(red: 0.08, green: 0.42, blue: 0.52)],
        [Color(red: 0.78, green: 0.52, blue: 0.14), Color(red: 0.70, green: 0.29, blue: 0.20)],
        [Color(red: 0.43, green: 0.38, blue: 0.86), Color(red: 0.75, green: 0.35, blue: 0.77)],
    ]
}

private struct SpokenVoiceCardView: View {
    let card: SpokenVoiceCard
    let tint: [Color]
    let isSelected: Bool
    let play: () -> Void

    private var replayLabel: some View {
        Label { Text(verbatim: AppLocalization.text(LocalizedStringResource("Tap to hear it again."))) }
            icon: { Image(systemName: "speaker.wave.2.fill") }
    }

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Image(systemName: "waveform")
                        .font(.system(size: 40, weight: .semibold))
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "play.circle")
                        .font(.title2)
                }
                Spacer(minLength: 0)
                Text(verbatim: card.name)
                    .font(.title2.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Text(verbatim: card.detail)
                    .font(.footnote)
                    .foregroundStyle(.white)
                replayLabel
                    .font(.caption)
                    .foregroundStyle(.white)
            }
            .foregroundStyle(.white)
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                LinearGradient(colors: tint, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 30, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .strokeBorder(.white.opacity(isSelected ? 0.95 : 0.18), lineWidth: isSelected ? 3 : 1)
            }
            .shadow(color: (tint.first ?? .clear).opacity(0.25), radius: 14, y: 8)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("voice.preview.card")
        .accessibilityLabel(card.name)
        .accessibilityValue(isSelected ? AppLocalization.text(LocalizedStringResource("Selected")) : "")
        .accessibilityHint(AppLocalization.text(LocalizedStringResource("Plays a sample of this voice.")))
    }
}
