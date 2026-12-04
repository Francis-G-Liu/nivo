import AVFoundation
import Foundation

/// One conversation with a voice server of the person's own: events as JSON text frames and audio as
/// binary frames (24 kHz mono PCM16), both ways, over one WebSocket. The events are named as OpenAI's
/// Realtime API names them, so VoiceModel runs a local conversation with the code it already has.
///
/// The microphone and speaker are LocalAudioIO's; text and audio go out in order on one serial queue,
/// because the model's step result must reach the server before the request for its answer.
final class LocalVoiceLink: NSObject, VoiceConnection, @unchecked Sendable {
    private let local: LocalVoice
    private let onEvent: @MainActor ([String: Any]) -> Void
    private let onClosed: @MainActor (String) -> Void
    private let audio = LocalAudioIO()
    private let outbox = DispatchQueue(label: "nivo.localvoice.out")
    private let lock = NSLock()

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    /// The server's session.created arrived: events go both ways now.
    private var opened = false
    private var closing = false
    /// Why the socket failed before it opened: connect reports it.
    private var failure: Error?
    private var bytesIn = 0
    private var bytesOut = 0
    private var eventsIn = 0

    init(local: LocalVoice, onEvent: @escaping @MainActor ([String: Any]) -> Void, onClosed: @escaping @MainActor (String) -> Void) {
        self.local = local
        self.onEvent = onEvent
        self.onClosed = onClosed
    }

    /// `microphone: false` (test runs) opens no audio at all: the answer is received and dropped.
    func connect(secret: String, base: URL?, microphone: Bool, direct: Bool) async throws {
        guard let url = local.websocket(token: secret) else { throw VoiceError.localAddress }
        if microphone {
            try await audio.start()
            audio.onAudio = { [weak self] pcm in self?.send(pcm) }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 8 << 20
        self.session = session
        self.task = task
        task.resume()
        receive(task)
        // The session is open once the server has said session.created. Ten seconds is the bridge's
        // own patience for a phone that cannot reach it.
        let deadline = Date().addingTimeInterval(10)
        while true {
            if let failure = lock.withLock({ failure }) {
                await MainActor.run { AppLog.shared.add("voice", "local voice: \(failure.localizedDescription)") }
                throw failure
            }
            if lock.withLock({ opened }) { break }
            if Date() > deadline { throw VoiceError.localOffline }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self, weak task] result in
            guard let self, let task else { return }
            switch result {
            case .failure(let error):
                self.failed(error)
            case .success(let message):
                switch message {
                case .string(let text): self.received(text)
                case .data(let data): self.received(data)
                @unknown default: break
                }
                self.receive(task)
            }
        }
    }

    private func received(_ text: String) {
        guard let data = text.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        lock.withLock {
            opened = true
            eventsIn += 1
        }
        // The server dropped its audio (the person spoke over the answer): drop what is still queued here.
        if event["type"] as? String == "output_audio_buffer.cleared" { audio.stopPlaying() }
        let onEvent = onEvent
        Task { @MainActor in onEvent(event) }
    }

    private func received(_ data: Data) {
        lock.withLock { bytesIn += data.count }
        audio.play(data)
    }

    private func send(_ pcm: Data) {
        guard lock.withLock({ opened && !closing }), let task else { return }
        lock.withLock { bytesOut += pcm.count }
        outbox.async { task.send(.data(pcm)) { _ in } }
    }

    private func failed(_ error: Error) {
        lock.lock()
        if !opened {
            if failure == nil { failure = error }
            lock.unlock()
            return
        }
        if closing {
            lock.unlock()
            return
        }
        closing = true
        lock.unlock()
        let reason = "the local voice server closed the connection (\(error.localizedDescription))"
        let onClosed = onClosed
        Task { @MainActor in onClosed(reason) }
    }

    @discardableResult
    func send(_ event: [String: Any]) -> Bool {
        if let type = event["type"] as? String, type == "response.cancel" || type == "output_audio_buffer.clear" {
            audio.stopPlaying()
        }
        guard lock.withLock({ opened && !closing }), let task,
              let data = try? JSONSerialization.data(withJSONObject: event),
              let text = String(data: data, encoding: .utf8) else { return false }
        lock.withLock { bytesOut += text.utf8.count }
        outbox.async { task.send(.string(text)) { _ in } }
        return true
    }

    func setRemoteVolume(_ value: Double) {
        audio.setVolume(value)
    }

    /// One log line about the conversation: the audio session, and what went each way.
    func diagnose(_ write: @escaping @MainActor (String) -> Void) {
        let session = AVAudioSession.sharedInstance()
        let (sent, received, events) = lock.withLock { (bytesOut, bytesIn, eventsIn) }
        let line = "local voice: \(local.display), audio session \(session.category.rawValue) \(session.mode.rawValue), input \(session.isInputAvailable), sent \(sent) bytes, received \(received) bytes in \(events) events"
        Task { @MainActor in write(line) }
    }

    func close() {
        let first = lock.withLock { () -> Bool in
            guard !closing else { return false }
            closing = true
            return true
        }
        guard first else { return }
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
        task = nil
        session = nil
        audio.onAudio = nil
        audio.close()
    }
}
