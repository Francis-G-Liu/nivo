import Foundation

/// The event and audio shapes of a voice session, named exactly as the OpenAI Realtime API names
/// them, so `VoiceModel` can run an on-device conversation with the code it already has. Audio is
/// mono 16-bit PCM at 24 kHz, little-endian, in 20 ms frames.
enum OnDeviceProtocol {
    static let sampleRate = 24_000
    static let channels = 1
    static let frameMs = 20
    static let frameSamples = (sampleRate * frameMs) / 1000
    static let frameBytes = frameSamples * 2

    /// The tools the on-device model may call. The phone runs every one of them itself; `do` is left
    /// to the OpenAI and remote-server engines, whose models can build its action list reliably.
    static let localTools = ["get_ios_version", "look", "open_app"]

    // MARK: Events

    static func event(_ type: String, _ fields: [String: Any] = [:]) -> [String: Any] {
        var event = fields
        event["type"] = type
        return event
    }

    static func sessionCreated(id: String, model: String) -> [String: Any] {
        event("session.created", ["session": ["id": id, "model": model, "object": "realtime.session"]])
    }

    static var speechStarted: [String: Any] { event("input_audio_buffer.speech_started") }
    static var speechStopped: [String: Any] { event("input_audio_buffer.speech_stopped") }

    static var userAdded: [String: Any] {
        event("conversation.item.added", ["item": ["type": "message", "role": "user"]])
    }

    static func transcription(_ text: String) -> [String: Any] {
        event("conversation.item.input_audio_transcription.completed", ["transcript": text])
    }

    static func responseCreated(id: String, model: String) -> [String: Any] {
        event("response.created", ["response": ["id": id, "object": "realtime.response", "status": "in_progress", "model": model]])
    }

    static func transcriptDone(_ text: String) -> [String: Any] {
        event("response.output_audio_transcript.done", ["transcript": text])
    }

    static var outputStarted: [String: Any] { event("output_audio_buffer.started") }
    static var outputStopped: [String: Any] { event("output_audio_buffer.stopped") }
    static var outputCleared: [String: Any] { event("output_audio_buffer.cleared") }

    static func responseDone(id: String, status: String = "completed") -> [String: Any] {
        event("response.done", ["response": ["id": id, "object": "realtime.response", "status": status]])
    }

    static func errorEvent(_ message: String) -> [String: Any] {
        event("error", ["error": ["type": "server_error", "message": message]])
    }

    static func functionCall(callID: String, name: String, arguments: [String: Any]) -> [String: Any] {
        let json = (try? JSONSerialization.data(withJSONObject: arguments))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return functionCall(callID: callID, name: name, argumentsJSON: json)
    }

    /// A call whose arguments are already JSON text (the model is asked for them that way).
    static func functionCall(callID: String, name: String, argumentsJSON: String) -> [String: Any] {
        event("response.output_item.done", [
            "item": ["type": "function_call", "call_id": callID, "name": name, "arguments": argumentsJSON],
        ])
    }

    /// The text of a Realtime item's content, for system notes and messages.
    static func text(of item: [String: Any]) -> String {
        guard let parts = item["content"] as? [[String: Any]] else { return "" }
        return parts.compactMap { $0["text"] as? String }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: Audio

    /// PCM bytes in 20 ms pieces; a short last piece is fine.
    static func chunks(_ pcm: Data, bytes: Int = frameBytes) -> [Data] {
        guard bytes > 0 else { return [] }
        var pieces: [Data] = []
        var at = 0
        while at < pcm.count {
            let end = min(at + bytes, pcm.count)
            pieces.append(pcm.subdata(in: at..<end))
            at = end
        }
        return pieces
    }

    /// A soft sine tone, so a mock session has something to play. Fades in and out to avoid clicks.
    static func tonePcm(seconds: Double = 0.35, hz: Double = 440, amplitude: Double = 0.08) -> Data {
        let frames = rounded(Double(sampleRate) * seconds)
        let fade = min(rounded(Double(sampleRate) * 0.01), frames / 4)
        var pcm = Data(capacity: frames * 2)
        for i in 0..<frames {
            let envelope = min(1, Double(i) / Double(max(1, fade)), Double(frames - i) / Double(max(1, fade)))
            let value = sin((2 * Double.pi * hz * Double(i)) / Double(sampleRate)) * amplitude * envelope
            pcm.append(int16: Int16(max(-32768, min(32767, rounded(value * 32767)))))
        }
        return pcm
    }

    static func silencePcm(seconds: Double) -> Data {
        Data(count: rounded(Double(sampleRate) * seconds) * 2)
    }

    /// JavaScript's `Math.round`: halves go towards +infinity, including negative halves.
    static func rounded(_ value: Double) -> Int {
        Int((value + 0.5).rounded(.down))
    }

    static func int16(_ data: Data, at offset: Int) -> Int16 {
        let lowIndex = data.index(data.startIndex, offsetBy: offset)
        let highIndex = data.index(after: lowIndex)
        let low = UInt16(data[lowIndex])
        let high = UInt16(data[highIndex])
        return Int16(bitPattern: low | (high << 8))
    }

    static func pcm(_ samples: [Int16]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples { data.append(int16: sample) }
        return data
    }
}

extension Data {
    mutating func append(int16 value: Int16) {
        let bits = UInt16(bitPattern: value)
        append(UInt8(truncatingIfNeeded: bits))
        append(UInt8(truncatingIfNeeded: bits >> 8))
    }
}
