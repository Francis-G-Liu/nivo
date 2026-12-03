import Foundation

/// The few socket and timer operations the Qwen state machine needs. The real WebSocket is in
/// `QwenVoiceLink`; tests use a fake socket and a scheduler they fire by hand.
protocol QwenSocketProtocol: AnyObject {
    var onText: ((String) -> Void)? { get set }
    var onFailure: ((String) -> Void)? { get set }
    var onClose: ((String?) -> Void)? { get set }
    func open()
    @discardableResult func send(_ text: String) -> Bool
    func close()
}

protocol QwenTimer: AnyObject {
    func cancel()
}

protocol QwenScheduler: AnyObject {
    /// Runs `work` on the session's own queue after `seconds`; a canceled timer does not run.
    func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) -> QwenTimer
}

/// One Qwen3.8-Omni-Flash-Realtime conversation, translated to the OpenAI Realtime event names the
/// phone already understands. It is a synchronous state machine with no thread of its own: the link
/// calls every method on one serial queue, and the callbacks must be delivered back on that queue.
///
/// What differs from OpenAI, and is handled here: the session is configured with one `session.update`
/// after the service's `session.created`, and nothing is sent until `session.updated`; microphone audio
/// is resampled 24 kHz to 16 kHz and appended as base64 JSON; system notes are folded into the
/// instructions because this socket takes tool results but not message items; and answers arrive as
/// `response.audio.delta` / `response.audio_transcript.delta` rather than OpenAI's output names.
final class QwenRealtimeSession: @unchecked Sendable {
    private let configuration: QwenConfiguration
    private let socket: QwenSocketProtocol
    private let scheduler: QwenScheduler
    private let onEvent: ([String: Any]) -> Void
    private let onAudio: (Data) -> Void
    private let onReady: () -> Void
    private let onFailure: (String) -> Void
    private let onClosed: (String) -> Void

    /// 100 ms of 16 kHz mono PCM16, Qwen's own example append size.
    private static let appendBytes = 16_000 * 2 * 100 / 1000
    /// Four seconds of input speech may wait for `session.updated`; older audio is dropped.
    private static let maxQueuedAudio = 16_000 * 2 * 4
    private static let tailSeconds = 0.12
    private static let handshakeSeconds = 15.0

    private struct Response {
        var id: String?
        var active = true
        var audio = false
        var transcript = ""
        var transcriptSent = false
    }

    private var baseInstructions: String
    private var notes: [String] = []
    private var configSent = false
    private var configured = false
    private var closed = false

    /// Phone events that arrived before `session.updated`, in order. Audio has its own cap below.
    private var queued: [[String: Any]] = []
    private var queuedAudioBytes = 0
    private var pendingAudio = Data()
    private var appendTimer: QwenTimer?
    private var openTimer: QwenTimer?
    private var configureTimer: QwenTimer?

    private var response: Response?
    private var callsSent = Set<String>()
    private var audioTurn = false
    private var pendingCreate = false
    private var busyCreate = false
    private var createRetried = false
    private var carry = Data()
    private var resampler = LinearResampler(from: 24_000, to: 16_000)

    init(configuration: QwenConfiguration, socket: QwenSocketProtocol, scheduler: QwenScheduler,
         onEvent: @escaping ([String: Any]) -> Void,
         onAudio: @escaping (Data) -> Void,
         onReady: @escaping () -> Void,
         onFailure: @escaping (String) -> Void,
         onClosed: @escaping (String) -> Void) {
        self.configuration = configuration
        self.socket = socket
        self.scheduler = scheduler
        self.onEvent = onEvent
        self.onAudio = onAudio
        self.onReady = onReady
        self.onFailure = onFailure
        self.onClosed = onClosed
        baseInstructions = configuration.instructions
    }

    // MARK: Lifecycle

    /// Opens the socket and waits for the service's `session.created`. The link wires the socket's
    /// callbacks to this session before calling this.
    func start() {
        guard !closed else { return }
        // The socket's callbacks arrive on the same serial queue as every other call into this session.
        socket.onText = { [weak self] in self?.receiveText($0) }
        socket.onFailure = { [weak self] in self?.socketFailed($0) }
        socket.onClose = { [weak self] in self?.socketEnded($0) }
        socket.open()
        openTimer = scheduler.after(Self.handshakeSeconds) { [weak self] in
            self?.fail(AppLocalization.text(LocalizedStringResource("The Qwen connection opened but never started a session.")))
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        appendTimer?.cancel()
        openTimer?.cancel()
        configureTimer?.cancel()
        appendTimer = nil
        openTimer = nil
        configureTimer = nil
        pendingAudio = Data()
        queued = []
        queuedAudioBytes = 0
        socket.close()
    }

    /// The socket stopped after the session was set up (the 120-minute limit, a network drop).
    func socketEnded(_ reason: String?) {
        guard !closed else { return }
        let text = reason?.isEmpty == false ? reason! : AppLocalization.text(LocalizedStringResource("The socket closed."))
        if configured {
            closed = true
            appendTimer?.cancel()
            appendTimer = nil
            onClosed(clean(text))
        } else {
            fail(text)
        }
    }

    /// A socket-level failure. Before the session is configured it is a connect failure; after, the
    /// phone is told and the link reports the connection lost.
    func socketFailed(_ message: String) {
        guard !closed else { return }
        if configured {
            onEvent(Self.errorEvent(clean(message)))
            socketEnded(message)
        } else {
            fail(message)
        }
    }

    // MARK: The phone's side

    func receiveText(_ text: String) {
        guard !closed else { return }
        guard let data = text.data(using: .utf8),
              let incoming = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            onEvent(Self.errorEvent("the event is not JSON"))
            return
        }
        fromUpstream(incoming)
    }

    func receiveAudio(pcm24k: Data) {
        guard !closed, !pcm24k.isEmpty else { return }
        appendAudio(resampler.process(pcm24k))
    }

    /// Runs the pending tail now: the person stopped speaking, or the 120 ms timer fired.
    func flushAudioTail() {
        appendTimer?.cancel()
        appendTimer = nil
        flushAudio()
    }

    func fromPhone(_ event: [String: Any]) {
        guard !closed else { return }
        switch event["type"] as? String {
        case "conversation.item.create":
            let item = event["item"] as? [String: Any] ?? [:]
            if item["role"] as? String == "system" {
                // Qwen takes tool results and approvals, not system message items.
                if let text = Self.text(of: item), !text.isEmpty { note(text) }
                return
            }
            let parts = item["content"] as? [[String: Any]] ?? []
            if parts.contains(where: { $0["type"] as? String == "input_image" }) {
                // Screenshots are not sent; look and do already put the screen's element text in the result.
                return
            }
            if let audio = Self.inputAudio(item) {
                // Recorded speech from a DEBUG test run: the server's VAD answers it, so the phone's
                // following response.create must not trigger a second answer.
                audioTurn = true
                receiveAudio(pcm24k: audio)
                flushAudioTail()
                return
            }
            if item["type"] as? String == "function_call_output" { audioTurn = false }
            pushUpstream(event)
        case "response.create":
            if audioTurn { audioTurn = false; return }
            pendingCreate = true
            createRetried = false
            pushUpstream(event)
        case "response.cancel", "output_audio_buffer.clear":
            // VoiceModel.stopTalking sends both; one guarded cancel per active response is enough.
            cancelResponse()
        case "conversation.item.delete":
            return // screenshot housekeeping; the model never saw the image
        default:
            return
        }
    }

    // MARK: The model's events

    private func fromUpstream(_ incoming: [String: Any]) {
        switch incoming["type"] as? String {
        case "session.created":
            configureSession()
        case "session.updated":
            configure()
        case "rate_limits.updated":
            return
        case "input_audio_buffer.speech_started":
            // The person spoke over the answer. Qwen may interrupt by itself, but do not rely on it.
            if response?.active == true { cancelResponse() }
            onEvent(["type": "input_audio_buffer.speech_started"])
        case "input_audio_buffer.speech_stopped":
            onEvent(["type": "input_audio_buffer.speech_stopped"])
        case "conversation.item.input_audio_transcription.completed":
            if let transcript = incoming["transcript"] as? String, !transcript.isEmpty {
                onEvent(Self.userAdded())
                onEvent(["type": "conversation.item.input_audio_transcription.completed", "transcript": transcript])
            }
        case "conversation.item.input_audio_transcription.delta":
            return // the app shows whole transcripts
        case "response.created":
            response = Response(id: (incoming["response"] as? [String: Any])?["id"] as? String)
            // While a retry is armed, this response may be the one that blocked our response.create
            // (or a VAD answer to the person); keep the retry for response.done.
            if !busyCreate {
                pendingCreate = false
                createRetried = false
            }
            onEvent(incoming)
        case "response.audio.delta":
            receiveAnswerAudio(incoming)
        case "response.audio.done":
            return
        case "response.audio_transcript.delta":
            if let delta = incoming["delta"] as? String { response?.transcript += delta }
        case "response.audio_transcript.done":
            let text = (incoming["transcript"] as? String) ?? response?.transcript ?? ""
            finishTranscript(text)
        case "response.output_item.done":
            outputItem(incoming["item"] as? [String: Any])
        case "response.function_call_arguments.done":
            functionArguments(incoming)
        case "response.done":
            let status = (incoming["response"] as? [String: Any])?["status"] as? String
            finishOutput(status ?? "completed")
            onEvent(incoming)
            if busyCreate {
                // The response that blocked the tool continuation is over: ask again, once.
                busyCreate = false
                pendingCreate = true
                createRetried = true
                _ = toUpstream(["type": "response.create"])
            }
        case "error":
            handleError(incoming)
        default:
            return
        }
    }

    private func configureSession() {
        guard !configSent, !closed else { return }
        configSent = true
        openTimer?.cancel()
        openTimer = nil
        _ = toUpstream(sessionUpdate(instructions: instructions()))
        configureTimer = scheduler.after(Self.handshakeSeconds) { [weak self] in
            self?.fail(AppLocalization.text(LocalizedStringResource("Qwen did not confirm the session configuration.")))
        }
    }

    private func configure() {
        guard !configured, !closed else { return }
        configured = true
        configureTimer?.cancel()
        configureTimer = nil
        let waiting = queued
        queued = []
        queuedAudioBytes = 0
        for payload in waiting { _ = toUpstream(payload) }
        onReady()
    }

    private func sessionUpdate(instructions: String) -> [String: Any] {
        [
            "type": "session.update",
            "session": [
                "modalities": ["audio", "text"],
                "instructions": instructions,
                "audio": [
                    "input": [
                        "format": ["type": "pcm", "sample_rate": 16_000, "sample_format": "s16le",
                                   "channels": 1, "packing": "interleaved", "channel_layout": "mono"],
                    ],
                    "output": ["format": ["type": "pcm", "sample_rate": 24_000], "voice": configuration.voice],
                ],
                // The service auto-commits audio and auto-creates the response. Input transcription is
                // on by default (qwen3-asr-flash-realtime), so no transcription field is sent.
                "turn_detection": ["type": "semantic_vad", "threshold": 0.5, "silence_duration_ms": 500],
                "tools": configuration.tools,
            ],
        ]
    }

    /// The instructions: Poki's voice rules plus the app's notes, which Qwen cannot take as messages.
    private func instructions() -> String {
        baseInstructions + (notes.isEmpty ? "" : "\n\n# Notes from the app\n" + notes.joined(separator: "\n\n"))
    }

    /// A system note from VoiceModel, folded into the instructions and capped so the session keeps fitting.
    private func note(_ text: String) {
        notes.append(text)
        while notes.joined(separator: "\n\n").count > 4000, notes.count > 1 { notes.removeFirst() }
        pushUpstream(["type": "session.update", "session": ["instructions": instructions()]])
    }

    // MARK: Tools

    private func outputItem(_ item: [String: Any]?) {
        guard let item else { return }
        if item["type"] as? String == "function_call" {
            sendCall(callID: item["call_id"] as? String ?? item["id"] as? String,
                     name: item["name"] as? String, arguments: item["arguments"])
            return
        }
        if item["type"] as? String == "message", let response, !response.transcriptSent {
            let text = Self.messageText(item)
            if !text.isEmpty { finishTranscript(text) }
        }
    }

    /// Some servers name a finished tool call here and not in output_item.done; the phone needs one event.
    private func functionArguments(_ incoming: [String: Any]) {
        let item = incoming["item"] as? [String: Any]
        sendCall(callID: incoming["call_id"] as? String,
                 name: incoming["name"] as? String ?? item?["name"] as? String,
                 arguments: incoming["arguments"])
    }

    private func sendCall(callID: String?, name: String?, arguments: Any?) {
        guard let callID, !callID.isEmpty, let name, !name.isEmpty, !callsSent.contains(callID) else { return }
        callsSent.insert(callID)
        let payload: String
        if let text = arguments as? String {
            payload = text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let arguments,
                  let data = try? JSONSerialization.data(withJSONObject: arguments),
                  let text = String(data: data, encoding: .utf8) {
            payload = text
        } else {
            payload = "{}"
        }
        onEvent(["type": "response.output_item.done",
                 "item": ["type": "function_call", "call_id": callID, "name": name, "arguments": payload]])
    }

    private func finishTranscript(_ text: String) {
        guard !text.isEmpty, var state = response, !state.transcriptSent else { return }
        state.transcriptSent = true
        response = state
        onEvent(["type": "response.output_audio_transcript.done", "transcript": text])
    }

    private func finishOutput(_ status: String) {
        let state = response
        response = nil
        guard let state, state.audio else { return }
        // Qwen's statuses are completed / failed / in_progress / incomplete (no OpenAI-style cancelled).
        onEvent(["type": status == "completed" ? "output_audio_buffer.stopped" : "output_audio_buffer.cleared"])
    }

    /// Stops the active response on both sides, once: the phone drops its audio and Qwen cancels.
    private func cancelResponse() {
        guard response?.active == true else { return } // nothing to cancel: an upstream cancel would only error
        response = nil
        pushUpstream(["type": "response.cancel"])
        onEvent(["type": "output_audio_buffer.cleared"])
    }

    // MARK: Answer audio

    private func receiveAnswerAudio(_ incoming: [String: Any]) {
        guard let delta = incoming["delta"] as? String, !delta.isEmpty,
              let state = response, state.active else { return }
        if !state.audio {
            response?.audio = true
            onEvent(["type": "output_audio_buffer.started"])
        }
        let decoded = Data(base64Encoded: delta) ?? Data()
        // A fresh buffer every time: Data slices keep their indices, and the frame cutter counts from zero.
        var pcm = Data()
        pcm.append(carry)
        pcm.append(decoded)
        if pcm.count % 2 == 1 {
            // Keep a trailing half sample for the next delta instead of dropping it mid-stream.
            carry = Data([pcm.removeLast()])
        } else {
            carry = Data()
        }
        deliverFrames(pcm)
    }

    private func deliverFrames(_ pcm: Data) {
        guard !pcm.isEmpty else { return }
        var at = 0
        while at < pcm.count {
            let end = min(at + 960, pcm.count)
            onAudio(pcm.subdata(in: at..<end))
            at = end
        }
    }

    // MARK: Errors

    private func handleError(_ incoming: [String: Any]) {
        let raw = (incoming["error"] as? [String: Any])?["message"] as? String
            ?? incoming["message"] as? String
            ?? AppLocalization.text(LocalizedStringResource("Unknown error from Qwen."))
        let message = clean(raw)
        // A rejected session.update means no audio can flow: end rather than talk into nothing.
        guard configured else { fail(message); return }
        // The cancel is guarded, but Qwen may already have ended the response itself; its refusal then
        // is expected and must not become an error in the phone's conversation.
        if message.range(of: "no active response|nothing to cancel|not active", options: [.regularExpression, .caseInsensitive]) != nil {
            return
        }
        if pendingCreate,
           message.range(of: "pending response|response (is )?in progress|user is speaking", options: [.regularExpression, .caseInsensitive]) != nil {
            // One response at a time: the tool result itself was accepted; retry only response.create
            // when response.done says the blocking response has ended.
            if !createRetried {
                busyCreate = true
            } else {
                pendingCreate = false
                onEvent(Self.errorEvent(message))
            }
            return
        }
        onEvent(Self.errorEvent(message))
    }

    /// Error text with the API key removed if the service echoes it.
    private func clean(_ text: String) -> String {
        var message = text
        if !configuration.key.isEmpty { message = message.replacingOccurrences(of: configuration.key, with: "[redacted]") }
        return message.replacingOccurrences(of: #"sk-[A-Za-z0-9_-]+"#, with: "[redacted]", options: .regularExpression)
    }

    private func fail(_ message: String) {
        guard !closed else { return }
        let text = clean(message)
        onFailure(text)
        close()
    }

    // MARK: Sending

    private func pushUpstream(_ payload: [String: Any]) {
        if configured { _ = toUpstream(payload) } else { queued.append(payload) }
    }

    @discardableResult
    private func toUpstream(_ payload: [String: Any]) -> Bool {
        guard !closed, configSent,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return false }
        return socket.send(text)
    }

    // MARK: Input audio

    private func appendAudio(_ pcm: Data) {
        guard !closed, !pcm.isEmpty else { return }
        pendingAudio.append(pcm)
        if pendingAudio.count >= Self.appendBytes {
            flushAudio()
        } else if appendTimer == nil {
            // A tail shorter than 100 ms still goes out promptly: server VAD needs it to end the turn.
            appendTimer = scheduler.after(Self.tailSeconds) { [weak self] in
                self?.appendTimer = nil
                self?.flushAudio()
            }
        }
    }

    private func flushAudio() {
        appendTimer?.cancel()
        appendTimer = nil
        let pcm = pendingAudio
        pendingAudio = Data()
        guard !pcm.isEmpty else { return }
        let append: [String: Any] = ["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()]
        if configured {
            _ = toUpstream(append)
            return
        }
        queued.append(append)
        queuedAudioBytes += pcm.count
        // Drop the oldest audio, never a tool result or a note.
        while queuedAudioBytes > Self.maxQueuedAudio {
            guard let index = queued.firstIndex(where: { $0["type"] as? String == "input_audio_buffer.append" }) else { break }
            let dropped = queued.remove(at: index)
            let bytes = (dropped["audio"] as? String).flatMap { Data(base64Encoded: $0) }?.count ?? 0
            queuedAudioBytes -= bytes
        }
    }

    // MARK: Event shapes

    private static func errorEvent(_ message: String) -> [String: Any] {
        ["type": "error", "error": ["type": "server_error", "message": message]]
    }

    private static func userAdded() -> [String: Any] {
        ["type": "conversation.item.added", "item": ["type": "message", "role": "user"]]
    }

    private static func text(of item: [String: Any]) -> String? {
        let parts = item["content"] as? [[String: Any]] ?? []
        let text = parts.compactMap { part -> String? in
            if let text = part["text"] as? String, !text.isEmpty { return text }
            if let transcript = part["transcript"] as? String, !transcript.isEmpty { return transcript }
            return nil
        }
        return text.isEmpty ? nil : text.joined(separator: "\n")
    }

    private static func messageText(_ item: [String: Any]) -> String {
        text(of: item) ?? ""
    }

    private static func inputAudio(_ item: [String: Any]) -> Data? {
        let parts = item["content"] as? [[String: Any]] ?? []
        var audio = Data()
        for part in parts where part["type"] as? String == "input_audio" {
            if let encoded = part["audio"] as? String, let data = Data(base64Encoded: encoded) { audio.append(data) }
        }
        return audio.isEmpty ? nil : audio
    }
}

/// Mono 16-bit PCM resampled linearly, carrying the phase and the last sample across buffers so a
/// conversation's microphone audio does not click at every 20 ms frame.
struct LinearResampler {
    private let step: Double
    private var position: Double = 0
    private var previous: Int16 = 0

    init(from inputRate: Double, to outputRate: Double) {
        step = inputRate / outputRate
    }

    mutating func process(_ pcm: Data) -> Data {
        let count = pcm.count / 2
        guard count > 0, step > 0 else { return Data() }
        let samples = pcm.withUnsafeBytes { raw -> [Int16] in
            let bound = raw.bindMemory(to: Int16.self)
            return Array(bound.prefix(count))
        }
        var output = Data(capacity: Int(Double(count) / step + 2) * 2)
        while position < Double(count) {
            let left = Int(floor(position))
            let weight = position - Double(left)
            let a: Int16
            let b: Int16
            if left < 0 {
                a = previous
                b = samples[0]
            } else if left >= count - 1 {
                a = samples[count - 1]
                b = a
            } else {
                a = samples[left]
                b = samples[left + 1]
            }
            let mixed = Double(a) + (Double(b) - Double(a)) * weight
            let value = Int16(max(-32768, min(32767, mixed.rounded())))
            withUnsafeBytes(of: value.littleEndian) { output.append(contentsOf: $0) }
            position += step
        }
        position -= Double(count)
        previous = samples[count - 1]
        return output
    }
}
