import Foundation

/// One message in the on-device conversation. The session keeps these in the order they were said so
/// a backend can decide the next step without knowing about `VoiceModel`.
enum VoiceMessage: Sendable, Equatable {
    case user(String)
    case assistant(String)
    case assistantToolCall(id: String, name: String, argumentsJSON: String)
    case tool(callID: String, output: String)
    case system(String)
}

/// What the backend needs before the session starts: the model name to show, and the VAD's patience.
struct VoiceBackendInfo: Sendable {
    var model: String
    var vadThreshold: Double = 700
    var silenceMs = 450
    var prefixMs = 300
    var maxTurnMs = 60_000
    var autoRespond = true
}

struct VoiceAnswer: Sendable {
    let text: String
    /// PCM frames the session plays itself (the mock's tone).
    var pcm: Data?
    /// Text the backend says through its own synthesizer (Apple's voice).
    var speech: String?
}

enum VoiceStep: Sendable {
    case tool(callID: String, name: String, argumentsJSON: String)
    case answer(VoiceAnswer)
}

/// Speech in, a decision or an answer out. The Apple and mock backends differ only here.
protocol VoiceBackend: Sendable {
    nonisolated var info: VoiceBackendInfo { get }

    /// Asks for speech permission and checks that the backend can run, before the conversation starts.
    func prepare() async throws
    func transcribe(_ pcm: Data, language: String?) async throws -> String
    func next(history: [VoiceMessage], language: String?, image: String?) async throws -> VoiceStep
    /// Says the text through the backend's own synthesizer and returns when it finishes.
    func speak(_ text: String, language: String?) async throws
    func stopSpeaking() async
    func setVolume(_ value: Double) async
    func close() async
}

/// The scripted conversation the Node server runs with `--mock`, used by tests and by the visible
/// "模拟" backend. It needs no Apple Intelligence, speech assets, or network.
actor MockVoiceBackend: VoiceBackend {
    nonisolated let info = VoiceBackendInfo(model: "mock-realtime", autoRespond: true)

    private static let transcripts = ["打开设置", "今天天气怎么样", "帮我打开微信"]
    private var turn = 0
    private var calls = 0
    private var sentTool = false

    func transcribe(_ pcm: Data, language: String?) async throws -> String {
        turn += 1
        return Self.transcripts[(turn - 1) % Self.transcripts.count]
    }

    func next(history: [VoiceMessage], language: String?, image: String?) async throws -> VoiceStep {
        if case .tool = history.last {
            return .answer(VoiceAnswer(text: "设置已经打开了。", pcm: OnDeviceProtocol.tonePcm(), speech: nil))
        }
        if !sentTool {
            sentTool = true
            calls += 1
            return .tool(callID: "call_\(calls)", name: "open_app", argumentsJSON: #"{"app":"设置"}"#)
        }
        return .answer(VoiceAnswer(text: "这是一个本地语音服务的模拟回答。", pcm: OnDeviceProtocol.tonePcm(), speech: nil))
    }

    func speak(_ text: String, language: String?) async throws {}
    func prepare() async throws {}
    func stopSpeaking() async {}
    func setVolume(_ value: Double) async {}
    func close() async {}
}
