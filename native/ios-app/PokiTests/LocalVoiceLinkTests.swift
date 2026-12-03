import XCTest
@testable import Poki

/// The WebSocket path against a real local voice server: the turn, the function call, the answer.
/// It runs only when the server is up on this Mac at the fixed test address; otherwise it skips.
///
///   mkdir -p /tmp/poki-local-voice-test
///   printf '{"secret":"test-secret-0123456789abcdef"}\n' > /tmp/poki-local-voice-test/local-voice.json
///   POKI_MCP_STATE_DIR=/tmp/poki-local-voice-test node bin/local-voice.mjs --mock --port 47841 --host 127.0.0.1
///
/// then run PokiTests as usual. The simulator reaches this Mac's loopback directly.
@MainActor
final class LocalVoiceLinkTests: XCTestCase {
    private static let address = "http://127.0.0.1:47841/voice/test-secret-0123456789abcdef"

    /// Collected on the main actor: LocalVoiceLink reports its events there.
    private final class Log {
        var events: [[String: Any]] = []
        func first(_ type: String) -> [String: Any]? { events.first { $0["type"] as? String == type } }
        func last(_ type: String) -> [String: Any]? { events.last { $0["type"] as? String == type } }
    }

    func testAMockTurnRunsOverTheWebSocket() async throws {
        guard let local = LocalVoice(Self.address) else { return XCTFail("the test address is not a local voice address") }
        do {
            _ = try await local.health()
        } catch {
            throw XCTSkip("no local voice server at \(Self.address); see the comment in LocalVoiceLinkTests.swift")
        }
        let token = try await local.token(voice: nil)
        XCTAssertEqual(token.model, "mock-realtime")
        XCTAssertEqual(token.local_tools, ["get_ios_version", "look", "open_app", "do"])

        let log = Log()
        let link = LocalVoiceLink(local: local, onEvent: { log.events.append($0) }, onClosed: { log.events.append(["type": "closed", "reason": $0]) })
        defer { link.close() }
        try await link.connect(secret: try XCTUnwrap(token.value), base: nil, microphone: false, direct: false)
        XCTAssertNotNil(log.first("session.created"), "connect returns once the server's session exists")

        // One whole turn, as DEBUG's say(pcm24k:) sends it.
        let audio = Self.tone(seconds: 0.3).base64EncodedString()
        XCTAssertTrue(link.send(["type": "conversation.item.create", "item": ["type": "message", "role": "user", "content": [["type": "input_audio", "audio": audio]]]]))
        XCTAssertTrue(link.send(["type": "response.create"]))

        let transcript = try await wait(log, for: "conversation.item.input_audio_transcription.completed")
        XCTAssertEqual(transcript["transcript"] as? String, "打开设置")
        let call = try await wait(log, for: "response.output_item.done")
        let item = try XCTUnwrap(call["item"] as? [String: Any])
        XCTAssertEqual(item["type"] as? String, "function_call")
        XCTAssertEqual(item["name"] as? String, "open_app")

        // The phone runs it and hands the result back; the answer follows.
        let id = try XCTUnwrap(item["call_id"] as? String)
        XCTAssertTrue(link.send(["type": "conversation.item.create", "item": ["type": "function_call_output", "call_id": id, "output": #"{"ok":true}"#]]))
        XCTAssertTrue(link.send(["type": "response.create"]))
        let answer = try await wait(log, for: "response.output_audio_transcript.done")
        XCTAssertEqual(answer["transcript"] as? String, "设置已经打开了。")
        try await wait(log, for: "output_audio_buffer.started")
        // The server paces the answer's audio in 20 ms frames, then says it stopped and the response is done.
        try await wait(log, for: "output_audio_buffer.stopped")
        let done = try await wait(log, for: "response.done") { $0.count { $0["type"] as? String == "response.done" } > 1 }
        XCTAssertEqual((done["response"] as? [String: Any])?["status"] as? String, "completed")
        XCTAssertNil(log.first("error"))
    }

    private func wait(_ log: Log, for type: String, seconds: Double = 10, where condition: ([[String: Any]]) -> Bool = { _ in true }) async throws -> [String: Any] {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition(log.events), let event = log.last(type) { return event }
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("no \(type) in \(seconds) s; got \(log.events.compactMap { $0["type"] as? String })")
        throw CancellationError()
    }

    /// 24 kHz mono PCM16, loud enough for the server's voice detector.
    private static func tone(seconds: Double) -> Data {
        let frames = Int(24_000 * seconds)
        var data = Data(capacity: frames * 2)
        for i in 0..<frames {
            let value = Int16((sin(2 * Double.pi * 440 * Double(i) / 24_000) * 0.08 * 32767).rounded())
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}
