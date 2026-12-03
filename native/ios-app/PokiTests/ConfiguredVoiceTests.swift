import Foundation
import PiSwiftAI
import XCTest
@testable import Poki

private actor TurnStub: VoiceTurnGenerating {
    nonisolated let modelName = "deepseek/deepseek-flash"
    private let result: VoiceGeneratedTurn?
    private let failure: VoiceError?
    private var systems: [String] = []
    private var histories: [[VoiceMessage]] = []
    private var toolNames: [[String]] = []

    init(_ result: VoiceGeneratedTurn) {
        self.result = result
        self.failure = nil
    }

    init(failure: VoiceError) {
        self.result = nil
        self.failure = failure
    }

    func turn(system: String, history: [VoiceMessage], tools: [AITool]) async throws -> VoiceGeneratedTurn {
        systems.append(system)
        histories.append(history)
        toolNames.append(tools.map(\.name))
        if let failure { throw failure }
        return result ?? .text("")
    }

    func seenSystems() -> [String] { systems }
    func seenHistories() -> [[VoiceMessage]] { histories }
    func seenTools() -> [[String]] { toolNames }
}

private actor SpeechStub: SpeechTranscribing {
    func prepare() async throws {}
    func transcribe(_ pcm: Data, language: String) async throws -> String { "stub" }
    func close() async {}
}

private actor VoiceStub: SpeechSynthesizing {
    private var spoken: [String] = []
    func speak(_ text: String, language: String) async throws { spoken.append(text) }
    func stop() async {}
    func setVolume(_ value: Double) async {}
    func close() async {}
    func seenSpoken() -> [String] { spoken }
}

private let zeroUsage = Usage(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0)

private func answer(_ blocks: [ContentBlock], stopReason: StopReason = .stop) -> AssistantMessage {
    AssistantMessage(content: blocks, api: .openAICompletions, provider: "deepseek", model: "deepseek-flash",
                     usage: zeroUsage, stopReason: stopReason)
}

final class ConfiguredVoiceHistoryTests: XCTestCase {
    private func messages(_ history: [VoiceMessage]) -> [PiSwiftAI.Message] {
        VoiceHistory.messages(history: history, api: .openAICompletions, provider: "deepseek", model: "deepseek-flash")
    }

    func testUserAndAssistantKeepTheirRoles() {
        let out = messages([.user("打开设置"), .assistant("设置已经打开了。")])
        XCTAssertEqual(out.map(\.role), ["user", "assistant"])
        guard case .assistant(let reply) = out[1], case .text(let text) = reply.content[0] else { return XCTFail("assistant text") }
        XCTAssertEqual(text.text, "设置已经打开了。")
    }

    func testToolCallAndItsResultArePairedWithTheCallName() {
        let history: [VoiceMessage] = [
            .user("屏幕上有什么"),
            .assistantToolCall(id: "call_1", name: "look", argumentsJSON: "{}"),
            .tool(callID: "call_1", output: "Settings, 8 elements")
        ]
        let out = messages(history)
        XCTAssertEqual(out.map(\.role), ["user", "assistant", "toolResult"])
        guard case .toolResult(let result) = out[2] else { return XCTFail("tool result") }
        XCTAssertEqual(result.toolCallId, "call_1")
        XCTAssertEqual(result.toolName, "look")
        guard case .text(let text) = result.content[0] else { return XCTFail("result text") }
        XCTAssertEqual(text.text, "Settings, 8 elements")
    }

    func testResultFollowsItsCallEvenWhenTheOwnerSpokeWhileItRan() {
        let history: [VoiceMessage] = [
            .assistantToolCall(id: "call_1", name: "do", argumentsJSON: #"{"tap":3}"#),
            .user("算了"),
            .tool(callID: "call_1", output: "tapped")
        ]
        let out = messages(history)
        XCTAssertEqual(out.map(\.role), ["assistant", "toolResult", "user"])
        guard case .toolResult(let result) = out[1] else { return XCTFail("result") }
        XCTAssertEqual(result.toolName, "do")
    }

    func testOrphanToolResultIsDropped() {
        let out = messages([.user("你好"), .tool(callID: "gone", output: "lost")])
        XCTAssertEqual(out.map(\.role), ["user"])
    }

    func testSessionNotesStayOutOfTheTranscript() {
        let history: [VoiceMessage] = [.user("你好"), .system("Poki moved to the background")]
        XCTAssertEqual(messages(history).map(\.role), ["user"])
        XCTAssertEqual(VoiceHistory.notes(in: history), ["Poki moved to the background"])
    }

    func testLongToolOutputIsCut() {
        let output = String(repeating: "a", count: 2_000)
        let history: [VoiceMessage] = [
            .assistantToolCall(id: "call_1", name: "look", argumentsJSON: "{}"),
            .tool(callID: "call_1", output: output)
        ]
        guard case .toolResult(let result) = messages(history)[1], case .text(let text) = result.content[0] else {
            return XCTFail("result text")
        }
        XCTAssertEqual(text.text.count, 1_501)
        XCTAssertTrue(text.text.hasSuffix("…"))
    }

    func testToolArgumentsPassThrough() {
        let history: [VoiceMessage] = [
            .user("打开设置"),
            .assistantToolCall(id: "call_1", name: "open_app", argumentsJSON: #"{"app":"设置"}"#)
        ]
        let out = messages(history)
        guard case .assistant(let assistant) = out[1], let block = assistant.content.last,
              case .toolCall(let call) = block else { return XCTFail("tool call") }
        XCTAssertEqual(call.id, "call_1")
        XCTAssertEqual(call.name, "open_app")
        XCTAssertEqual(call.arguments["app"]?.value as? String, "设置")
    }

    func testHistoryKeepsTheLastTenAndDropsALeadingToolResult() {
        var history: [VoiceMessage] = [.tool(callID: "old", output: "x")]
        for index in 5..<9 { history.append(.user("q\(index)")); history.append(.assistant("a\(index)")) }
        history.append(.user("q9"))
        XCTAssertEqual(history.count, 10)
        let trimmed = VoiceHistory.trimmed(history)
        XCTAssertEqual(trimmed.count, 9)
        XCTAssertEqual(trimmed.first, .user("q5"))
    }
}

final class ConfiguredVoiceTurnTests: XCTestCase {
    func testFirstToolCallBecomesTheStep() {
        let first = PiSwiftAI.ToolCall(id: "call_1", name: "look", arguments: [:])
        let second = PiSwiftAI.ToolCall(id: "call_2", name: "do", arguments: ["actions": AnyCodable([["tap": 3]])])
        let turn = VoiceHistory.turn(from: answer([.text(TextContent(text: "one moment")), .toolCall(first), .toolCall(second)]))
        guard case .tool(let id, let name, _) = turn else { return XCTFail("tool") }
        XCTAssertEqual(id, "call_1")
        XCTAssertEqual(name, "look")
    }

    func testToolArgumentsKeepTheirJSON() {
        let call = PiSwiftAI.ToolCall(id: "call_4", name: "do", arguments: ["tap": AnyCodable(3), "text": AnyCodable("你好")])
        guard case .tool(_, _, let json) = VoiceHistory.turn(from: answer([.toolCall(call)])) else { return XCTFail("tool") }
        let data = Data(json.utf8)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        XCTAssertEqual(object?["tap"] as? Int, 3)
        XCTAssertEqual(object?["text"] as? String, "你好")
    }

    func testTextBlocksJoinAndSpeechIsPlain() {
        let message = answer([.text(TextContent(text: "**设置**")), .text(TextContent(text: "已经打开了。"))])
        guard case .text(let text) = VoiceHistory.turn(from: message) else { return XCTFail("text") }
        XCTAssertEqual(text, "**设置**\n已经打开了。")
        XCTAssertEqual(VoiceHistory.spoken(text), "设置 已经打开了。")
    }

    func testInstructionsNameTheLanguageAndTheFourTools() {
        let instructions = VoiceHistory.instructions(languageName: "Simplified Chinese", notes: ["Poki moved to the background"])
        XCTAssertTrue(instructions.contains("Simplified Chinese"))
        for name in ["get_ios_version", "look", "do", "open_app"] {
            XCTAssertTrue(instructions.contains(name), "missing \(name)")
        }
        XCTAssertTrue(instructions.contains("Poki moved to the background"))
    }

    func testToolsAreTheFourVoiceTools() {
        XCTAssertEqual(VoiceHistory.tools.map(\.name), ["look", "do", "open_app", "get_ios_version"])
    }
}

final class ConfiguredVoiceBackendTests: XCTestCase {
    private func backend(_ stub: TurnStub) -> ConfiguredVoiceBackend {
        ConfiguredVoiceBackend(language: "zh-Hans", recognizer: SpeechStub(), generator: stub, synthesizer: VoiceStub())
    }

    func testAnswerIsSpokenAsWritten() async throws {
        let stub = TurnStub(.text("**设置**\n已经打开了。"))
        let step = try await backend(stub).next(history: [.user("打开设置")], language: nil, image: nil)
        guard case .answer(let spoken) = step else { return XCTFail("answer") }
        XCTAssertEqual(spoken.text, "设置 已经打开了。")
        XCTAssertEqual(spoken.speech, "设置 已经打开了。")
    }

    func testEmptyAnswerFallsBack() async throws {
        let step = try await backend(TurnStub(.text(""))).next(history: [.user("你好")], language: nil, image: nil)
        guard case .answer(let spoken) = step else { return XCTFail("answer") }
        XCTAssertEqual(spoken.text, AppleVoiceBackend.fallback(for: [.user("你好")]))
    }

    func testToolStepKeepsItsNameAndGetsAnIDWhenTheModelSentNone() async throws {
        let stub = TurnStub(.tool(id: "", name: "open_app", argumentsJSON: #"{"app":"设置"}"#))
        let step = try await backend(stub).next(history: [.user("打开设置")], language: nil, image: nil)
        guard case .tool(let id, let name, let json) = step else { return XCTFail("tool") }
        XCTAssertEqual(id, "call_1")
        XCTAssertEqual(name, "open_app")
        XCTAssertEqual(json, #"{"app":"设置"}"#)
    }

    func testUnknownToolIsNotSentAndAnswersOnTheSpot() async throws {
        let stub = TurnStub(.tool(id: "call_1", name: "status", argumentsJSON: "{}"))
        let step = try await backend(stub).next(history: [.user("现在怎样")], language: nil, image: nil)
        guard case .answer(let spoken) = step else { return XCTFail("answer") }
        XCTAssertEqual(spoken.text, AppleVoiceBackend.fallback(for: [.user("现在怎样")]))
    }

    func testTheGeneratorSeesTheInstructionsAndTheFourTools() async throws {
        let stub = TurnStub(.text("好。"))
        _ = try await backend(stub).next(history: [.user("你好")], language: nil, image: nil)
        let systems = await stub.seenSystems()
        XCTAssertEqual(systems.count, 1)
        XCTAssertTrue(systems[0].contains("Simplified Chinese"))
        let tools = await stub.seenTools()
        XCTAssertEqual(tools, [["look", "do", "open_app", "get_ios_version"]])
    }

    func testModelFailureIsReportedInPokiWords() async {
        let stub = TurnStub(failure: .voiceModel("余额不足"))
        do {
            _ = try await backend(stub).next(history: [.user("你好")], language: nil, image: nil)
            XCTFail("expected the model's failure")
        } catch let failure as VoiceError {
            guard case .voiceModel(let reason) = failure else { return XCTFail("wrong case") }
            XCTAssertEqual(reason, "余额不足")
            XCTAssertTrue(VoiceError.reason(for: failure).contains("余额不足"))
        } catch {
            XCTFail("the model's own error should pass through: \(error)")
        }
    }

    func testConfiguredTokenAddsDoAndTheModelName() {
        let previous = LocalVoiceBackend.saved
        defer { LocalVoiceBackend.saved = previous }

        LocalVoiceBackend.saved = .configured
        let token = OnDeviceSettings.token()
        XCTAssertEqual(token.local_tools, ["get_ios_version", "look", "open_app", "do"])
        XCTAssertEqual(token.model, LocalVoiceBackend.configured.model)

        LocalVoiceBackend.saved = .apple
        XCTAssertEqual(OnDeviceSettings.token().local_tools, OnDeviceProtocol.localTools)
    }

    func testBackendTitleAndModel() {
        XCTAssertEqual(LocalVoiceBackend.configured.rawValue, "configured")
        XCTAssertEqual(LocalVoiceBackend.configured.title, AppLocalization.text(LocalizedStringResource("Configured Model")))
        XCTAssertTrue(LocalVoiceBackend.configured.model.hasPrefix("\(ModelKeys.selectedProvider.rawValue)/"))
    }
}
