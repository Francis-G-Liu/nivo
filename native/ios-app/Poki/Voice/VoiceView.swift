import AVFoundation
import SwiftUI

/// Talk to Poki: say what to do, Poki does it on this iPhone and answers out loud.
struct VoiceView: View {
    @Environment(AppModel.self) private var app
    /// Set when Voice is a sheet over Home: the Done button closes it.
    var close: (() -> Void)?
    /// Pushed in the Poki tab: no navigation stack or Done of its own.
    var embedded = false
    @State private var micDenied = false
    @AppStorage(FieldDictation.buttonKey) private var dictationButton = FieldDictation.buttonShown
    @AppStorage(VoiceEngine.key) private var engine = VoiceEngine.openAI
    @State private var localAddress = LocalVoice.saved?.base.absoluteString ?? ""
    @State private var localName = LocalVoice.name
    @State private var localRejected = false
    @State private var testing = false
    @State private var localStatus: LocalStatus?
    @AppStorage(LocalVoiceMode.key) private var localModeRaw = LocalVoiceMode.saved.rawValue
    @AppStorage(LocalVoiceBackend.key) private var localBackendRaw = LocalVoiceBackend.saved.rawValue
    @AppStorage(OnDeviceSettings.voiceKey) private var appleVoiceID = OnDeviceSettings.voiceID
    @State private var showingVoices = false
    @State private var qwenTesting = false
    @State private var qwenStatus: LocalStatus?
    @State private var qwenVersion = ModelKeys.saved

    private var localMode: LocalVoiceMode { LocalVoiceMode(rawValue: localModeRaw) ?? .builtin }
    private var localBackend: LocalVoiceBackend { LocalVoiceBackend(rawValue: localBackendRaw) ?? .apple }

    /// The chosen voice's name, as the Spoken Voice row shows it; empty means the phone's default.
    private var spokenVoiceName: String {
        if appleVoiceID.isEmpty {
            return AppLocalization.text(LocalizedStringResource("System Default"))
        }
        // Resolve by identifier, not by the language's list: a voice saved under another app
        // language is still a real voice, and OnDeviceSettings.voiceID falls back to the default
        // for sessions until it is picked again here.
        return AVSpeechSynthesisVoice(identifier: appleVoiceID)?.name ?? appleVoiceID
    }

    private var voice: VoiceModel { app.voice }

    /// What "Test Connection" found, in Poki's language, shown under the address.
    private enum LocalStatus { case connected(String), failed(String) }

    var body: some View {
        if embedded { form } else { NavigationStack { form.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { if let close { close() } else { dismiss() } } } } } }
    }

    private var form: some View {
        @Bindable var voice = voice
        return Form {
                // Voice runs in the chat (the waveform button for a live conversation, the microphone
                // beside it for dictation). This page says which engine runs it and keeps their options.
                Section {
                    Picker("Voice Engine", selection: $engine) {
                        ForEach(VoiceEngine.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("voice.engine")
                    LabeledContent {
                        Text(liveValue.text).foregroundStyle(liveValue.color)
                    } label: {
                        SettingsLabel("Live Voice", systemImage: "waveform")
                    }
                    if engine == .local {
                        Picker("Service Location", selection: $localModeRaw) {
                            ForEach(LocalVoiceMode.allCases) { mode in Text(mode.title).tag(mode.rawValue) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("voice.local.mode")

                        if localMode == .builtin {
                            Picker("Conversation Model", selection: $localBackendRaw) {
                                ForEach(LocalVoiceBackend.allCases) { backend in Text(backend.title).tag(backend.rawValue) }
                            }
                            .accessibilityIdentifier("voice.local.backend")

                            let capability = OnDeviceSettings.capability()
                            capabilityRow("Speech Recognition", capability.speech, id: "voice.local.capability.speech")
                            if localBackend == .configured {
                                modelRow(capability.model)
                            } else {
                                capabilityRow("Apple Intelligence", capability.model, id: "voice.local.capability.model")
                            }
                            capabilityRow("Voices Installed", capability.voice, id: "voice.local.capability.voice")

                            if localBackend != .mock {
                                Button { showingVoices = true } label: {
                                    LabeledContent {
                                        Text(verbatim: spokenVoiceName)
                                            .foregroundStyle(.secondary)
                                    } label: {
                                        SettingsLabel("Spoken Voice", systemImage: "waveform")
                                    }
                                }
                                .accessibilityIdentifier("voice.local.appleVoice")
                                .sheet(isPresented: $showingVoices) {
                                    SpokenVoicePicker(selection: $appleVoiceID, language: AppLocalization.language)
                                }
                            }
                        } else {
                            TextField("ws://192.168.1.10:47840/voice/…", text: $localAddress)
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .font(.body.monospaced())
                                .accessibilityIdentifier("voice.local.address")
                            TextField("Voice name (leave empty for the server's default)", text: $localName)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityIdentifier("voice.local.voice")
                            Button { saveLocal() } label: { SettingsRow(title: "Save", symbol: "checkmark") }
                                .disabled(localAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                                .accessibilityIdentifier("voice.local.save")
                            Button { Task { await testLocal() } } label: {
                                SettingsRow(title: testing ? "Testing…" : "Test Connection", symbol: "antenna.radiowaves.left.and.right")
                            }
                            .disabled(testing || LocalVoice(localAddress) == nil)
                            .accessibilityIdentifier("voice.local.test")
                            if localRejected {
                                Text("That is not a local voice server address. It looks like ws://192.168.1.10:47840/voice/ followed by a long code.")
                                    .font(.footnote).foregroundStyle(.orange)
                            }
                            if let localStatus {
                                switch localStatus {
                                case .connected(let text):
                                    Text(verbatim: text).font(.footnote).foregroundStyle(.secondary)
                                case .failed(let text):
                                    Text(verbatim: text).font(.footnote).foregroundStyle(.orange)
                                }
                            }
                            if LocalVoice.saved != nil {
                                Button(role: .destructive) {
                                    voice.removeLocal()
                                    localAddress = ""
                                    localName = ""
                                    localStatus = nil
                                    SettingsVault.save()
                                } label: { SettingsRow(title: "Remove Address", symbol: "trash") }
                            }
                        }
                    }
                    // Dictation runs on this iPhone with every model; its microphone sits beside Send.
                    Toggle(isOn: $dictationButton) { SettingsLabel("Show Dictation Button in Message Field", systemImage: "mic") }
                        .accessibilityIdentifier("voice.dictationButton")
                    Toggle(isOn: $voice.muted) { SettingsLabel("Mute Poki’s Voice", systemImage: "speaker.slash") }
                } footer: {
                    Group {
                        if micDenied { Text("Poki can't use the microphone. Allow it in Settings, Privacy, Microphone.").foregroundStyle(.orange) }
                        else if engine == .local {
                            if localMode == .builtin {
                                if localBackend == .configured {
                                    Text("Conversations use the model you chose in Settings › Models. Speech is recognized on this iPhone; the text of what you say, and the screen text look and do read, are sent to that model's provider. The answer is spoken by the system voice.")
                                } else {
                                    Text("The built-in voice recognizes speech, thinks and speaks on this iPhone. Speech and transcripts are not sent to a server. Apple On-Device requires iOS 26 or later and Apple Intelligence.")
                                }
                            } else {
                                Text("Run bin/local-voice.mjs on your computer and enter the address it prints. The microphone audio goes to that server, not to OpenAI.")
                            }
                            if voice.isOn { Text("A conversation already on its way keeps the engine it started with; the change applies to the next one.") }
                        } else if engine == .qwen {
                            if QwenSettings.isConfigured {
                                Text("Live voice runs on Qwen Realtime at Alibaba Cloud, straight from this iPhone: it listens, acts and answers out loud. The model and voice are in Settings › Models › Qwen Account. A conversation lasts at most 120 minutes.")
                                if voice.isOn { Text("A conversation already on its way keeps the engine it started with; the change applies to the next one.") }
                            } else {
                                Text("Qwen Realtime needs an API key and workspace in Settings › Models › Add Account. Dictation in the message field works without it.")
                            }
                        } else if voice.canTalkLive {
                            Text("In the chat, the waveform button starts a live conversation: Poki listens, acts and answers out loud, also while you are in another app. It ends by itself 8 seconds after an answer if nobody speaks. Tap End to stop sooner. The microphone in the message field only dictates.")
                        } else {
                            Text("A live conversation uses OpenAI’s Realtime voice, which needs an OpenAI API key in Settings › Models. Dictation in the message field works with every model.")
                        }
                    }
                    .settingsFooter()
                }
                if engine == .qwen {
                    Section {
                        NavigationLink { QwenAccountDetail() } label: {
                            SettingsRow(title: "Qwen Account", symbol: "person.crop.circle",
                                        value: QwenSettings.isConfigured ? QwenSettings.workspace : AppLocalization.text(LocalizedStringResource("Set Up Qwen")),
                                        warns: !QwenSettings.isConfigured)
                        }
                        .accessibilityIdentifier("voice.qwen.account")
                        LabeledContent {
                            Text(verbatim: QwenSettings.model).font(.footnote)
                        } label: { SettingsLabel("Realtime Model", systemImage: "waveform.circle") }
                        LabeledContent {
                            Text(verbatim: QwenSettings.voice).font(.footnote)
                        } label: { SettingsLabel("Voice", systemImage: "speaker.wave.2") }
                        Button { Task { await testQwen() } } label: {
                            SettingsRow(title: qwenTesting ? "Testing…" : "Test Connection", symbol: "antenna.radiowaves.left.and.right")
                        }
                        .disabled(qwenTesting || !QwenSettings.isConfigured)
                        .accessibilityIdentifier("voice.qwen.test")
                        if let qwenStatus {
                            switch qwenStatus {
                            case .connected(let text):
                                Text(verbatim: text).font(.footnote).foregroundStyle(.secondary)
                            case .failed(let text):
                                Text(verbatim: text).font(.footnote).foregroundStyle(.orange)
                            }
                        }
                    } footer: {
                        Text("Audio, transcripts and tool results go straight from this iPhone to Alibaba Cloud in the region you chose. No screenshots are sent, and the API key stays in this iPhone’s Keychain.")
                            .settingsFooter()
                    }
                }
                #if canImport(ScreenCaptureKit)
                if #available(iOS 27, *) {
                    AppAudioSettings(talkIsOn: voice.isOn)
                }
                #endif
                ActionButtonSection()
            }
            .navigationTitle(AppLocalization.text("Dictation & Mute"))
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: engine) { _, _ in SettingsVault.save() }
            .onChange(of: localModeRaw) { _, _ in SettingsVault.save() }
            .onChange(of: localBackendRaw) { _, _ in SettingsVault.save() }
            .onChange(of: appleVoiceID) { _, _ in SettingsVault.save() }
            .background { Color.clear.accessibilityHidden(true).id(qwenVersion) }
            .onReceive(NotificationCenter.default.publisher(for: ModelKeys.changed)) { _ in qwenVersion = ModelKeys.saved }
    }

    @ViewBuilder
    private func capabilityRow(_ title: LocalizedStringKey, _ level: OnDeviceCapability.Level, id: String) -> some View {
        LabeledContent {
            Text(verbatim: level.isReady ? AppLocalization.text(LocalizedStringResource("Available")) : level.reason)
                .font(.footnote)
                .foregroundStyle(level.isReady ? Color.green : Color.orange)
        } label: {
            SettingsLabel(title, systemImage: level.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        }
        .accessibilityIdentifier(id)
    }

    /// The configured model's own row: its name when it can run, or what is missing.
    @ViewBuilder
    private func modelRow(_ level: OnDeviceCapability.Level) -> some View {
        LabeledContent {
            Text(verbatim: level.isReady ? OnDeviceSettings.configuredModelName : level.reason)
                .font(.footnote)
                .foregroundStyle(level.isReady ? Color.secondary : Color.orange)
        } label: {
            SettingsLabel("Model", systemImage: level.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        }
        .accessibilityIdentifier("voice.local.capability.model")
    }

    /// The engine's own state: the on-device backend, remote server, OpenAI key, ChatGPT or Mac bridge.
    private var liveValue: (text: String, color: Color) {
        if engine == .local, localMode == .builtin {
            let capability = OnDeviceSettings.capability()
            let what = localBackend == .configured ? OnDeviceSettings.configuredModelName : localBackend.title
            let title = AppLocalization.text(LocalizedStringResource("On This iPhone · \(what)"))
            return (title, capability.canTalk ? .secondary : .orange)
        }
        if engine == .local {
            guard let local = LocalVoice.saved else {
                return (AppLocalization.text(LocalizedStringResource("Remote Mac, no address")), .orange)
            }
            return (AppLocalization.text(LocalizedStringResource("Local Server at \(local.display)")), .secondary)
        }
        if engine == .qwen {
            guard QwenSettings.isConfigured else {
                return (AppLocalization.text(LocalizedStringResource("Qwen Realtime, not set up")), .orange)
            }
            return (AppLocalization.text(LocalizedStringResource("Qwen Realtime · \(QwenSettings.model)")), .secondary)
        }
        if voice.usesChatGPTSubscription {
            return (CodexAccount.accessToken == nil ? AppLocalization.text(LocalizedStringResource("Sign In Again")) : "ChatGPT", .secondary)
        }
        if let account = VoiceDirect.account {
            return (account == .openai ? AppLocalization.text(LocalizedStringResource("OpenAI key")) : account.name, .secondary)
        }
        if voice.bridge != nil { return (AppLocalization.text(LocalizedStringResource("Voice bridge")), .secondary) }
        return (AppLocalization.text(LocalizedStringResource("Not Available")), .orange)
    }

    private func saveLocal() {
        localRejected = !voice.setLocal(localAddress)
        guard !localRejected else { return }
        LocalVoice.name = localName.trimmingCharacters(in: .whitespacesAndNewlines)
        localAddress = LocalVoice.saved?.base.absoluteString ?? localAddress
        localStatus = nil
        // Now, not a second later: Poki closed in between would get the old address back at its next launch.
        SettingsVault.save()
    }

    private func testLocal() async {
        guard let local = LocalVoice(localAddress) else {
            localRejected = true
            return
        }
        testing = true
        localStatus = nil
        defer { testing = false }
        do {
            let health = try await local.health()
            localStatus = .connected(health.mock == true
                ? AppLocalization.text(LocalizedStringResource("Connected · \(health.model) (mock)"))
                : AppLocalization.text(LocalizedStringResource("Connected · \(health.model)")))
        } catch {
            localStatus = .failed(AppLocalization.text(LocalizedStringResource("Cannot connect: \(VoiceError.reason(for: error))")))
        }
    }

    private func testQwen() async {
        qwenTesting = true
        qwenStatus = nil
        defer { qwenTesting = false }
        do {
            let configuration = try QwenSettings.configuration()
            let model = try await QwenConnectionTest.run(configuration: configuration)
            qwenStatus = .connected(AppLocalization.text(LocalizedStringResource("Connected · \(model)")))
        } catch {
            qwenStatus = .failed(AppLocalization.text(LocalizedStringResource("Cannot connect: \(VoiceError.reason(for: error))")))
        }
    }

    @Environment(\.dismiss) private var dismiss

    private var symbol: String {
        switch voice.phase {
        case .off: "waveform.slash"
        case .connecting: "antenna.radiowaves.left.and.right"
        case .listening, .hearing: "waveform"
        case .thinking: "hand.tap.fill"
        case .speaking: "speaker.wave.2.fill"
        case .lost: "exclamationmark.triangle.fill"
        }
    }

    private static func icon(_ role: VoiceLine.Role) -> String {
        switch role {
        case .you: "person.wave.2"
        case .poki: "pawprint.fill"
        case .tool: "hand.tap"
        case .note: "info.circle"
        }
    }
}

#if canImport(ScreenCaptureKit)
@available(iOS 27, *)
private struct AppAudioSettings: View {
    private let capture = AppAudioCapture.shared
    let talkIsOn: Bool

    var body: some View {
        Section {
            if capture.buffer != nil {
                Button(role: .destructive) { capture.stop() } label: {
                    SettingsLabel("Stop Listening to App Audio", systemImage: "stop.circle")
                }
                .accessibilityIdentifier("voice.stopAppAudio")
            } else {
                Button { capture.choose() } label: {
                    SettingsLabel("Listen to App Audio", systemImage: "waveform")
                }
                .disabled(capture.isTransitioning || talkIsOn)
                .accessibilityIdentifier("voice.startAppAudio")
            }
        } footer: {
            if capture.didFail {
                Text("App audio capture is unavailable.")
                    .foregroundStyle(.orange)
            } else {
                Text("Share your screen to let Poki hear app audio during your next voice conversation. Poki keeps the last minute on this iPhone and sends only the transcript to answer your question. Phone actions are off during that conversation.")
            }
        }
    }
}
#endif

/// Voice's rows on Settings › Advanced: how long the last answer took, and the voice bridge on a Mac
/// (live voice without an OpenAI key on this iPhone). They were Voice's own Advanced.
struct VoiceAdvancedRows: View {
    @Environment(AppModel.self) private var app
    @State private var bridgeText = ""
    @State private var editingBridge = false
    @State private var bridgeRejected = false
    @State private var removingBridge = false
    /// The Mac bridge belongs to the OpenAI engine: with the others the rows would only mislead.
    @AppStorage(VoiceEngine.key) private var engine = VoiceEngine.openAI

    private var voice: VoiceModel { app.voice }

    var body: some View {
        if let ms = voice.lastTurnMS {
            LabeledContent { Text(verbatim: "\(ms) ms") } label: { SettingsLabel("Last Answer", systemImage: "timer") }
        }
        if engine != .openAI {
            EmptyView()
        } else if let bridge = voice.bridge, !editingBridge {
            LabeledContent { Text(bridge.display).font(.footnote.monospaced()) } label: { SettingsLabel("Mac Voice Bridge", systemImage: "macbook") }
            Button { bridgeText = bridge.base.absoluteString; bridgeRejected = false; editingBridge = true } label: {
                SettingsRow(title: "Change Address", symbol: "pencil")
            }
            // The address carries the bridge's secret and is kept through a reinstall (SettingsVault):
            // removing it here is the only way to take it off the iPhone.
            Button(role: .destructive) { removingBridge = true } label: {
                SettingsRow(title: "Remove Address", symbol: "trash")
            }
            .accessibilityIdentifier("voice.bridge.remove")
            .confirmationDialog("Remove the Mac voice bridge address?", isPresented: $removingBridge, titleVisibility: .visible) {
                Button("Remove Address", role: .destructive) {
                    voice.removeBridge()
                    bridgeText = ""
                    // Now, not a second later: Poki closed in between would get the address back at its next launch.
                    SettingsVault.save()
                }
            } message: {
                Text("Talk with Poki then needs an OpenAI API key, or the address entered again.")
            }
        } else {
            TextField("Mac voice bridge address", text: $bridgeText)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.body.monospaced())
                .onSubmit(saveBridge)
            Button(action: saveBridge) { SettingsRow(title: "Save Address", symbol: "checkmark") }
                .disabled(bridgeText.trimmingCharacters(in: .whitespaces).isEmpty)
            Text(bridgeRejected ? "That is not a voice bridge address. It looks like http://192.168.1.10:47830/voice/ followed by a long code." : "Optional, for live voice without an OpenAI key on this iPhone. Run bin/voice-bridge.mjs on your Mac and enter the address it gives.")
                .font(.allo(.footnote)).foregroundStyle(bridgeRejected ? Color.orange : Color.secondary)
        }
    }

    private func saveBridge() {
        bridgeRejected = !voice.setBridge(bridgeText)
        if !bridgeRejected { editingBridge = false }
    }
}

private extension View {
    /// Liquid Glass on iOS 26; the bordered prominent style before it.
    @ViewBuilder func prominentGlass() -> some View {
        if #available(iOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }
}
