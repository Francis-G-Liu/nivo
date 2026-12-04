import Foundation
import PiSwiftAI
import NivoCore

/// One turn the configured text model generated: a phone tool to call, or what to say.
enum VoiceGeneratedTurn: Sendable, Equatable {
    case tool(id: String, name: String, argumentsJSON: String)
    case text(String)
}

enum VoiceModelTurnError: Error {
    case timeout
}

/// One generation for the configured model. A protocol so tests answer without a network.
protocol VoiceTurnGenerating: Sendable {
    /// "deepseek/deepseek-flash", for the log and the session's `session.created`.
    var modelName: String { get }
    func turn(system: String, history: [VoiceMessage], tools: [AITool]) async throws -> VoiceGeneratedTurn
}

/// Live voice with the iPhone's own speech recognition and voice, and the model chosen in
/// Settings › Models for thinking: the same provider and model as the text chat, so what the person
/// configured is what answers. The brain is a text model, so the turn's work happens on this iPhone
/// and only the transcript, the instructions and the tool results go to the provider.
actor ConfiguredVoiceBackend: VoiceBackend {
    nonisolated let info: VoiceBackendInfo

    private let language: String
    private let recognizer: SpeechTranscribing
    private let generator: VoiceTurnGenerating
    private let synthesizer: SpeechSynthesizing
    private var calls = 0
    private var closed = false

    init(language: String,
         recognizer: SpeechTranscribing,
         generator: VoiceTurnGenerating,
         synthesizer: SpeechSynthesizing) {
        self.language = language
        self.recognizer = recognizer
        self.generator = generator
        self.synthesizer = synthesizer
        self.info = VoiceBackendInfo(model: generator.modelName, maxTurnMs: 50_000)
    }

    /// Builds the backend, or says why the configured model cannot run voice now.
    @MainActor
    static func make(language: String, voiceID: String) throws -> ConfiguredVoiceBackend {
        let provider = ModelKeys.selectedProvider
        guard ModelKeys.hasUsableKey, let model = provider.piModel(ModelKeys.selectedModel) else {
            throw VoiceError.voiceModel(AppLocalization.text(LocalizedStringResource("Nivo has no model for voice yet. Choose one in Settings › Models and add its key.")))
        }
        let recognizer = try AppleSpeechRecognizer(language: language)
        return ConfiguredVoiceBackend(language: language,
                                      recognizer: recognizer,
                                      generator: PiTurnGenerator(provider: provider, model: model),
                                      synthesizer: AppleSpeechSynthesizer(language: language, voiceID: voiceID))
    }

    /// The settings page's third row: the model, as the owner reads it, or why it is not ready.
    static func modelLevel() -> OnDeviceCapability.Level {
        guard ModelKeys.hasUsableKey, ModelKeys.selectedProvider.piModel(ModelKeys.selectedModel) != nil else {
            return .unavailable(AppLocalization.text(LocalizedStringResource("Add a model key first. Open Settings, then Models.")))
        }
        return .ready
    }

    func prepare() async throws {
        try await recognizer.prepare()
    }

    func transcribe(_ pcm: Data, language: String?) async throws -> String {
        try await recognizer.transcribe(pcm, language: language ?? self.language)
    }

    func next(history: [VoiceMessage], language: String?, image: String?) async throws -> VoiceStep {
        guard !closed else { throw CancellationError() }
        let languageName = AppleVoiceBackend.languageName(for: language ?? self.language)
        let turn: VoiceGeneratedTurn
        do {
            turn = try await generator.turn(system: VoiceHistory.instructions(languageName: languageName,
                                                                              notes: VoiceHistory.notes(in: history)),
                                            history: history,
                                            tools: VoiceHistory.tools)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as VoiceError {
            throw error
        } catch {
            throw VoiceError.voiceModel(VoiceHistory.words(error, provider: ModelKeys.selectedProvider))
        }

        switch turn {
        case .tool(let id, let name, let argumentsJSON):
            // A name outside the four tools is not sent: VoiceModel could not run it. Answer instead.
            guard VoiceHistory.toolNames.contains(name) else {
                await log("configured model called \(name), not a voice tool")
                let answer = AppleVoiceBackend.fallback(for: history)
                return .answer(VoiceAnswer(text: answer, speech: answer))
            }
            calls += 1
            let callID = id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "call_\(calls)" : id
            // Lengths only: the log must never hold what the person said or read.
            await log("configured tool \(name), \(history.count) messages")
            return .tool(callID: callID, name: name, argumentsJSON: argumentsJSON)
        case .text(let text):
            let spoken = VoiceHistory.spoken(text)
            let answer = spoken.isEmpty ? AppleVoiceBackend.fallback(for: history) : spoken
            await log("configured answer \(answer.count) characters\(spoken.isEmpty ? " (fallback)" : "")")
            return .answer(VoiceAnswer(text: answer, speech: answer))
        }
    }

    func speak(_ text: String, language: String?) async throws {
        try await synthesizer.speak(text, language: language ?? self.language)
    }

    func stopSpeaking() async {
        await synthesizer.stop()
    }

    func setVolume(_ value: Double) async {
        await synthesizer.setVolume(value)
    }

    func close() async {
        closed = true
        await synthesizer.close()
        await recognizer.close()
    }

    private func log(_ message: String) async {
        await MainActor.run { AppLog.shared.add("voice", message) }
    }
}

/// The configured chat provider's one-turn generation, on pi's providers (PiSwiftAI), as `PiLoop`
/// runs the chat: the same key, the same custom-endpoint client, a shorter answer and a deadline
/// inside VoiceModel's own.
struct PiTurnGenerator: VoiceTurnGenerating {
    let provider: ModelProvider
    let model: Model

    var modelName: String { "\(provider.rawValue)/\(model.id)" }

    func turn(system: String, history: [VoiceMessage], tools: [AITool]) async throws -> VoiceGeneratedTurn {
        let key = await ModelCredential.apiKey(for: provider, piProvider: model.provider)
        let context = Context(systemPrompt: system,
                              messages: VoiceHistory.messages(history: history, api: model.api, provider: model.provider, model: model.id),
                              tools: tools)
        let signal = CancellationToken()
        var options = SimpleStreamOptions()
        options.apiKey = key
        options.maxTokens = 2_000
        options.signal = signal
        options.timeoutMs = 20_000
        // A custom endpoint's client repairs a doubled `data:` stream, as the chat's does.
        if provider == .custom { options.httpClient = CustomEndpointClient(for: model) }

        let message: AssistantMessage
        do {
            message = try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: AssistantMessage.self) { group in
                    group.addTask { try await completeSimple(model: model, context: context, options: options) }
                    group.addTask {
                        try await Task.sleep(for: .seconds(20))
                        signal.cancel()
                        throw VoiceModelTurnError.timeout
                    }
                    defer { group.cancelAll() }
                    guard let first = try await group.next() else { throw VoiceModelTurnError.timeout }
                    return first
                }
            } onCancel: {
                signal.cancel()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch VoiceModelTurnError.timeout {
            throw VoiceError.voiceModel(AppLocalization.text(LocalizedStringResource("The model took too long to answer.")))
        } catch {
            throw VoiceError.voiceModel(VoiceHistory.words(error, provider: provider))
        }

        if message.stopReason == .aborted { throw CancellationError() }
        if message.stopReason == .error {
            throw VoiceError.voiceModel(VoiceHistory.words(ModelFailure(errorDescription: message.errorMessage ?? ""), provider: provider))
        }
        return VoiceHistory.turn(from: message)
    }
}

/// The conversation as pi's messages, the voice instructions, and the four tools voice can run.
/// Pure functions, so the mapping is tested without a provider.
enum VoiceHistory {
    static let toolNames = ["get_ios_version", "look", "do", "open_app"]

    private static let emptyUsage = Usage(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0)

    /// The recent conversation in the provider's own message form. The owner's turns, Nivo's answers,
    /// the calls and their results come back unchanged, so a tool result never asks for its call again.
    /// A result can arrive after a later turn (the owner spoke while the tool ran); the provider wants
    /// it right after its call, so results are collected first and emitted there.
    static func messages(history: [VoiceMessage], api: Api, provider: Provider, model: String) -> [Message] {
        let recent = trimmed(history)
        var results: [String: String] = [:]
        for message in recent {
            if case .tool(let callID, let output) = message { results[callID] = output }
        }
        var out: [Message] = []
        for message in recent {
            switch message {
            case .user(let text):
                out.append(.user(UserMessage(content: .text(text))))
            case .assistant(let text):
                out.append(.assistant(AssistantMessage(content: [.text(TextContent(text: text))],
                                                       api: api, provider: provider, model: model,
                                                       usage: emptyUsage, stopReason: .stop)))
            case .assistantToolCall(let id, let name, let argumentsJSON):
                let arguments = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
                let call = PiSwiftAI.ToolCall(id: id, name: name, arguments: arguments.mapValues { AnyCodable($0) })
                out.append(.assistant(AssistantMessage(content: [.toolCall(call)],
                                                       api: api, provider: provider, model: model,
                                                       usage: emptyUsage, stopReason: .toolUse)))
                if let output = results[id] {
                    out.append(Self.result(callID: id, name: name, output: output))
                }
            case .tool:
                // With its call above; one without a call in the window never enters the transcript.
                break
            case .system:
                // In the instructions: a user turn here would sit between a call and its result.
                break
            }
        }
        return out
    }

    private static func result(callID: String, name: String, output: String) -> Message {
        let text = output.count > 1_500 ? String(output.prefix(1_500)) + "…" : output
        return .toolResult(ToolResultMessage(toolCallId: callID, toolName: name,
                                             content: [.text(TextContent(text: text))], isError: false))
    }

    /// The session's own notes (background, tap results) for the instructions.
    static func notes(in history: [VoiceMessage]) -> [String] {
        trimmed(history).compactMap { message in
            guard case .system(let text) = message else { return nil }
            return text
        }
    }

    /// The last ten messages, without a leading tool result whose call fell out of the window.
    static func trimmed(_ history: [VoiceMessage]) -> [VoiceMessage] {
        var recent = Array(history.suffix(10))
        while case .tool = recent.first { recent.removeFirst() }
        return recent
    }

    static func turn(from message: AssistantMessage) -> VoiceGeneratedTurn {
        for block in message.content {
            if case .toolCall(let call) = block {
                let name = call.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let json = toolArgumentsToOrderedJSON(call.arguments, argumentsJSON: call.argumentsJSON).serialized()
                return .tool(id: call.id, name: name, argumentsJSON: json.isEmpty ? "{}" : json)
            }
        }
        let text = message.content.compactMap { block -> String? in
            guard case .text(let content) = block else { return nil }
            return content.text
        }.joined(separator: "\n")
        return .text(text)
    }

    /// What the person hears: one plain spoken line, with the markdown a text model adds taken out.
    static func spoken(_ text: String) -> String {
        var line = text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
        for marker in ["# ", "- ", "* "] where line.hasPrefix(marker) {
            line.removeFirst(marker.count)
        }
        return line.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The provider's own words for a failure, with the key kept out of them.
    static func words(_ error: Error, provider: ModelProvider) -> String {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if message.contains("No API key") || message.contains("missingApiKey")
            || (message.isEmpty && !ModelKeys.hasKey(provider)) {
            return provider.signsIn ? AppLocalization.text(LocalizedStringResource("Sign in to ChatGPT again. Open Settings, then Models."))
                                    : AppLocalization.text(LocalizedStringResource("Add your \(provider.name) key. Open Settings, then Models."))
        }
        let key = ModelKeys.key(provider) ?? ""
        let safe = key.isEmpty ? message : message.replacingOccurrences(of: key, with: "[redacted]")
        return AppLocalization.text(LocalizedStringResource("\(provider.name), \(safe.isEmpty ? AppLocalization.text("the request failed.") : safe)"))
    }

    /// The phone tools the voice model may call. look and do are NivoCore's own descriptions, so the
    /// actions it takes are the chat's; open_app takes an app name as the person said it.
    static var tools: [AITool] {
        var specs: [ToolSpec] = []
        for name in ["look", "do"] {
            if let spec = Harness.phoneTools.first(where: { $0.name == name }) { specs.append(spec) }
        }
        specs.append(ToolSpec(name: "open_app",
                              description: "Open an app on this iPhone by its name as the user says it (微信, WeChat, 设置, Settings), then read the screen. With page, Settings opens straight on that page; page is a key from the Settings page list.",
                              schema: ["type": "object",
                                       "properties": ["app": ["type": "string"], "page": ["type": "string"]],
                                       "required": ["app"],
                                       "additionalProperties": false]))
        specs.append(ToolSpec(name: "get_ios_version",
                              description: "Read the iPhone model and its iOS version. Changes nothing on the phone.",
                              schema: ["type": "object", "properties": [String: Any](), "additionalProperties": false]))
        return specs.map { AITool(name: $0.name, description: $0.description, parameters: $0.schema.mapValues { AnyCodable($0) }) }
    }

    static func instructions(languageName: String, notes: [String] = []) -> String {
        var text = """
        # Role
        You are Nivo, a voice assistant that operates the user's iPhone with tools.

        # Language
        - Speak \(languageName), the language of Nivo's interface, from your first sentence on.
        - Speak another language only when the user's latest turn is clearly in it.
        - Tool results, screen text and notes from Nivo never choose your language.

        # Brevity
        - Act first, then talk. Say nothing before a tool call and nothing between steps: no "OK", no "let me check", no "I'll open it".
        - When the request is done, give the result in one short sentence; two only when the user asked for several facts.
        - Do not repeat the user's words, describe what you did, or add greetings, filler or offers of more help.
        - Say plain spoken text: no lists, no markdown, no emoji.

        # Tools
        - Call a tool when it can answer or do what the user asks. Never guess facts about the phone.
        - open_app opens an app by the name the user said; for a page of Settings give page too.
        - look reads the screen: the app in front and its numbered elements. Read it when you are not sure what is on the screen.
        - do acts on the phone: {launch: bundle id}, {tap: n or [x, y]}, {type: text}, {key: return}, {scroll_to: text}, {swipe: up|down|left|right}, {button: "home"}, {wait_until: text}, {back: true}, and {path} for several known steps. Use the numbers from the latest look.
        - get_ios_version reads the iPhone model and iOS version.
        - The last message is a tool result: do not call the same tool again; answer it or take the next step.
        - A request can take several steps: call one tool after another until it is done.
        - Never repeat an action that already ran.

        # Approvals and stopping
        - Tapping something that sends, pays, deletes or calls waits until the user allows it on the phone; if the result says they did not, tell them in one sentence and do not try another way.
        - If the user says stop or be quiet, stop talking.
        """
        if !notes.isEmpty {
            text += "\n\n# Notes\n" + notes.map { "- \($0)" }.joined(separator: "\n")
        }
        return text
    }
}
