import XCTest
@testable import Nivo

/// The Qwen account: its defaults, host, validation, token, engine adoption and the voice model's
/// branches. No network: the endpoint and the Keychain item are all it reads.
@MainActor
final class QwenAccountTests: XCTestCase {
    private static let keys = [
        "models.qwen.workspace", "models.qwen.region", "models.qwen.model",
        "models.qwen.voice", "models.qwen.endpoint",
        VoiceEngine.key, LocalVoiceMode.key, "voiceBridge", "voice.localServer", "voice.openai.enabled",
    ]

    private var savedDefaults: [String: Any] = [:]
    private var savedKey: String?
    private var savedQwenKey: String?
    private var savedServed: LocalVoice?
    private var savedMode: LocalVoiceMode?

    override func setUp() {
        super.setUp()
        savedDefaults = Dictionary(uniqueKeysWithValues: Self.keys.compactMap { key in
            UserDefaults.standard.object(forKey: key).map { (key, $0) }
        })
        savedQwenKey = QwenSettings.key
        savedServed = LocalVoice.saved
        savedMode = LocalVoiceMode.saved
        clearAccount()
    }

    override func tearDown() {
        for key in Self.keys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        if let savedQwenKey {
            try? QwenSettings.saveKey(savedQwenKey)
        } else {
            QwenSettings.removeKey()
        }
        super.tearDown()
    }

    private func clearAccount() {
        for key in Self.keys.prefix(5) { UserDefaults.standard.removeObject(forKey: key) }
        QwenSettings.removeKey()
        VoiceEngine.saved = .openAI
        VoiceBridge.saved = nil
        LocalVoice.saved = nil
        LocalVoiceMode.saved = .remote
        VoiceDirect.enabled = false
    }

    private func configure(workspace: String = "ws-test", key: String = "sk-qwen-test") throws {
        try QwenSettings.saveKey(key)
        QwenSettings.workspace = workspace
    }

    // MARK: Defaults and hosts

    func testTheDefaultsAreQwen38InTinasVoiceInBeijing() {
        XCTAssertEqual(QwenSettings.model, QwenSettings.defaultModel)
        XCTAssertEqual(QwenSettings.voice, "Tina")
        XCTAssertEqual(QwenSettings.region, .beijing)
        XCTAssertFalse(QwenSettings.isConfigured)

        QwenSettings.model = "  "
        XCTAssertEqual(QwenSettings.model, QwenSettings.defaultModel)
        QwenSettings.voice = ""
        XCTAssertEqual(QwenSettings.voice, "Tina")
    }

    func testTheWorkspaceBecomesTheHostOfTheChosenRegion() throws {
        let beijing = try XCTUnwrap(QwenSettings.endpoint(workspace: "ws-1a2b", region: .beijing, model: "m1"))
        XCTAssertEqual(beijing.absoluteString, "wss://ws-1a2b.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime?model=m1")
        let singapore = try XCTUnwrap(QwenSettings.endpoint(workspace: "ws-1a2b", region: .singapore, model: "m1"))
        XCTAssertEqual(singapore.host(), "ws-1a2b.ap-southeast-1.maas.aliyuncs.com")

        let local = try XCTUnwrap(QwenSettings.endpoint(workspace: "ws-1a2b", region: .beijing, model: "m1", override: "ws://127.0.0.1:9010/realtime"))
        XCTAssertEqual(local.absoluteString, "ws://127.0.0.1:9010/realtime")
        XCTAssertNil(QwenSettings.endpoint(workspace: "ws-1a2b", region: .beijing, model: "m1", override: "https://example.com"))
        XCTAssertNil(QwenSettings.endpoint(workspace: "ws-1a2b", region: .beijing, model: "m1", override: "not a url"))
    }

    func testAWorkspaceCannotEscapeItsHostName() {
        XCTAssertTrue(QwenSettings.validWorkspace("ws-1a2b"))
        XCTAssertTrue(QwenSettings.validWorkspace("ABC_def-123"))
        XCTAssertFalse(QwenSettings.validWorkspace(""))
        XCTAssertFalse(QwenSettings.validWorkspace("a.b"))
        XCTAssertFalse(QwenSettings.validWorkspace("-abc"))
        XCTAssertFalse(QwenSettings.validWorkspace("a b"))
        XCTAssertFalse(QwenSettings.validWorkspace(String(repeating: "a", count: 129)))
        XCTAssertNil(QwenSettings.endpoint(workspace: "a.b", region: .beijing, model: "m"))
    }

    // MARK: The account

    func testAConfigurationNeedsAKeyAndAWorkspace() throws {
        XCTAssertThrowsError(try QwenSettings.configuration()) { error in
            guard case VoiceError.qwenNotConfigured = error else { return XCTFail("\(error)") }
        }

        try QwenSettings.saveKey("sk-qwen-test")
        XCTAssertThrowsError(try QwenSettings.configuration())
        QwenSettings.workspace = "a.b"
        XCTAssertThrowsError(try QwenSettings.configuration())

        QwenSettings.workspace = "ws-test"
        XCTAssertTrue(QwenSettings.isConfigured)
        let configuration = try QwenSettings.configuration()
        XCTAssertEqual(configuration.key, "sk-qwen-test")
        XCTAssertEqual(configuration.model, QwenSettings.defaultModel)
        XCTAssertEqual(configuration.voice, "Tina")
        XCTAssertEqual(configuration.region, .beijing)
        XCTAssertEqual(configuration.endpoint.host(), "ws-test.cn-beijing.maas.aliyuncs.com")
        XCTAssertFalse(configuration.instructions.isEmpty)

        let names = configuration.tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        XCTAssertEqual(Set(names), ["look", "do", "open_app", "get_ios_version"])
        for tool in configuration.tools {
            XCTAssertEqual(tool["type"] as? String, "function")
            let function = try XCTUnwrap(tool["function"] as? [String: Any])
            XCTAssertNotNil(function["description"] as? String)
            XCTAssertNotNil(function["parameters"] as? [String: Any])
        }
        // Qwen is sent no screenshots, so no tool may promise one.
        for tool in configuration.tools {
            let description = (tool["function"] as? [String: Any])?["description"] as? String ?? ""
            XCTAssertFalse(description.localizedCaseInsensitiveContains("screenshot of"))
        }
    }

    func testTheSavedOverrideReplacesTheWholeAddress() throws {
        try configure()
        QwenSettings.endpointOverride = "ws://127.0.0.1:9010/realtime?model=local"
        let configuration = try QwenSettings.configuration()
        XCTAssertEqual(configuration.endpoint.absoluteString, "ws://127.0.0.1:9010/realtime?model=local")

        // A form with an empty Advanced field means the standard address, not the saved override.
        let form = try QwenSettings.configuration(key: "k", workspace: "ws-test", region: .beijing, model: "", voice: "", endpoint: "")
        XCTAssertEqual(form.endpoint.host(), "ws-test.cn-beijing.maas.aliyuncs.com")
    }

    func testTheTokenKeepsThePhonesTools() throws {
        try configure()
        let token = try QwenSettings.token()
        XCTAssertEqual(token.value, "qwen")
        XCTAssertEqual(token.model, QwenSettings.defaultModel)
        XCTAssertEqual(Set(token.local_tools), ["get_ios_version", "look", "open_app", "do"])
        XCTAssertNil(token.base)
    }

    // MARK: Engine

    func testAdoptingTheEngineOnlyWhenNothingElseCanTalk() throws {
        try configure()

        VoiceEngine.saved = .openAI
        QwenSettings.adoptEngineIfUnused()
        XCTAssertEqual(VoiceEngine.saved, .qwen)

        VoiceEngine.saved = .openAI
        VoiceBridge.saved = VoiceBridge("http://192.168.1.10:47830/voice/0123456789abcdef")
        QwenSettings.adoptEngineIfUnused()
        XCTAssertEqual(VoiceEngine.saved, .openAI, "a working Mac bridge is left alone")

        VoiceEngine.saved = .local
        LocalVoiceMode.saved = .remote
        LocalVoice.saved = LocalVoice("http://127.0.0.1:47840/voice/0123456789abcdef")
        QwenSettings.adoptEngineIfUnused()
        XCTAssertEqual(VoiceEngine.saved, .local, "a remote server is left alone")

        VoiceEngine.saved = .local
        LocalVoiceMode.saved = .builtin
        LocalVoice.saved = nil
        QwenSettings.adoptEngineIfUnused()
        XCTAssertEqual(VoiceEngine.saved, .local, "the built-in voice is left alone")

        VoiceEngine.saved = .local
        LocalVoiceMode.saved = .remote
        QwenSettings.adoptEngineIfUnused()
        XCTAssertEqual(VoiceEngine.saved, .qwen)
    }

    func testTheConnectionIsTheQwenLinkWhenItsEngineIsChosen() throws {
        try configure()
        VoiceEngine.saved = .qwen
        let connection = VoiceModel.connection({ _ in }, { _ in })
        XCTAssertTrue(connection is QwenVoiceLink)
        connection.close()
    }

    func testLiveVoiceNeedsTheAccount() throws {
        let voice = VoiceModel(clearTap: { _, _, _ in .clear }, phoneTool: { _, _, _ in ("", false, nil) })
        VoiceEngine.saved = .qwen
        if !voice.rehearsing { XCTAssertFalse(voice.canTalkLive) }
        XCTAssertEqual(voice.route, AppLocalization.text(LocalizedStringResource("Qwen Realtime, not set up")))

        try configure()
        XCTAssertTrue(voice.canTalkLive)
        XCTAssertTrue(voice.canTalk)
        XCTAssertEqual(voice.route, AppLocalization.text(LocalizedStringResource("Qwen Realtime · \(QwenSettings.defaultModel)")))
    }

    func testRemovingTheAccountTakesLiveVoiceBackToOpenAI() throws {
        try configure()
        QwenSettings.voice = "Serena"
        QwenSettings.endpointOverride = "ws://127.0.0.1:9010/realtime"
        VoiceEngine.saved = .qwen

        QwenSettings.remove()
        XCTAssertNil(QwenSettings.key)
        XCTAssertEqual(QwenSettings.workspace, "")
        XCTAssertEqual(QwenSettings.model, QwenSettings.defaultModel)
        XCTAssertEqual(QwenSettings.voice, "Tina")
        XCTAssertEqual(QwenSettings.endpointOverride, "")
        XCTAssertEqual(VoiceEngine.saved, .openAI)
        XCTAssertFalse(QwenSettings.isConfigured)
    }
}
