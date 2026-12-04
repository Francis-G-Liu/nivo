import XCTest
@testable import Nivo

/// Qwen's realtime dialect translated to the events the phone knows, driven by a fake socket and a
/// scheduler the test fires by hand: no network, no audio, no timers.
final class QwenRealtimeSessionTests: XCTestCase {
    private final class FakeSocket: QwenSocketProtocol {
        var onText: ((String) -> Void)?
        var onFailure: ((String) -> Void)?
        var onClose: ((String?) -> Void)?
        var sent: [[String: Any]] = []
        var opened = false
        var closed = false

        func open() { opened = true }
        func send(_ text: String) -> Bool {
            guard let data = text.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            sent.append(event)
            return true
        }
        func close() { closed = true }

        func deliver(_ event: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: event),
                  let text = String(data: data, encoding: .utf8) else {
                preconditionFailure("the test event is not JSON: \(event)")
            }
            onText?(text)
        }

        func of(_ type: String) -> [[String: Any]] { sent.filter { $0["type"] as? String == type } }
        func last(_ type: String) -> [String: Any]? { sent.last { $0["type"] as? String == type } }
    }

    private final class FakeScheduler: QwenScheduler {
        final class Timer: QwenTimer {
            var cancelled = false
            func cancel() { cancelled = true }
        }
        private(set) var timers: [(seconds: TimeInterval, timer: Timer, work: () -> Void)] = []

        func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) -> QwenTimer {
            let timer = Timer()
            timers.append((seconds, timer, work))
            return timer
        }

        /// Runs every timer due by `seconds` that was not canceled.
        func fire(_ seconds: TimeInterval = .infinity) {
            let due = timers.filter { $0.seconds <= seconds && !$0.timer.cancelled }
            timers.removeAll { $0.seconds <= seconds || $0.timer.cancelled }
            for timer in due { timer.work() }
        }
    }

    private var socket: FakeSocket!
    private var scheduler: FakeScheduler!
    private var session: QwenRealtimeSession!
    private var events: [[String: Any]] = []
    private var audio = Data()
    private var ready = 0
    private var failure: String?
    private var closed: String?

    private static let key = "sk-qwen-test-key-123"

    private static func configuration(instructions: String = "Be brief.", tools: [[String: Any]]? = nil) -> QwenConfiguration {
        QwenConfiguration(
            key: key, workspace: "ws-test", region: .beijing,
            model: "qwen3.8-omni-flash-realtime", voice: "Tina",
            endpoint: URL(string: "wss://ws-test.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime?model=qwen3.8-omni-flash-realtime")!,
            instructions: instructions,
            tools: tools ?? [["type": "function", "function": ["name": "look", "description": "Read the screen.", "parameters": ["type": "object"]]]])
    }

    override func setUp() {
        super.setUp()
        socket = FakeSocket()
        scheduler = FakeScheduler()
        events = []
        audio = Data()
        ready = 0
        failure = nil
        closed = nil
        session = QwenRealtimeSession(
            configuration: Self.configuration(),
            socket: socket, scheduler: scheduler,
            onEvent: { [weak self] in self?.events.append($0) },
            onAudio: { [weak self] in self?.audio.append($0) },
            onReady: { [weak self] in self?.ready += 1 },
            onFailure: { [weak self] in self?.failure = $0 },
            onClosed: { [weak self] in self?.closed = $0 })
    }

    override func tearDown() {
        session.close()
        session = nil
        super.tearDown()
    }

    /// Through Qwen's handshake: the socket opened, the service named the session, the configuration
    /// was accepted. The phone's events go through from here.
    private func open() {
        session.start()
        socket.deliver(["type": "session.created"])
        socket.deliver(["type": "session.updated"])
        XCTAssertEqual(ready, 1)
    }

    private func event(_ type: String) -> [String: Any]? {
        events.last { $0["type"] as? String == type }
    }

    // MARK: The configuration

    func testTheSessionUpdateIsQwensShape() throws {
        session.start()
        socket.deliver(["type": "session.created"])

        XCTAssertEqual(socket.sent.count, 1)
        let update = try XCTUnwrap(socket.sent.first)
        XCTAssertEqual(update["type"] as? String, "session.update")
        let session = try XCTUnwrap(update["session"] as? [String: Any])
        XCTAssertEqual(session["modalities"] as? [String], ["audio", "text"])
        XCTAssertEqual(session["instructions"] as? String, "Be brief.")

        let audio = try XCTUnwrap(session["audio"] as? [String: Any])
        let input = try XCTUnwrap(audio["input"] as? [String: Any])
        let inputFormat = try XCTUnwrap(input["format"] as? [String: Any])
        XCTAssertEqual(inputFormat["type"] as? String, "pcm")
        XCTAssertEqual(inputFormat["sample_rate"] as? Int, 16_000)
        XCTAssertEqual(inputFormat["sample_format"] as? String, "s16le")
        XCTAssertEqual(inputFormat["channels"] as? Int, 1)
        XCTAssertEqual(inputFormat["packing"] as? String, "interleaved")
        XCTAssertEqual(inputFormat["channel_layout"] as? String, "mono")

        let output = try XCTUnwrap(audio["output"] as? [String: Any])
        XCTAssertEqual((output["format"] as? [String: Any])?["sample_rate"] as? Int, 24_000)
        XCTAssertEqual(output["voice"] as? String, "Tina")

        let vad = try XCTUnwrap(session["turn_detection"] as? [String: Any])
        XCTAssertEqual(vad["type"] as? String, "semantic_vad")
        XCTAssertEqual(vad["threshold"] as? Double, 0.5)
        XCTAssertEqual(vad["silence_duration_ms"] as? Int, 500)

        let tools = try XCTUnwrap(session["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools.first?["type"] as? String, "function")
        XCTAssertEqual((tools.first?["function"] as? [String: Any])?["name"] as? String, "look")

        XCTAssertNil(session["tool_choice"])
        XCTAssertNil(session["parallel_tool_calls"])
        XCTAssertNil(session["max_response_output_tokens"])
        XCTAssertNil(session["input_audio_transcription"])
    }

    func testNothingLeavesBeforeTheHandshakeFinishes() {
        session.start()
        XCTAssertTrue(socket.opened)
        session.receiveAudio(pcm24k: Self.pcm(seconds: 0.02))
        scheduler.fire(0.12)
        session.fromPhone(["type": "response.create"])
        XCTAssertTrue(socket.sent.isEmpty, "the service has not named the session yet")

        socket.deliver(["type": "session.created"])
        XCTAssertEqual(socket.sent.count, 1)
        XCTAssertEqual(socket.sent.first?["type"] as? String, "session.update")
        XCTAssertEqual(ready, 0, "session.updated has not arrived")

        socket.deliver(["type": "session.updated"])
        XCTAssertEqual(ready, 1)
        XCTAssertEqual(socket.sent.last?["type"] as? String, "response.create")
        XCTAssertEqual(socket.of("input_audio_buffer.append").count, 1)
    }

    func testNotesJoinTheInstructionsAndAreCapped() throws {
        open()
        session.fromPhone(["type": "conversation.item.create",
                           "item": ["type": "message", "role": "system", "content": [["type": "input_text", "text": "The user is driving."]]]])
        XCTAssertEqual(socket.of("conversation.item.create").count, 0, "Qwen takes notes as instructions, not messages")

        let update = try XCTUnwrap(socket.last("session.update"))
        let instructions = try XCTUnwrap((update["session"] as? [String: Any])?["instructions"] as? String)
        XCTAssertTrue(instructions.contains("Be brief."))
        XCTAssertTrue(instructions.contains("# Notes from the app"))
        XCTAssertTrue(instructions.contains("The user is driving."))

        // Enough notes to exceed 4000 characters: the oldest go, the newest stay.
        for n in 0..<8 {
            let note = "note-\(n)-" + String(repeating: "x", count: 700)
            session.fromPhone(["type": "conversation.item.create",
                               "item": ["type": "message", "role": "system", "content": [["type": "input_text", "text": note]]]])
        }
        session.fromPhone(["type": "conversation.item.create",
                           "item": ["type": "message", "role": "system", "content": [["type": "input_text", "text": "The user is driving."]]]])
        let lastUpdate = try XCTUnwrap(socket.last("session.update"))
        let lastInstructions = try XCTUnwrap((lastUpdate["session"] as? [String: Any])?["instructions"] as? String)
        let notes = try XCTUnwrap(lastInstructions.components(separatedBy: "# Notes from the app\n").last)
        XCTAssertLessThanOrEqual(notes.count, 4000)
        XCTAssertFalse(notes.contains("note-0-"))
        XCTAssertTrue(notes.contains("note-7-"))
        XCTAssertTrue(notes.contains("The user is driving."), "the newest note stays")
    }

    // MARK: The person's speech

    func testMicrophoneAudioWaitsForTheHandshakeAndIsCapped() throws {
        session.start()
        session.fromPhone(["type": "conversation.item.create",
                           "item": ["type": "message", "role": "system", "content": [["type": "input_text", "text": "Reconnect note"]]]])
        // Seven seconds of microphone frames, as LocalAudioIO hands them over.
        let frame = Self.pcm(seconds: 0.02)
        for _ in 0..<350 { session.receiveAudio(pcm24k: frame) }
        scheduler.fire(0.12)
        XCTAssertTrue(socket.sent.isEmpty)

        socket.deliver(["type": "session.created"])
        socket.deliver(["type": "session.updated"])

        let updates = socket.of("session.update")
        XCTAssertEqual(updates.count, 2, "the first configuration, then the queued note")
        let note = try XCTUnwrap((updates.last?["session"] as? [String: Any])?["instructions"] as? String)
        XCTAssertTrue(note.contains("Reconnect note"))
        let noteIndex = try XCTUnwrap(socket.sent.firstIndex { $0["type"] as? String == "session.update" && (($0["session"] as? [String: Any])?["instructions"] as? String)?.contains("Reconnect note") == true })
        let audioIndex = try XCTUnwrap(socket.sent.firstIndex { $0["type"] as? String == "input_audio_buffer.append" })
        XCTAssertLessThan(noteIndex, audioIndex, "the app's notes stay ahead of the queued audio")

        let appends = socket.of("input_audio_buffer.append")
        let bytes = appends.reduce(0) { sum, event in
            sum + ((event["audio"] as? String).flatMap { Data(base64Encoded: $0) }?.count ?? 0)
        }
        XCTAssertEqual(bytes, 16_000 * 2 * 4, "four seconds of input; older audio is dropped, the note is not")
    }

    func testRecordedSpeechSuppressesThePhonesOwnResponseRequest() {
        open()
        let audio = Self.pcm(seconds: 0.3).base64EncodedString()
        session.fromPhone(["type": "conversation.item.create",
                           "item": ["type": "message", "role": "user", "content": [["type": "input_audio", "audio": audio]]]])
        session.fromPhone(["type": "response.create"])
        XCTAssertEqual(socket.of("response.create").count, 0, "the server's VAD answers the recorded turn")
        XCTAssertGreaterThan(socket.of("input_audio_buffer.append").count, 0)

        // The tool result ends the recorded turn; the next response.create goes out.
        session.fromPhone(["type": "conversation.item.create",
                           "item": ["type": "function_call_output", "call_id": "c1", "output": "{\"ok\":true}"]])
        session.fromPhone(["type": "response.create"])
        XCTAssertEqual(socket.of("response.create").count, 1)
        XCTAssertEqual(socket.of("conversation.item.create").count, 1)
    }

    func testTheResamplerKeepsTimeAndSignal() {
        var resampler = LinearResampler(from: 24_000, to: 16_000)
        var output = Data()
        for _ in 0..<50 { output.append(resampler.process(Self.constantPcm(samples: 480, value: 1000))) }
        XCTAssertEqual(output.count / 2, 16_000, "one second at 24 kHz is 16,000 samples at 16 kHz")
        let samples = output.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertTrue(samples.allSatisfy { $0 == 1000 })
    }

    // MARK: Tools

    func testToolCallsArriveOnceAndWithTrimmedArguments() {
        open()
        let item: [String: Any] = ["type": "function_call", "call_id": "c1", "name": "open_app",
                                   "arguments": " {\"app\":\"设置\"} "]
        socket.deliver(["type": "response.output_item.done", "item": item])
        socket.deliver(["type": "response.output_item.done", "item": item])
        socket.deliver(["type": "response.function_call_arguments.done", "call_id": "c1", "name": "open_app",
                        "arguments": "{\"app\":\"设置\"}"])
        let calls = events.filter { ($0["type"] as? String) == "response.output_item.done" }
        XCTAssertEqual(calls.count, 1)
        let call = calls[0]["item"] as? [String: Any]
        XCTAssertEqual(call?["call_id"] as? String, "c1")
        XCTAssertEqual(call?["name"] as? String, "open_app")
        XCTAssertEqual(call?["arguments"] as? String, "{\"app\":\"设置\"}")

        socket.deliver(["type": "response.function_call_arguments.done", "call_id": "c2", "name": "look",
                        "arguments": ["app": "Settings"]])
        let second = events.filter { ($0["type"] as? String) == "response.output_item.done" }.last
        let args = (second?["item"] as? [String: Any])?["arguments"] as? String
        XCTAssertEqual(args, "{\"app\":\"Settings\"}")
    }

    // MARK: The answer

    func testAnswerAudioIsFramedAndAnnouncedOnce() throws {
        open()
        socket.deliver(["type": "response.created", "response": ["id": "r1"]])
        socket.deliver(["type": "response.audio.delta", "delta": Data([1, 2, 3, 4, 5]).base64EncodedString()])
        socket.deliver(["type": "response.audio.delta", "delta": Data([6, 7, 8, 9, 10]).base64EncodedString()])
        XCTAssertEqual(audio, Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]), "the odd byte waits for the next delta")

        socket.deliver(["type": "response.audio_transcript.delta", "delta": "设置已经"])
        socket.deliver(["type": "response.audio_transcript.delta", "delta": "打开了。"])
        socket.deliver(["type": "response.audio_transcript.done"])
        let transcript = try XCTUnwrap(event("response.output_audio_transcript.done"))
        XCTAssertEqual(transcript["transcript"] as? String, "设置已经打开了。")

        socket.deliver(["type": "response.done", "response": ["id": "r1", "status": "completed"]])
        XCTAssertEqual(events.filter { ($0["type"] as? String) == "output_audio_buffer.started" }.count, 1)
        XCTAssertEqual(events.filter { ($0["type"] as? String) == "output_audio_buffer.stopped" }.count, 1)

        // A response with no audio says nothing about the buffer.
        socket.deliver(["type": "response.created", "response": ["id": "r2"]])
        socket.deliver(["type": "response.done", "response": ["id": "r2", "status": "completed"]])
        XCTAssertEqual(events.filter { ($0["type"] as? String) == "output_audio_buffer.stopped" }.count, 1)
    }

    func testLateAudioAfterABargeInIsDropped() throws {
        open()
        socket.deliver(["type": "response.created", "response": ["id": "r1"]])
        socket.deliver(["type": "response.audio.delta", "delta": Data(repeating: 9, count: 960).base64EncodedString()])
        XCTAssertEqual(audio.count, 960)

        socket.deliver(["type": "input_audio_buffer.speech_started"])
        XCTAssertEqual(socket.of("response.cancel").count, 1)
        XCTAssertEqual(events.filter { ($0["type"] as? String) == "output_audio_buffer.cleared" }.count, 1)
        XCTAssertNotNil(event("input_audio_buffer.speech_started"))

        socket.deliver(["type": "response.audio.delta", "delta": Data(repeating: 7, count: 960).base64EncodedString()])
        XCTAssertEqual(audio.count, 960, "audio from the canceled response is not played")

        socket.deliver(["type": "input_audio_buffer.speech_started"])
        XCTAssertEqual(socket.of("response.cancel").count, 1, "one cancel per active response")
    }

    func testStopSendsOneCancelAndIncompleteClearsTheBuffer() throws {
        open()
        socket.deliver(["type": "response.created", "response": ["id": "r1"]])
        session.fromPhone(["type": "response.cancel"])
        session.fromPhone(["type": "output_audio_buffer.clear"])
        XCTAssertEqual(socket.of("response.cancel").count, 1)
        XCTAssertEqual(events.filter { ($0["type"] as? String) == "output_audio_buffer.cleared" }.count, 1)

        socket.deliver(["type": "response.created", "response": ["id": "r2"]])
        socket.deliver(["type": "response.audio.delta", "delta": Data(repeating: 1, count: 20).base64EncodedString()])
        socket.deliver(["type": "response.done", "response": ["id": "r2", "status": "incomplete"]])
        XCTAssertEqual(events.filter { ($0["type"] as? String) == "output_audio_buffer.cleared" }.count, 2)
    }

    // MARK: Errors

    func testErrorsAreRedactedAndTheExpectedCancelIsSilent() throws {
        open()
        socket.deliver(["type": "error", "error": ["message": "bad key \(Self.key)"]])
        let error = try XCTUnwrap(event("error"))
        let message = (error["error"] as? [String: Any])?["message"] as? String
        XCTAssertEqual(message, "bad key [redacted]")

        let count = events.count
        socket.deliver(["type": "error", "error": ["message": "no active response to cancel"]])
        XCTAssertEqual(events.count, count, "a cancel Qwen already handled is not an error the person sees")
    }

    func testABusyResponseIsRetriedOnce() throws {
        open()
        session.fromPhone(["type": "response.create"])
        XCTAssertEqual(socket.of("response.create").count, 1)

        socket.deliver(["type": "error", "error": ["message": "Conversation already has an active response in progress"]])
        XCTAssertNil(event("error"), "wait for the response that blocked it")
        XCTAssertEqual(socket.of("response.create").count, 1)

        socket.deliver(["type": "response.done", "response": ["id": "r1", "status": "completed"]])
        XCTAssertEqual(socket.of("response.create").count, 2, "retried after the blocking response ended")

        socket.deliver(["type": "error", "error": ["message": "Conversation already has an active response in progress"]])
        XCTAssertNotNil(event("error"), "a second busy answer is shown")
    }

    // MARK: Pictures and items

    func testScreenshotsAndItemDeletesStayOffTheSocket() {
        open()
        let before = socket.sent.count
        session.fromPhone(["type": "conversation.item.create",
                           "item": ["type": "message", "role": "user", "content": [["type": "input_image", "image_url": "data:image/jpeg;base64,AAAA"]]]])
        session.fromPhone(["type": "conversation.item.delete", "item_id": "screen-1"])
        XCTAssertEqual(socket.sent.count, before)
    }

    func testARejectedConfigurationEndsTheSession() {
        session.start()
        socket.deliver(["type": "session.created"])
        socket.deliver(["type": "error", "error": ["message": "invalid model"]])
        XCTAssertEqual(failure, "invalid model")
        XCTAssertTrue(socket.closed)
        XCTAssertEqual(ready, 0)

        let sent = socket.sent.count
        session.receiveAudio(pcm24k: Self.pcm(seconds: 1))
        scheduler.fire()
        XCTAssertEqual(socket.sent.count, sent)
        XCTAssertEqual(failure, "invalid model")
    }

    func testTheHandshakeGivesUpWhenTheServiceSaysNothing() {
        session.start()
        scheduler.fire(15)
        XCTAssertNotNil(failure)
        XCTAssertTrue(socket.closed)
        XCTAssertEqual(ready, 0)
    }

    // MARK: Audio fixtures

    /// Mono PCM16 at 24 kHz.
    private static func pcm(seconds: Double) -> Data {
        constantPcm(samples: Int(24_000 * seconds), value: 1200)
    }

    private static func constantPcm(samples: Int, value: Int16) -> Data {
        var data = Data(capacity: samples * 2)
        for _ in 0..<samples { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        return data
    }
}
