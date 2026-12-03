import AVFoundation
import Foundation

/// One conversation with Qwen3.8-Omni-Flash-Realtime at Alibaba Cloud, straight from the iPhone:
/// events as JSON text frames over one WSS socket, audio both ways through LocalAudioIO. It follows
/// LocalVoiceLink's shape, but Qwen's socket speaks its own dialect (`session.update` before anything
/// else, PCM inside `input_audio_buffer.append`, `response.audio.delta` for the answer), so every event
/// passes through `QwenRealtimeSession`, which translates it to the OpenAI-shaped events VoiceModel
/// already runs. The API key is sent as the WebSocket handshake's Bearer credential and never appears
/// in a log or an event.
final class QwenVoiceLink: NSObject, VoiceConnection, @unchecked Sendable {
    private let supplied: QwenConfiguration?
    private let onEvent: @MainActor ([String: Any]) -> Void
    private let onClosed: @MainActor (String) -> Void
    private let audio = LocalAudioIO()
    /// One serial queue owns the socket adapter and the session: events keep the order the model needs
    /// (a tool result before the request for the answer to it).
    private let queue = DispatchQueue(label: "poki.qwen.out")
    private let lock = NSLock()

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var socketDelegate: QwenSocketDelegate?
    private var realtime: QwenRealtimeSession?
    private var configuration: QwenConfiguration?

    /// The service's session.created/updated handshake finished and the phone's event came back.
    private var opened = false
    private var closing = false
    /// Why the handshake failed: connect reports it.
    private var failure: Error?
    private var sentBytes = 0
    private var receivedBytes = 0
    private var eventsIn = 0

    /// `configuration` is for the account page's Test Connection, which tries values not saved yet.
    /// A conversation passes nil and reads the saved account when it connects.
    init(configuration: QwenConfiguration? = nil,
         onEvent: @escaping @MainActor ([String: Any]) -> Void,
         onClosed: @escaping @MainActor (String) -> Void) {
        supplied = configuration
        self.onEvent = onEvent
        self.onClosed = onClosed
    }

    /// `secret` and `base` belong to the token-based engines: Qwen's key and address are in its account.
    /// `microphone: false` (Test Connection) opens no audio at all.
    func connect(secret: String, base: URL?, microphone: Bool, direct: Bool) async throws {
        let configuration = try supplied ?? QwenSettings.configuration()
        self.configuration = configuration

        if microphone {
            try await audio.start()
            audio.onAudio = { [weak self] pcm in
                guard let self else { return }
                self.queue.async { self.realtime?.receiveAudio(pcm24k: pcm) }
            }
        }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = 30
        sessionConfiguration.waitsForConnectivity = false
        let delegate = QwenSocketDelegate()
        let session = URLSession(configuration: sessionConfiguration, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: configuration.endpoint, timeoutInterval: 30)
        request.setValue("Bearer \(configuration.key)", forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 8 << 20
        self.session = session
        self.task = task
        self.socketDelegate = delegate

        let socket = QwenSocket(task: task, queue: queue, counters: self)
        let realtime = QwenRealtimeSession(
            configuration: configuration,
            socket: socket,
            scheduler: QueueScheduler(queue: queue),
            onEvent: { [weak self] event in self?.forward(event) },
            onAudio: { [weak self] pcm in self?.audio.play(pcm) },
            onReady: { [weak self] in self?.lock.withLock { self?.opened = true } },
            onFailure: { [weak self] message in self?.linkFailed(message) },
            onClosed: { [weak self] reason in self?.linkClosed(reason) })
        self.realtime = realtime

        delegate.onClose = { [weak self] code, data in
            let text = data.flatMap { String(data: $0, encoding: .utf8) }
            guard let self else { return }
            self.queue.async {
                let codeText = String(code.rawValue) + (text.map { ": \($0)" } ?? "")
                let reason = AppLocalization.text(LocalizedStringResource("Qwen closed the connection (code \(codeText))."))
                self.realtime?.socketEnded(reason)
            }
        }

        queue.async { realtime.start() }

        // The session's own timers (15 s each) and the request timeout end a stalled handshake first;
        // this is the outer backstop. The server's session.created and session.updated both have to
        // arrive before the phone sends anything.
        let deadline = Date().addingTimeInterval(35)
        while true {
            if let failure = lock.withLock({ failure }) { throw failure }
            if lock.withLock({ opened }) { break }
            if Date() > deadline { throw VoiceError.qwen(AppLocalization.text(LocalizedStringResource("Qwen did not answer in time. Check the API key, workspace ID and region, then try again."))) }
            try await Task.sleep(for: .milliseconds(20))
        }
        // VoiceModel starts a conversation when it hears this, exactly as the other engines announce it.
        await MainActor.run { [onEvent] in onEvent(["type": "session.created", "session": ["model": configuration.model]]) }
    }

    @discardableResult
    func send(_ event: [String: Any]) -> Bool {
        if let type = event["type"] as? String, type == "response.cancel" || type == "output_audio_buffer.clear" {
            audio.stopPlaying()
        }
        guard lock.withLock({ opened && !closing && failure == nil }) else { return false }
        queue.async { [weak self] in self?.realtime?.fromPhone(event) }
        return true
    }

    func setRemoteVolume(_ value: Double) {
        audio.setVolume(value)
    }

    /// One log line about the conversation: where it runs and what went each way, never the key.
    func diagnose(_ write: @escaping @MainActor (String) -> Void) {
        let session = AVAudioSession.sharedInstance()
        let configuration = self.configuration
        let (sent, received, events) = lock.withLock { (sentBytes, receivedBytes, eventsIn) }
        let where_ = configuration.map { "\($0.region.rawValue) \($0.model), host \($0.endpoint.host() ?? "?")" } ?? "not configured"
        let line = "qwen voice: \(where_), audio session \(session.category.rawValue) \(session.mode.rawValue), input \(session.isInputAvailable), sent \(sent) bytes, received \(received) bytes in \(events) events"
        Task { @MainActor in write(line) }
    }

    func close() {
        let first = lock.withLock { () -> Bool in
            guard !closing else { return false }
            closing = true
            return true
        }
        guard first else { return }
        queue.sync {
            realtime?.close()
            realtime = nil
        }
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
        task = nil
        session = nil
        socketDelegate = nil
        audio.onAudio = nil
        audio.close()
    }

    // MARK: Session callbacks (on `queue`)

    private func forward(_ event: [String: Any]) {
        if event["type"] as? String == "output_audio_buffer.cleared" { audio.stopPlaying() }
        let onEvent = onEvent
        Task { @MainActor in onEvent(event) }
    }

    private func linkFailed(_ message: String) {
        lock.withLock {
            if failure == nil { failure = VoiceError.qwen(message) }
        }
    }

    private func linkClosed(_ reason: String) {
        let shouldReport = lock.withLock { () -> Bool in
            guard opened, !closing else { return false }
            closing = true
            return true
        }
        guard shouldReport else { return }
        let text = AppLocalization.text(LocalizedStringResource("The Qwen connection closed.")) + " (\(reason))"
        let onClosed = onClosed
        Task { @MainActor in onClosed(text) }
    }

    fileprivate func count(sent bytes: Int) {
        lock.withLock { sentBytes += bytes }
    }

    fileprivate func count(received bytes: Int) {
        lock.withLock { receivedBytes += bytes }
    }

    fileprivate func count(event: Int) {
        lock.withLock { eventsIn += event }
    }
}

/// A test connection from the Qwen account pages: open a session with values on the form, wait until
/// Qwen has confirmed its configuration, then close. It uses no microphone and speaks no answer.
enum QwenConnectionTest {
    /// The model Qwen accepted, for the page's confirmation line.
    @MainActor
    static func run(configuration: QwenConfiguration) async throws -> String {
        let link = QwenVoiceLink(configuration: configuration, onEvent: { _ in }, onClosed: { _ in })
        do {
            try await link.connect(secret: "test", base: nil, microphone: false, direct: true)
        } catch {
            link.close()
            throw error
        }
        link.close()
        return configuration.model
    }
}

// MARK: - Socket

/// Adapts URLSessionWebSocketTask to the session's synchronous socket protocol. Receiving continues
/// until the task fails; every callback is delivered on the link's serial queue.
private final class QwenSocket: QwenSocketProtocol, @unchecked Sendable {
    var onText: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    var onClose: ((String?) -> Void)?

    private let task: URLSessionWebSocketTask
    private let queue: DispatchQueue
    private weak var counters: QwenVoiceLink?
    private let state = NSLock()
    private var stopped = false

    init(task: URLSessionWebSocketTask, queue: DispatchQueue, counters: QwenVoiceLink) {
        self.task = task
        self.queue = queue
        self.counters = counters
    }

    func open() {
        task.resume()
        receive()
    }

    @discardableResult
    func send(_ text: String) -> Bool {
        let open = state.withLock { !stopped }
        guard open else { return false }
        counters?.count(sent: text.utf8.count)
        task.send(.string(text)) { _ in }
        return true
    }

    func close() {
        let first = state.withLock { () -> Bool in
            guard !stopped else { return false }
            stopped = true
            return true
        }
        guard first else { return }
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.queue.async { [weak self] in
                    guard let self, self.state.withLock({ !self.stopped }) else { return }
                    self.onFailure?(error.localizedDescription)
                }
            case .success(let message):
                self.queue.async { [weak self] in
                    guard let self, self.state.withLock({ !self.stopped }) else { return }
                    switch message {
                    case .string(let text):
                        self.counters?.count(received: text.utf8.count)
                        self.counters?.count(event: 1)
                        self.onText?(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.counters?.count(received: data.count)
                            self.counters?.count(event: 1)
                            self.onText?(text)
                        }
                    @unknown default:
                        break
                    }
                }
                self.receive()
            }
        }
    }
}

/// URLSession reports a close code and reason here; the session turns it into the phone's
/// "Connection lost" line. It never keeps the link alive: the closure captures the link weakly.
private final class QwenSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    var onClose: ((URLSessionWebSocketTask.CloseCode, Data?) -> Void)?

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        onClose?(closeCode, reason)
    }
}

// MARK: - Timers

/// Runs the session's timers on its own queue. A canceled timer does nothing when it fires.
private final class QueueScheduler: QwenScheduler, @unchecked Sendable {
    private let queue: DispatchQueue

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) -> QwenTimer {
        let timer = ScheduledTimer()
        queue.asyncAfter(deadline: .now() + seconds) { timer.run(work) }
        return timer
    }
}

private final class ScheduledTimer: QwenTimer, @unchecked Sendable {
    private let state = NSLock()
    private var cancelled = false

    func cancel() {
        state.withLock { cancelled = true }
    }

    func run(_ work: () -> Void) {
        let cancelled = state.withLock { cancelled }
        guard !cancelled else { return }
        work()
    }
}
