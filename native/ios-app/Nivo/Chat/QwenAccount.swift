import Foundation

/// A Qwen Realtime region: the part of the service host that decides where the conversation runs.
enum QwenRegion: String, CaseIterable, Identifiable {
    case beijing = "cn-beijing"
    case singapore = "ap-southeast-1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .beijing: AppLocalization.text(LocalizedStringResource("Beijing"))
        case .singapore: AppLocalization.text(LocalizedStringResource("Singapore"))
        }
    }
}

/// One Qwen Realtime session's settings, ready to open: the key, the host built from the workspace and
/// region, the model and voice, and the instructions and tools the phone runs.
struct QwenConfiguration {
    let key: String
    let workspace: String
    let region: QwenRegion
    let model: String
    let voice: String
    let endpoint: URL
    let instructions: String
    let tools: [[String: Any]]
}

/// The Qwen Realtime account: an Alibaba Cloud Model Studio (百炼) API key in the Keychain, and the
/// workspace, region, model and voice in UserDefaults. It is a live-voice account only, not a chat
/// provider: the key never reaches the chat, and the account has its own settings page.
enum QwenSettings {
    static let defaultModel = "qwen3.8-omni-flash-realtime"
    static let defaultVoice = "Tina"
    static let defaultRegion = QwenRegion.beijing

    /// The key's Keychain account, beside the chat providers' `model-key.<provider>` items.
    static let keychainAccount = "model-key.qwen"

    private static let workspaceKey = "models.qwen.workspace"
    private static let regionKey = "models.qwen.region"
    private static let modelKey = "models.qwen.model"
    private static let voiceKey = "models.qwen.voice"
    private static let endpointKey = "models.qwen.endpoint"

    static var workspace: String {
        get { trimmed(UserDefaults.standard.string(forKey: workspaceKey)) }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: workspaceKey) }
    }

    static var region: QwenRegion {
        get { UserDefaults.standard.string(forKey: regionKey).flatMap(QwenRegion.init(rawValue:)) ?? defaultRegion }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: regionKey) }
    }

    static var model: String {
        get {
            let saved = trimmed(UserDefaults.standard.string(forKey: modelKey))
            return saved.isEmpty ? defaultModel : saved
        }
        set {
            let text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(text.isEmpty ? defaultModel : text, forKey: modelKey)
        }
    }

    static var voice: String {
        get {
            let saved = trimmed(UserDefaults.standard.string(forKey: voiceKey))
            return saved.isEmpty ? defaultVoice : saved
        }
        set {
            let text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(text.isEmpty ? defaultVoice : text, forKey: voiceKey)
        }
    }

    /// A whole realtime address that replaces the one built from the workspace and region, for a host
    /// the console shows differently or for a local test server. Empty uses the standard address.
    static var endpointOverride: String {
        get { trimmed(UserDefaults.standard.string(forKey: endpointKey)) }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: endpointKey) }
    }

    /// The saved key, or nil when there is none. Empty Keychain data counts as none.
    static var key: String? {
        guard let data = try? Keychain.read(keychainAccount), let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static var hasKey: Bool { key != nil }

    /// An account live voice can run: a key and a workspace that builds a valid host.
    static var isConfigured: Bool { hasKey && validWorkspace(workspace) }

    /// The workspace becomes part of a host name, so it is held to letters, digits, `-` and `_`.
    static func validWorkspace(_ workspace: String) -> Bool {
        let text = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 128 else { return false }
        return text.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]*$"#, options: .regularExpression) != nil
    }

    static func saveKey(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try Keychain.write(Data(trimmed.utf8), account: keychainAccount)
        ModelKeys.saved += 1
    }

    static func removeKey() {
        Keychain.delete(keychainAccount)
        ModelKeys.saved += 1
    }

    /// The session address: a given override, else the workspace's host. The saved override is read by
    /// the saved-configuration callers, not here, so a form can test an empty Advanced field as empty.
    static func endpoint(workspace: String, region: QwenRegion, model: String, override: String? = nil) -> URL? {
        let replacement = trimmed(override)
        if !replacement.isEmpty {
            guard let url = URL(string: replacement), let scheme = url.scheme?.lowercased(),
                  ["ws", "wss"].contains(scheme), url.host() != nil else { return nil }
            return url
        }
        let workspace = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validWorkspace(workspace) else { return nil }
        var components = URLComponents()
        components.scheme = "wss"
        components.host = "\(workspace).\(region.rawValue).maas.aliyuncs.com"
        components.path = "/api-ws/v1/realtime"
        components.queryItems = [URLQueryItem(name: "model", value: model)]
        return components.url
    }

    /// A token in the shape the voice bridge hands out, so `VoiceModel` keeps its tools and follow-up
    /// logic. The Qwen link never uses `value` or `base`: it opens the configured address itself.
    static func token() throws -> VoiceBridge.Token {
        guard isConfigured else { throw VoiceError.qwenNotConfigured }
        return VoiceBridge.Token(value: "qwen", model: model, local_tools: ["get_ios_version", "look", "open_app", "do"])
    }

    /// The saved configuration, or a reason it cannot open.
    static func configuration() throws -> QwenConfiguration {
        try configuration(key: key ?? "", workspace: workspace, region: region, model: model, voice: voice, endpoint: endpointOverride)
    }

    /// A configuration from values on a form (Test Connection) or from the saved account.
    static func configuration(key: String, workspace: String, region: QwenRegion,
                              model: String, voice: String, endpoint override: String? = nil) throws -> QwenConfiguration {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let workspace = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw VoiceError.qwenNotConfigured }
        guard validWorkspace(workspace) else { throw VoiceError.qwen(AppLocalization.text(LocalizedStringResource("That Workspace ID is not valid. Copy it from the realtime URL in Model Studio."))) }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let voice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = endpoint(workspace: workspace, region: region, model: model.isEmpty ? defaultModel : model, override: override) else {
            throw VoiceError.qwen(AppLocalization.text(LocalizedStringResource("That is not a Qwen Realtime address. It looks like wss://….maas.aliyuncs.com/api-ws/v1/realtime?model=….")))
        }
        let language = AppleVoiceBackend.languageName(for: AppLocalization.language)
        return QwenConfiguration(
            key: key, workspace: workspace, region: region,
            model: model.isEmpty ? defaultModel : model,
            voice: voice.isEmpty ? defaultVoice : voice,
            endpoint: url,
            instructions: VoiceHistory.instructions(languageName: language),
            tools: QwenTools.all
        )
    }

    /// Uses Qwen for live voice when nothing else can: no OpenAI account and no Mac bridge, or a local
    /// engine with no server and no built-in voice. A working engine is left alone; the account page's
    /// button switches it.
    static func adoptEngineIfUnused() {
        guard VoiceEngine.saved != .qwen else { return }
        if VoiceEngine.saved == .local {
            if LocalVoice.saved == nil, LocalVoiceMode.saved != .builtin { VoiceEngine.saved = .qwen }
            return
        }
        if VoiceDirect.account == nil, VoiceBridge.saved == nil { VoiceEngine.saved = .qwen }
    }

    /// Deletes the key and every setting, and takes live voice back to OpenAI if Qwen had it.
    static func remove() {
        Keychain.delete(keychainAccount)
        for key in [workspaceKey, regionKey, modelKey, voiceKey, endpointKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        if VoiceEngine.saved == .qwen { VoiceEngine.saved = .openAI }
        SettingsVault.save()
        ModelKeys.saved += 1
    }

    private static func trimmed(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The four phone tools Qwen may call, in its nested function form. NivoCore's `look` and `do` schemas
/// are used so the model can take every action the chat can; their descriptions are replaced or
/// qualified because this session sends no screenshots: the results carry the screen's element text.
enum QwenTools {
    static let all: [[String: Any]] = {
        var tools: [[String: Any]] = []
        for name in ["look", "do"] {
            guard let spec = Harness.phoneTools.first(where: { $0.name == name }) else { continue }
            tools.append(function(name, description(name, spec.description), spec.schema))
        }
        tools.append(function("open_app",
                              "Open an app on this iPhone by its name as the user says it (微信, WeChat, 设置, Settings), then read the screen. With page, Settings opens straight on that page.",
                              ["type": "object",
                               "properties": ["app": ["type": "string"],
                                              "page": ["type": "string", "enum": VoiceApps.settingsPages.map(\.key).sorted()]],
                               "required": ["app"], "additionalProperties": false]))
        tools.append(function("get_ios_version",
                              "Read the iPhone model and its iOS version. Changes nothing on the phone.",
                              ["type": "object", "properties": [String: Any](), "additionalProperties": false]))
        return tools
    }()

    private static func function(_ name: String, _ description: String, _ parameters: [String: Any]) -> [String: Any] {
        ["type": "function", "function": ["name": name, "description": description, "parameters": parameters]]
    }

    private static func description(_ name: String, _ catalog: String) -> String {
        let silent = " Say nothing before calling it."
        switch name {
        case "look":
            return "Read the iPhone screen now: the app in front and its numbered elements (role, label, frame in screen points). It answers with text only; no picture is sent. Read it when you are not sure what is on the screen." + silent
        default:
            return catalog + " This session receives no screenshots; use the element text, frames and numbers in the answer." + silent
        }
    }
}
