import AVFoundation
import Foundation

/// A conversation whose server runs in this app. It speaks the self-hosted server's events but has no
/// socket: VoiceModel's events and the microphone's PCM go into one ordered stream, the session's
/// events come back through one MainActor mailbox, and its frames go straight to LocalAudioIO.
final class InProcessVoiceLink: NSObject, VoiceConnection, @unchecked Sendable {
    private let makeBackend: @Sendable () async throws -> VoiceBackend
    private let onEvent: @MainActor ([String: Any]) -> Void
    private let onClosed: @MainActor (String) -> Void
    private let audio: LocalAudioIO

    private let input: AsyncStream<OnDeviceSession.Input>
    private let inputContinuation: AsyncStream<OnDeviceSession.Input>.Continuation
    private let events: AsyncStream<[String: Any]>
    private let eventContinuation: AsyncStream<[String: Any]>.Continuation

    private let lock = NSLock()
    private var session: OnDeviceSession?
    private var backend: VoiceBackend?
    private var consumer: Task<Void, Never>?
    private var mailbox: Task<Void, Never>?
    private var opened = false
    private var closing = false
    private var failure: Error?
    private var volume = 1.0
    private var bytesIn = 0
    private var bytesOut = 0
    private var eventsIn = 0

    init(makeBackend: @escaping @Sendable () async throws -> VoiceBackend,
         onEvent: @escaping @MainActor ([String: Any]) -> Void,
         onClosed: @escaping @MainActor (String) -> Void,
         audio: LocalAudioIO = LocalAudioIO()) {
        self.makeBackend = makeBackend
        self.onEvent = onEvent
        self.onClosed = onClosed
        self.audio = audio
        let (inputStream, inputCont) = AsyncStream.makeStream(of: OnDeviceSession.Input.self, bufferingPolicy: .unbounded)
        let (eventStream, eventCont) = AsyncStream.makeStream(of: [String: Any].self, bufferingPolicy: .unbounded)
        input = inputStream
        inputContinuation = inputCont
        events = eventStream
        eventContinuation = eventCont
        super.init()
    }

    convenience init(onEvent: @escaping @MainActor ([String: Any]) -> Void,
                     onClosed: @escaping @MainActor (String) -> Void) {
        self.init(makeBackend: {
            try await MainActor.run { try OnDeviceSettings.makeBackend() }
        }, onEvent: onEvent, onClosed: onClosed)
    }

    func connect(secret: String, base: URL?, microphone: Bool, direct: Bool) async throws {
        guard lock.withLock({ !closing && !opened }) else { return }
        if microphone {
            do {
                try await audio.start()
            } catch {
                audio.close()
                lock.withLock { failure = error }
                throw error
            }
            audio.onAudio = { [weak self] pcm in self?.incoming(pcm) }
        }

        let backend: VoiceBackend
        do {
            backend = try await makeBackend()
        } catch {
            audio.onAudio = nil
            audio.close()
            lock.withLock { failure = error }
            throw error
        }
        lock.withLock { self.backend = backend }
        do {
            try await backend.prepare()
        } catch {
            audio.onAudio = nil
            audio.close()
            await backend.close()
            lock.withLock { failure = error }
            throw error
        }

        let session = OnDeviceSession(
            backend: backend,
            language: AppLocalization.language,
            emit: { [weak self] event in self?.eventContinuation.yield(event) },
            play: { [weak self] pcm in self?.audio.play(pcm) }
        )
        lock.withLock { self.session = session }
        audio.setVolume(lock.withLock { volume })

        // One MainActor consumer, so the order OpenAI's protocol depends on survives.
        let events = events
        mailbox = Task { @MainActor [weak self] in
            for await event in events {
                guard let self else { return }
                self.deliver(event)
            }
        }
        let input = input
        consumer = Task { [session] in
            for await item in input {
                if Task.isCancelled { return }
                await session.receive(item)
            }
        }

        await session.start()

        // The session says session.created at once; ten seconds is the remote link's own patience.
        let deadline = Date().addingTimeInterval(10)
        while true {
            let pending: Error? = lock.withLock { failure ?? (closing ? VoiceError.localOffline : nil) }
            if let pending { throw pending }
            if lock.withLock({ opened }) { break }
            if Date() > deadline { throw VoiceError.localOffline }
            try await Task.sleep(for: .milliseconds(20))
        }
        await session.setVolume(lock.withLock { volume })
    }

    @discardableResult
    func send(_ event: [String: Any]) -> Bool {
        if let type = event["type"] as? String, type == "response.cancel" || type == "output_audio_buffer.clear" {
            audio.stopPlaying()
        }
        guard lock.withLock({ opened && !closing }) else { return false }
        lock.withLock { bytesOut += 1 }
        inputContinuation.yield(.event(event))
        return true
    }

    func setRemoteVolume(_ value: Double) {
        lock.withLock { volume = value }
        audio.setVolume(value)
        let session = session
        Task { await session?.setVolume(value) }
    }

    func diagnose(_ write: @escaping @MainActor (String) -> Void) {
        let session = AVAudioSession.sharedInstance()
        let (sent, received, count) = lock.withLock { (bytesOut, bytesIn, eventsIn) }
        let model = backend?.info.model ?? "no model"
        let line = "on-device voice: \(model), language \(AppLocalization.language), audio session \(session.category.rawValue) \(session.mode.rawValue), input \(session.isInputAvailable), sent \(sent) events, received \(received) audio bytes in \(count) events"
        Task { @MainActor in write(line) }
    }

    func close() {
        let first = lock.withLock { () -> Bool in
            guard !closing else { return false }
            closing = true
            return true
        }
        guard first else { return }
        inputContinuation.finish()
        eventContinuation.finish()
        consumer?.cancel()
        mailbox?.cancel()
        consumer = nil
        mailbox = nil
        let session = self.session
        self.session = nil
        audio.onAudio = nil
        audio.close()
        Task { await session?.close() }
    }

    private func incoming(_ pcm: Data) {
        guard lock.withLock({ opened && !closing }) else { return }
        lock.withLock { bytesIn += pcm.count }
        inputContinuation.yield(.audio(pcm))
    }

    @MainActor
    private func deliver(_ event: [String: Any]) {
        if let type = event["type"] as? String, type == "output_audio_buffer.cleared" {
            audio.stopPlaying()
        }
        lock.withLock {
            eventsIn += 1
            opened = true
        }
        onEvent(event)
    }
}
