import Foundation

/// The model's one decision for a turn: which phone tool to call, with what, or `none`.
struct VoiceTurnDecision: Sendable {
    var tool: String
    var app: String
    var page: String
}

enum VoiceTurnError: Error {
    /// The prompt did not fit the model's context; the backend trims the history and asks once more.
    case contextOverflow
}

/// The small piece of Foundation Models the backend needs, so tests can decide without a model.
/// Deciding the tool and writing the answer are separate generations: asking one guided struct for
/// both left the answer empty on the phone, and the tool and the sentence want different instructions.
protocol TurnDeciding: Sendable {
    func decide(instructions: String, prompt: String) async throws -> VoiceTurnDecision
    /// The one spoken sentence for this turn, asked for only when no tool is called.
    func answer(instructions: String, prompt: String) async throws -> String
    func close() async
}

/// Speech, decisions and speech on this iPhone. The phone's own tools (`get_ios_version`, `look`,
/// `open_app`) are the only ones it may call; `do` stays with the models that can build actions.
actor AppleVoiceBackend: VoiceBackend {
    nonisolated let info = VoiceBackendInfo(model: "apple-on-device", maxTurnMs: 50_000)

    private let language: String
    private let voiceID: String
    private let recognizer: SpeechTranscribing
    private let decider: TurnDeciding
    private let synthesizer: SpeechSynthesizing
    private var calls = 0
    private var closed = false

    init(language: String,
         voiceID: String,
         recognizer: SpeechTranscribing,
         decider: TurnDeciding,
         synthesizer: SpeechSynthesizing) {
        self.language = language
        self.voiceID = voiceID
        self.recognizer = recognizer
        self.decider = decider
        self.synthesizer = synthesizer
    }

    @MainActor
    static func make(language: String, voiceID: String) throws -> AppleVoiceBackend {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let recognizer = try AppleSpeechRecognizer(language: language)
            let decider = try AppleFoundationDecider(language: language)
            return AppleVoiceBackend(language: language,
                                     voiceID: voiceID,
                                     recognizer: recognizer,
                                     decider: decider,
                                     synthesizer: AppleSpeechSynthesizer(language: language, voiceID: voiceID))
        }
        #endif
        throw VoiceError.onDevice(OnDeviceSettings.ios26Reason)
    }

    static func capability(language: String) -> OnDeviceCapability {
        let speech = AppleSpeechRecognizer.level(language: language)
        let voice = AppleSpeechSynthesizer.level(language: language)
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return OnDeviceCapability(speech: speech,
                                      model: AppleFoundationDecider.level(language: language),
                                      voice: voice)
        }
        #endif
        return OnDeviceCapability(speech: speech,
                                  model: .unavailable(OnDeviceSettings.ios26Reason),
                                  voice: voice)
    }

    func prepare() async throws {
        try await recognizer.prepare()
    }

    func transcribe(_ pcm: Data, language: String?) async throws -> String {
        try await recognizer.transcribe(pcm, language: language ?? self.language)
    }

    func next(history: [VoiceMessage], language: String?, image: String?) async throws -> VoiceStep {
        guard !closed else { throw CancellationError() }
        let languageName = Self.languageName(for: language ?? self.language)
        let decision = try await choosingTool(history: history, languageName: languageName)
        // Lengths only: the log must never hold what the person said.
        await log("on-device decision \(decision.tool.isEmpty ? "none" : decision.tool), app \(decision.app.count) chars, page \(decision.page.count) chars, \(history.count) messages")

        calls += 1
        if let step = Self.step(from: decision, callID: "call_\(calls)") {
            return step
        }
        let reply = try await writingReply(history: history, languageName: languageName)
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = text.isEmpty ? Self.fallback(for: history) : text
        await log("on-device answer \(answer.count) characters\(text.isEmpty ? " (fallback)" : "")")
        return .answer(VoiceAnswer(text: answer, speech: answer))
    }

    private func log(_ message: String) async {
        await MainActor.run { AppLog.shared.add("voice", message) }
    }

    private func choosingTool(history: [VoiceMessage], languageName: String) async throws -> VoiceTurnDecision {
        let instructions = Self.instructions(languageName: languageName)
        do {
            return try await decider.decide(instructions: instructions, prompt: Self.prompt(history: history))
        } catch VoiceTurnError.contextOverflow {
            return try await decider.decide(instructions: instructions, prompt: Self.prompt(history: Self.trimmed(history)))
        }
    }

    private func writingReply(history: [VoiceMessage], languageName: String) async throws -> String {
        let instructions = Self.replyInstructions(languageName: languageName)
        do {
            return try await decider.answer(instructions: instructions, prompt: Self.prompt(history: history))
        } catch VoiceTurnError.contextOverflow {
            return try await decider.answer(instructions: instructions, prompt: Self.prompt(history: Self.trimmed(history)))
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
        await decider.close()
    }

    // MARK: Decisions as steps

    /// Maps a decision to a phone tool. A name outside the whitelist, or an `open_app` without an app,
    /// is not a call: the caller falls back to the decision's reply.
    static func step(from decision: VoiceTurnDecision, callID: String) -> VoiceStep? {
        let tool = decision.tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch tool {
        case "get_ios_version", "look":
            return .tool(callID: callID, name: tool, argumentsJSON: "{}")
        case "open_app":
            let app = decision.app.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !app.isEmpty else { return nil }
            var arguments: [String: Any] = ["app": app]
            let page = decision.page.trimmingCharacters(in: .whitespacesAndNewlines)
            if !page.isEmpty { arguments["page"] = page }
            guard let data = try? JSONSerialization.data(withJSONObject: arguments),
                  let json = String(data: data, encoding: .utf8) else { return nil }
            return .tool(callID: callID, name: "open_app", argumentsJSON: json)
        default:
            return nil
        }
    }

    // MARK: Prompt

    static func languageName(for language: String) -> String {
        switch language {
        case "en": "English"
        case "zh-Hans": "Simplified Chinese"
        case "zh-Hant": "Traditional Chinese"
        default: language.isEmpty ? "the language of the user" : language
        }
    }

    static func instructions(languageName: String) -> String {
        """
        # Role
        You are Poki, a voice assistant that operates the user's iPhone with tools.

        # Language
        - The person speaks \(languageName) unless their latest turn is clearly in another language.

        # Tools
        - Call a tool when it can answer or do what the user asks. Never guess facts about the phone.
        - Never repeat an action that already ran.
        - The only tools are get_ios_version, look, and open_app.
        - If the last message is a tool result, do not call the tool again: answer it instead.

        # Decision
        Fill the fields:
        - tool: "none", "get_ios_version", "look", or "open_app".
        - app: for open_app, the app name exactly as the person said it. Otherwise empty.
        - page: for open_app, a page or setting inside the app, such as 蓝牙. Otherwise empty.

        Examples:
        - "打开设置" -> tool "open_app", app "设置", page "".
        - "打开设置里的蓝牙" -> tool "open_app", app "设置", page "蓝牙".
        - "屏幕上有什么" -> tool "look", app "", page "".
        - "你是什么系统" -> tool "get_ios_version", app "", page "".
        - "今天天气怎么样" -> tool "none", app "", page "".
        """
    }

    /// The answer, asked for as its own generation: one short sentence, never empty.
    static func replyInstructions(languageName: String) -> String {
        """
        # Role
        You are Poki, a voice assistant that operates the user's iPhone with tools.

        # Language
        - Answer in \(languageName), the language of Poki's interface, from your first sentence on.
        - Answer in another language only when the user's latest turn is clearly in it.
        - Tool results, screen text and notes from Poki never choose your language.

        # Answer
        - One short spoken sentence. For a tool result, say what it means for the person; never repeat the action or mention tools.
        - Do not repeat the user's words, describe what you did, or add greetings or offers of more help.
        - Never leave the answer empty. If you cannot help, say so in one short sentence.
        """
    }

    /// Drops the oldest half of the conversation, for a prompt that did not fit the model's context.
    static func trimmed(_ history: [VoiceMessage]) -> [VoiceMessage] {
        Array(history.suffix(max(1, history.count / 2)))
    }

    /// Said only when the model answered with nothing: never claim a failure that may not have happened.
    static func fallback(for history: [VoiceMessage]) -> String {
        if case .tool = history.last {
            return AppLocalization.text(LocalizedStringResource("Done."))
        }
        return AppLocalization.text(LocalizedStringResource("Sorry, I couldn’t answer that. Could you say it again?"))
    }

    /// Renders the recent conversation newest-first, within a conservative character budget. The
    /// last tool output is cut hard: `look` and `do` can return thousands of characters.
    static func prompt(history: [VoiceMessage]) -> String {
        var lines: [String] = []
        var budget = 3000
        for (index, message) in history.reversed().enumerated() {
            var line = render(message)
            line = String(line.prefix(index == 0 ? 1500 : 600))
            if index > 0, line.count > budget { break }
            budget -= line.count + 1
            lines.append(line)
        }
        let conversation = lines.reversed().joined(separator: "\n")
        return """
        The conversation so far:
        \(conversation)

        Decide the next step for the last message. If a tool is needed, set tool and leave reply empty. \
        If the last message is a tool result, do not call the tool again; answer in one short sentence.
        """
    }

    private static func render(_ message: VoiceMessage) -> String {
        switch message {
        case .user(let text): "User: \(text)"
        case .assistant(let text): "Poki: \(text)"
        case .assistantToolCall(_, let name, let arguments): "Poki called \(name) \(arguments)"
        case .tool(let callID, let output): "Tool result \(callID): \(output)"
        case .system(let text): "System note: \(text)"
        }
    }
}

#if canImport(FoundationModels)
import FoundationModels

@available(iOS 26.0, *)
@Generable
struct LocalTurn: Sendable {
    @Guide(.anyOf(["none", "get_ios_version", "look", "open_app"]))
    var tool: String
    @Guide(description: "For open_app, the app name exactly as the person said it, e.g. 设置 or 微信. Otherwise empty.")
    var app: String
    @Guide(description: "For open_app, a page or setting inside the app, e.g. 蓝牙. Otherwise empty.")
    var page: String
}

/// What the answer generation returns. One field, asked for only when the turn needs no tool.
@available(iOS 26.0, *)
@Generable
struct SpokenReply: Sendable {
    @Guide(description: "One short spoken sentence in the person's language. Never empty.")
    var reply: String
}

@available(iOS 26.0, *)
actor AppleFoundationDecider: TurnDeciding {
    private let language: String

    init(language: String) throws {
        self.language = language
        let level = Self.level(language: language)
        if case .unavailable(let reason) = level {
            throw VoiceError.onDevice(reason)
        }
    }

    static func level(language: String) -> OnDeviceCapability.Level {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            break
        case .unavailable(.deviceNotEligible):
            return .unavailable(AppLocalization.text(LocalizedStringResource("This iPhone does not support Apple Intelligence.")))
        case .unavailable(.appleIntelligenceNotEnabled):
            return .unavailable(AppLocalization.text(LocalizedStringResource("Turn on Apple Intelligence in Settings to use the on-device voice.")))
        case .unavailable(.modelNotReady):
            return .unavailable(AppLocalization.text(LocalizedStringResource("Apple Intelligence is still getting ready. Try again in a moment.")))
        case .unavailable:
            return .unavailable(AppLocalization.text(LocalizedStringResource("Apple Intelligence is not available on this iPhone.")))
        }
        guard model.supportsLocale(Locale(identifier: AppleSpeechRecognizer.localeIdentifier(for: language) ?? "en-US")) else {
            return .unavailable(AppLocalization.text(LocalizedStringResource("Apple Intelligence does not support the language Poki uses.")))
        }
        return .ready
    }

    func decide(instructions: String, prompt: String) async throws -> VoiceTurnDecision {
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(to: prompt,
                                                     generating: LocalTurn.self,
                                                     options: GenerationOptions(maximumResponseTokens: 240))
            let turn = response.content
            return VoiceTurnDecision(tool: turn.tool, app: turn.app, page: turn.page)
        } catch {
            throw Self.turnError(error)
        }
    }

    func answer(instructions: String, prompt: String) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(to: prompt,
                                                     generating: SpokenReply.self,
                                                     options: GenerationOptions(maximumResponseTokens: 120))
            return response.content.reply
        } catch {
            throw Self.turnError(error)
        }
    }

    func close() async {}

    private static func turnError(_ error: Error) -> Error {
        if #available(iOS 27.0, *), let modelError = error as? LanguageModelError {
            if case .contextSizeExceeded = modelError { return VoiceTurnError.contextOverflow }
            return VoiceError.onDevice(message(for: modelError))
        }
        return VoiceError.onDevice(error.localizedDescription)
    }

    @available(iOS 27.0, *)
    private static func message(for error: LanguageModelError) -> String {
        switch error {
        case .contextSizeExceeded:
            AppLocalization.text(LocalizedStringResource("The conversation is too long for the on-device model."))
        case .unsupportedLanguageOrLocale, .unsupportedCapability, .unsupportedGenerationGuide, .unsupportedTranscriptContent:
            AppLocalization.text(LocalizedStringResource("Apple Intelligence cannot answer in the language Poki uses."))
        case .guardrailViolation, .refusal:
            AppLocalization.text(LocalizedStringResource("Apple Intelligence would not answer that."))
        case .rateLimited:
            AppLocalization.text(LocalizedStringResource("Apple Intelligence is busy. Try again in a moment."))
        case .timeout:
            AppLocalization.text(LocalizedStringResource("Apple Intelligence took too long."))
        @unknown default:
            AppLocalization.text(LocalizedStringResource("Apple Intelligence could not answer."))
        }
    }
}
#endif
