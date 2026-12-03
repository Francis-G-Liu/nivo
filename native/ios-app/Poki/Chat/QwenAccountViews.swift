import SwiftUI

/// Qwen Realtime's tile: the brand mark on the account's purple, the same size as the providers' tiles.
struct QwenTile: View {
    @ScaledMetric(relativeTo: .body) private var scaledSize: CGFloat = 29
    private let baseSize: CGFloat

    init(size: CGFloat = 29) {
        baseSize = size
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    private var size: CGFloat { min(baseSize * 1.5, max(baseSize * 0.9, scaledSize)) }

    var body: some View {
        Image("Provider-qwen").renderingMode(.template).resizable().scaledToFit().padding(size * 0.2)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: 0x615CED), in: .circle)
            .accessibilityHidden(true)
    }
}

/// One Qwen Realtime account in the Accounts list: what it is for, and whether it is the live voice now.
struct QwenAccountRow: View {
    private var usage: String {
        if VoiceEngine.saved == .qwen { return AppLocalization.text(LocalizedStringResource("Live Voice")) }
        return AppLocalization.text(LocalizedStringResource("Live voice only"))
    }

    var body: some View {
        HStack(spacing: 12) {
            QwenTile()
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: AppLocalization.text(LocalizedStringResource("Qwen Realtime")))
                Text(verbatim: usage).font(.footnote).foregroundStyle(Color(.secondaryLabel))
            }
        }
    }
}

/// One Qwen Realtime account: its key, workspace, region, model and voice; Test Connection; the way to
/// make it the live voice; Edit; and Delete.
struct QwenAccountDetail: View {
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var version = ModelKeys.saved
    @State private var testing = false
    @State private var result: QwenTestResult?
    @State private var confirmingDelete = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Type", value: AppLocalization.text(LocalizedStringResource("Qwen Realtime")))
                LabeledContent("API Key", value: QwenSettings.hasKey
                               ? AppLocalization.text(LocalizedStringResource("Saved"))
                               : AppLocalization.text(LocalizedStringResource("None")))
                LabeledContent("Workspace ID", value: QwenSettings.workspace.isEmpty
                               ? AppLocalization.text(LocalizedStringResource("None"))
                               : QwenSettings.workspace)
                LabeledContent("Region", value: QwenSettings.region.title)
                LabeledContent("Realtime Model", value: QwenSettings.model)
                LabeledContent("Voice", value: QwenSettings.voice)
                Button("Edit Account") { editing = true }
            }

            Section {
                if VoiceEngine.saved == .qwen {
                    LabeledContent {
                        Text(verbatim: AppLocalization.text(LocalizedStringResource("Yes")))
                    } label: {
                        SettingsLabel("Use for Live Voice", systemImage: "waveform")
                    }
                } else {
                    Button {
                        VoiceEngine.saved = .qwen
                        SettingsVault.save()
                        ModelKeys.saved += 1
                        version = ModelKeys.saved
                    } label: {
                        SettingsLabel("Use for Live Voice", systemImage: "waveform")
                    }
                    .disabled(!QwenSettings.isConfigured)
                }
            } header: {
                Text("Live Voice")
            } footer: {
                if QwenSettings.isConfigured {
                    Text("The chat's waveform button starts a conversation with Qwen Realtime. Dictation in the message field is unchanged.")
                } else {
                    Text("Add the API key and workspace first.")
                }
            }

            Section {
                Button(action: test) {
                    HStack {
                        Text(testing ? "Testing…" : "Test Connection")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(testing || !QwenSettings.isConfigured)
                .accessibilityIdentifier("qwen.test")
                if let result, !testing { QwenTestFeedback(result: result) }
            } footer: {
                Text("Opens one Realtime session with the saved account and closes it. Nothing is said or heard.")
            }

            Section {
                Button("Delete Account", role: .destructive) { confirmingDelete = true }
            } footer: {
                Text("The API key and settings are removed from this iPhone. If Qwen is the live voice now, live voice goes back to OpenAI; dictation is unchanged.")
            }
        }
        // Reads the version so the page redraws with the new key and engine, without rebuilding it.
        .background { Color.clear.accessibilityHidden(true).id(version) }
        .settingsPage()
        .navigationTitle(AppLocalization.text("Qwen Account"))
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: ModelKeys.changed)) { _ in version = ModelKeys.saved }
        .sheet(isPresented: $editing, onDismiss: { version = ModelKeys.saved }) { QwenAccountEditor() }
        .confirmationDialog("Delete the Qwen account?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Account", role: .destructive) {
                QwenSettings.remove()
                dismiss()
            }
        } message: {
            Text("The key and settings are removed from this iPhone.")
        }
    }

    private func test() {
        testing = true
        result = nil
        Task {
            do {
                let configuration = try QwenSettings.configuration()
                let model = try await QwenConnectionTest.run(configuration: configuration)
                result = .connected(model)
            } catch {
                result = .failed(VoiceError.reason(for: error))
            }
            testing = false
        }
    }
}

/// Add Account's Qwen sheet: the API key, workspace, region, model, voice, and an optional whole
/// address. Test Connection tries the values on the page; Save keeps them and makes Qwen the live
/// voice when nothing else can talk.
struct QwenAccountEditor: View {
    @Environment(\.dismiss) private var dismiss
    var onSave: () -> Void = {}

    @State private var key = ""
    @State private var workspace = QwenSettings.workspace
    @State private var region = QwenSettings.region
    @State private var model = QwenSettings.model
    @State private var voice = QwenSettings.voice
    @State private var endpoint = QwenSettings.endpointOverride
    @State private var testing = false
    @State private var result: QwenTestResult?
    @State private var failed = false
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("API key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("qwen.key")
                } header: {
                    Text("API Key")
                } footer: {
                    if QwenSettings.hasKey, key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("A key is saved. Leave this empty to keep it, or enter a new one to replace it.")
                    } else {
                        Text("Create a key in Alibaba Cloud Model Studio (百炼). It stays in this iPhone's Keychain.")
                    }
                }

                Section {
                    TextField("ws-…", text: $workspace)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("qwen.workspace")
                    Picker("Region", selection: $region) {
                        ForEach(QwenRegion.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("qwen.region")
                } header: {
                    Text("Workspace")
                } footer: {
                    Text("Copy the workspace from the realtime WebSocket URL in Model Studio: the first part of its host name. The region must be the one the key was created in.")
                }

                Section {
                    TextField("Realtime model", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("qwen.model")
                    TextField("Voice, such as Tina", text: $voice)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("qwen.voice")
                } header: {
                    Text("Model and Voice")
                } footer: {
                    Text("The default is \(QwenSettings.defaultModel) in Tina's voice. Qwen3.8's list also has Serena, Sunny and Dylan.")
                }

                Section {
                    DisclosureGroup("Advanced") {
                        TextField("wss://…/api-ws/v1/realtime?model=…", text: $endpoint)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("qwen.endpoint")
                    }
                } footer: {
                    Text("Optional. A whole Realtime address replaces the one built from the workspace and region, for a host Model Studio shows differently or for a local test server. Leave it empty for the standard address.")
                }

                if failed { Text("The keychain did not take the key. Try again.").foregroundStyle(Color(.systemRed)) }

                Section {
                    Button(action: test) {
                        HStack {
                            Text(testing ? "Testing…" : "Test Connection")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing || !canTest)
                    .accessibilityIdentifier("qwen.test")
                    if let result, !testing { QwenTestFeedback(result: result) }
                } footer: {
                    Text("Opens one Realtime session with the values above and closes it. Nothing is said or heard.")
                }
            }
            .navigationTitle(AppLocalization.text("Qwen Realtime"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(saved ? "Done" : "Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!canSave || testing).accessibilityIdentifier("qwen.save")
                }
            }
        }
    }

    /// The key a test uses: the one typed, else the saved one.
    private var effectiveKey: String {
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? (QwenSettings.key ?? "") : typed
    }

    private var validEndpoint: Bool {
        let text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || QwenSettings.endpoint(workspace: workspace, region: region, model: model, override: text) != nil
    }

    private var canSave: Bool {
        !effectiveKey.isEmpty && QwenSettings.validWorkspace(workspace) && validEndpoint
    }

    private var canTest: Bool { !effectiveKey.isEmpty && validEndpoint }

    private func test() {
        testing = true
        result = nil
        Task {
            do {
                let configuration = try QwenSettings.configuration(
                    key: effectiveKey, workspace: workspace, region: region,
                    model: model, voice: voice,
                    endpoint: endpoint.trimmingCharacters(in: .whitespacesAndNewlines))
                let accepted = try await QwenConnectionTest.run(configuration: configuration)
                result = .connected(accepted)
            } catch {
                result = .failed(VoiceError.reason(for: error))
            }
            testing = false
        }
    }

    private func save() {
        do {
            let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty { try QwenSettings.saveKey(typed) }
            QwenSettings.workspace = workspace
            QwenSettings.region = region
            QwenSettings.model = model
            QwenSettings.voice = voice
            QwenSettings.endpointOverride = endpoint
            QwenSettings.adoptEngineIfUnused()
            SettingsVault.save()
            ModelKeys.saved += 1
            key = ""
            saved = true
            onSave()
            dismiss()
        } catch {
            failed = true
        }
    }
}

/// What a Qwen Test Connection found: the model, or why it could not open.
enum QwenTestResult {
    case connected(String)
    case failed(String)
}

struct QwenTestFeedback: View {
    let result: QwenTestResult

    var body: some View {
        switch result {
        case .connected(let model):
            Label {
                Text(verbatim: AppLocalization.text(LocalizedStringResource("Connected · \(model)")))
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            .foregroundStyle(Color(.systemGreen))
            .font(.footnote)
            .accessibilityIdentifier("qwen.result")
        case .failed(let message):
            Label {
                Text(verbatim: message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(Color(.systemOrange))
            .font(.footnote)
            .accessibilityIdentifier("qwen.result")
        }
    }
}
