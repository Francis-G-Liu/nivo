import Foundation
import XCTest
@testable import Poki

private final class VoiceEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [[String: Any]] = []

    func append(_ event: [String: Any]) { lock.withLock { storage.append(event) } }
    var events: [[String: Any]] { lock.withLock { storage } }
    var types: [String] { events.compactMap { $0["type"] as? String } }
}

final class OnDeviceProtocolTests: XCTestCase {
    func testFramesAndJSRounding() {
        XCTAssertEqual(OnDeviceProtocol.sampleRate, 24_000)
        XCTAssertEqual(OnDeviceProtocol.frameBytes, 960)
        XCTAssertEqual(OnDeviceProtocol.chunks(Data(repeating: 1, count: 1_921)).map(\.count), [960, 960, 1])
        XCTAssertEqual(OnDeviceProtocol.rounded(4.5), 5)
        XCTAssertEqual(OnDeviceProtocol.rounded(-1.5), -1)
    }

    func testToneAndSilenceHaveExpectedLengths() {
        XCTAssertEqual(OnDeviceProtocol.tonePcm().count, 16_800)
        XCTAssertEqual(OnDeviceProtocol.silencePcm(seconds: 0.1).count, 4_800)
        XCTAssertEqual(OnDeviceProtocol.silencePcm(seconds: 0.1).reduce(0) { $0 + Int($1) }, 0)
    }

    func testFunctionCallHasRealtimeEventShape() throws {
        let event = OnDeviceProtocol.functionCall(callID: "call_1", name: "open_app", arguments: ["app": "设置"])
        XCTAssertEqual(event["type"] as? String, "response.output_item.done")
        let item = try XCTUnwrap(event["item"] as? [String: Any])
        XCTAssertEqual(item["type"] as? String, "function_call")
        XCTAssertEqual(item["call_id"] as? String, "call_1")
        XCTAssertEqual(item["name"] as? String, "open_app")
        let data = try XCTUnwrap((item["arguments"] as? String).map { Data($0.utf8) })
        let args = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(args["app"], "设置")
    }
}

final class EnergyVadTests: XCTestCase {
    private func frame(_ sample: Int16) -> Data {
        OnDeviceProtocol.pcm(Array(repeating: sample, count: OnDeviceProtocol.frameSamples))
    }

    func testRequiresFiveVoicedFramesAndWaitsForTwentyThreeQuietFrames() {
        var vad = EnergyVad()
        XCTAssertTrue(vad.push(Data(repeating: 0, count: 15 * OnDeviceProtocol.frameBytes)).isEmpty)
        for _ in 0..<4 { XCTAssertTrue(vad.push(frame(2_000)).isEmpty) }
        let start = vad.push(frame(2_000))
        XCTAssertEqual(start.count, 1)
        if case .start = start[0] {} else { XCTFail("expected speech start") }

        for _ in 0..<22 { XCTAssertTrue(vad.push(frame(0)).isEmpty) }
        let stop = vad.push(frame(0))
        XCTAssertEqual(stop.count, 1)
        guard case .stop(let pcm, let ms) = stop[0] else { return XCTFail("expected speech stop") }
        XCTAssertEqual(ms, 38 * OnDeviceProtocol.frameMs)
        XCTAssertEqual(pcm.count, 38 * OnDeviceProtocol.frameBytes)
    }

    func testIgnoresShortBlipsAndKeepsPartialFrameBytes() {
        var vad = EnergyVad()
        let partial = Data(repeating: 0, count: OnDeviceProtocol.frameBytes - 2)
        XCTAssertTrue(vad.push(partial).isEmpty)
        XCTAssertTrue(vad.push(Data(repeating: 0, count: 2)).isEmpty)
        for _ in 0..<4 { XCTAssertTrue(vad.push(frame(2_000)).isEmpty) }
        // A reset between short voiced bursts is represented by a quiet frame.
        XCTAssertTrue(vad.push(frame(0)).isEmpty)
        for _ in 0..<4 { XCTAssertTrue(vad.push(frame(2_000)).isEmpty) }
    }
}

private actor DecisionStub: TurnDeciding {
    private var shouldOverflow: Bool
    private let decision: VoiceTurnDecision
    private let reply: String
    private var prompts: [String] = []
    private var answerPrompts: [String] = []

    init(decision: VoiceTurnDecision, reply: String = "Done.", overflowOnce: Bool = false) {
        self.decision = decision
        self.reply = reply
        self.shouldOverflow = overflowOnce
    }

    func decide(instructions: String, prompt: String) async throws -> VoiceTurnDecision {
        prompts.append(prompt)
        if shouldOverflow {
            shouldOverflow = false
            throw VoiceTurnError.contextOverflow
        }
        return decision
    }

    func answer(instructions: String, prompt: String) async throws -> String {
        answerPrompts.append(prompt)
        return reply
    }

    func close() async {}
    func promptHistory() -> [String] { prompts }
    func answerHistory() -> [String] { answerPrompts }
}

private actor SpeechStub: SpeechTranscribing {
    func prepare() async throws {}
    func transcribe(_ pcm: Data, language: String) async throws -> String { "stub transcript" }
    func close() async {}
}

private actor SynthesisStub: SpeechSynthesizing {
    func speak(_ text: String, language: String) async throws {}
    func stop() async {}
    func setVolume(_ value: Double) async {}
    func close() async {}
}

final class AppleVoiceBackendTests: XCTestCase {
    func testToolWhitelistAndOpenAppArguments() throws {
        let open = AppleVoiceBackend.step(from: VoiceTurnDecision(tool: "open_app", app: " 设置 ", page: " 蓝牙 "), callID: "call_7")
        guard case .tool(let id, let name, let json) = open else { return XCTFail("expected open_app call") }
        XCTAssertEqual(id, "call_7")
        XCTAssertEqual(name, "open_app")
        let args = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String])
        XCTAssertEqual(args, ["app": "设置", "page": "蓝牙"])

        XCTAssertNil(AppleVoiceBackend.step(from: VoiceTurnDecision(tool: "do", app: "", page: ""), callID: "call_8"))
        XCTAssertNil(AppleVoiceBackend.step(from: VoiceTurnDecision(tool: "open_app", app: " ", page: ""), callID: "call_9"))
        XCTAssertEqual(AppleVoiceBackend.step(from: VoiceTurnDecision(tool: "look", app: "", page: ""), callID: "call_10").map { step in
            if case .tool(_, let tool, _) = step { return tool }; return ""
        }, "look")
    }

    func testLanguageMappingsAndPromptBudget() {
        XCTAssertEqual(AppleSpeechRecognizer.localeIdentifier(for: "en"), "en-US")
        XCTAssertEqual(AppleSpeechRecognizer.localeIdentifier(for: "zh-Hans"), "zh-CN")
        XCTAssertEqual(AppleSpeechRecognizer.localeIdentifier(for: "zh-Hant"), "zh-TW")
        XCTAssertEqual(AppleSpeechSynthesizer.identifier(for: "zh-Hant"), "zh-TW")

        let history: [VoiceMessage] = [.tool(callID: "c", output: String(repeating: "x", count: 9_000)), .user("latest request")]
        let prompt = AppleVoiceBackend.prompt(history: history)
        XCTAssertTrue(prompt.contains("User: latest request"))
        XCTAssertLessThan(prompt.count, 4_500)
    }

    func testContextOverflowTrimsHistoryAndRetriesOnce() async throws {
        let decider = DecisionStub(decision: VoiceTurnDecision(tool: "none", app: "", page: ""), reply: "Done.", overflowOnce: true)
        let backend = AppleVoiceBackend(language: "en", voiceID: "", recognizer: SpeechStub(), decider: decider, synthesizer: SynthesisStub())
        let history = (0..<8).map { VoiceMessage.user("turn \($0) " + String(repeating: "x", count: 200)) }
        let result = try await backend.next(history: history, language: "en", image: nil)
        guard case .answer(let answer) = result else { return XCTFail("expected answer") }
        XCTAssertEqual(answer.text, "Done.")
        let prompts = await decider.promptHistory()
        XCTAssertEqual(prompts.count, 2)
        XCTAssertLessThan(prompts[1].count, prompts[0].count)
        let answers = await decider.answerHistory()
        XCTAssertEqual(answers.count, 1, "the answer is its own generation, asked once")
    }

    /// The answer is a separate generation, so a tool turn never asks for one and never waits on it.
    func testAToolCallDoesNotAskForAnAnswer() async throws {
        let decider = DecisionStub(decision: VoiceTurnDecision(tool: "open_app", app: "设置", page: ""))
        let backend = AppleVoiceBackend(language: "en", voiceID: "", recognizer: SpeechStub(), decider: decider, synthesizer: SynthesisStub())
        guard case .tool(_, let name, _) = try await backend.next(history: [.user("打开设置")], language: "en", image: nil) else {
            return XCTFail("expected open_app call")
        }
        XCTAssertEqual(name, "open_app")
        let answers = await decider.answerHistory()
        XCTAssertEqual(answers.count, 0)
    }

    func testEmptyModelReplyUsesFallback() async throws {
        let decider = DecisionStub(decision: VoiceTurnDecision(tool: "none", app: "", page: ""), reply: "  ")
        let backend = AppleVoiceBackend(language: "en", voiceID: "", recognizer: SpeechStub(), decider: decider, synthesizer: SynthesisStub())
        guard case .answer(let answer) = try await backend.next(history: [.user("hello")], language: "en", image: nil) else {
            return XCTFail("expected answer")
        }
        XCTAssertFalse(answer.text.isEmpty)
        XCTAssertEqual(answer.speech, answer.text)
        let answers = await decider.answerHistory()
        XCTAssertEqual(answers.count, 1)
    }

    /// A tool ran but the model said nothing: the person hears that it finished, never that Poki could
    /// not do it on this iPhone (the failure that a tool result used to fall into).
    func testAnEmptyAnswerAfterAToolResultSaysDone() async throws {
        let saved = AppLocalization.shared.preference
        AppLocalization.shared.preference = "en"
        defer { AppLocalization.shared.preference = saved }
        let decider = DecisionStub(decision: VoiceTurnDecision(tool: "none", app: "", page: ""), reply: " ")
        let backend = AppleVoiceBackend(language: "en", voiceID: "", recognizer: SpeechStub(), decider: decider, synthesizer: SynthesisStub())
        let history: [VoiceMessage] = [
            .user("打开设置"),
            .assistantToolCall(id: "call_1", name: "open_app", argumentsJSON: #"{"app":"设置"}"#),
            .tool(callID: "call_1", output: "Settings is open"),
        ]
        guard case .answer(let answer) = try await backend.next(history: history, language: "en", image: nil) else {
            return XCTFail("expected answer")
        }
        XCTAssertEqual(answer.text, "Done.")
    }
}

private actor SessionBackend: VoiceBackend {
    nonisolated let info = VoiceBackendInfo(model: "test-on-device")
    func prepare() async throws {}
    func transcribe(_ pcm: Data, language: String?) async throws -> String { "recognized" }
    func next(history: [VoiceMessage], language: String?, image: String?) async throws -> VoiceStep {
        .answer(VoiceAnswer(text: "Hello from the phone", speech: "Hello from the phone"))
    }
    func speak(_ text: String, language: String?) async throws {}
    func stopSpeaking() async {}
    func setVolume(_ value: Double) async {}
    func close() async {}
}

final class OnDeviceSessionTests: XCTestCase {
    func testResponseUsesRealtimeEventOrder() async throws {
        let recorder = VoiceEventRecorder()
        let session = OnDeviceSession(backend: SessionBackend(), language: "en", emit: { recorder.append($0) }, play: { _ in })
        await session.start()
        await session.receive(.event(["type": "response.create"]))

        for _ in 0..<100 where !recorder.types.contains("response.done") {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(Array(recorder.types.prefix(2)), ["session.created", "response.created"])
        XCTAssertTrue(recorder.types.contains("response.output_audio_transcript.done"))
        XCTAssertTrue(recorder.types.contains("output_audio_buffer.started"))
        XCTAssertTrue(recorder.types.contains("output_audio_buffer.stopped"))
        XCTAssertEqual(recorder.types.last, "response.done")
        await session.close()
    }
}

@MainActor
final class InProcessVoiceLinkTests: XCTestCase {
    func testConnectSendsSessionAndRoutesAFunctionCall() async throws {
        var events: [[String: Any]] = []
        let link = InProcessVoiceLink(makeBackend: { MockVoiceBackend() }, onEvent: { events.append($0) }, onClosed: { _ in })
        try await link.connect(secret: "unused", base: nil, microphone: false, direct: false)
        XCTAssertEqual(events.first?["type"] as? String, "session.created")

        let audio = Data(repeating: 0, count: 2_000).base64EncodedString()
        XCTAssertTrue(link.send(["type": "conversation.item.create", "item": [
            "type": "message", "role": "user", "content": [["type": "input_audio", "audio": audio]]
        ]]))
        XCTAssertTrue(link.send(["type": "response.create"]))
        for _ in 0..<100 where !events.contains(where: { $0["type"] as? String == "response.output_item.done" }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let call = try XCTUnwrap(events.first { $0["type"] as? String == "response.output_item.done" })
        let item = try XCTUnwrap(call["item"] as? [String: Any])
        XCTAssertEqual(item["name"] as? String, "open_app")
        XCTAssertEqual(item["arguments"] as? String, #"{"app":"设置"}"#)

        link.close()
        XCTAssertFalse(link.send(["type": "response.create"]))
    }
}
