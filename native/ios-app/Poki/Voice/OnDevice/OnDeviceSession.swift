import Foundation

/// The on-device voice server's session, ported from `src/local-voice/session.mjs`. It speaks the
/// same events as a self-hosted server, so `VoiceModel` runs it with the code it already has.
///
/// The session is an actor: VoiceModel's events and the microphone's PCM arrive on one ordered
/// stream, and every state change happens here. Backends do their slow work in tasks; the session
/// keeps their results only while the response that asked for them is still alive.
actor OnDeviceSession {
    enum Input: @unchecked Sendable {
        case event([String: Any])
        case audio(Data)
    }

    private struct Response {
        let id: String
        let epoch: Int
        var cancelled = false
    }

    let id: String
    private let backend: VoiceBackend
    private let language: String
    private let emit: @Sendable ([String: Any]) -> Void
    private let play: @Sendable (Data) -> Void

    private var vad: EnergyVad
    private var history: [VoiceMessage] = []
    private var response: Response?
    private var outputActive = false
    private var sequence = 0
    private var responseEpoch = 0
    private var started = false
    private var closed = false

    private var pendingAudio: [Data] = []
    private var pendingUtterance = false
    private var image: String?
    private var utteranceTask: Task<Void, Never>?
    private var responseTask: Task<Void, Never>?

    init(backend: VoiceBackend,
         language: String,
         emit: @escaping @Sendable ([String: Any]) -> Void,
         play: @escaping @Sendable (Data) -> Void) {
        self.backend = backend
        self.language = language
        self.emit = emit
        self.play = play
        self.id = "local-\(UUID().uuidString.prefix(8).lowercased())"
        self.vad = EnergyVad(EnergyVad.Config(threshold: backend.info.vadThreshold,
                                              silenceMs: backend.info.silenceMs,
                                              prefixMs: backend.info.prefixMs,
                                              maxTurnMs: backend.info.maxTurnMs))
    }

    /// The first event of every conversation, as OpenAI's Realtime API sends it.
    func start() {
        guard !started, !closed else { return }
        started = true
        emit(OnDeviceProtocol.sessionCreated(id: id, model: backend.info.model))
    }

    func receive(_ input: Input) {
        guard !closed else { return }
        switch input {
        case .event(let event): receiveEvent(event)
        case .audio(let pcm): heard(pcm)
        }
    }

    func setVolume(_ value: Double) async {
        await backend.setVolume(value)
    }

    /// AppLog is MainActor-bound; the line still lands, and its order does not matter to a reader.
    private func log(_ message: String) {
        Task { @MainActor in AppLog.shared.add("voice", message) }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        responseEpoch += 1
        responseTask?.cancel()
        utteranceTask?.cancel()
        responseTask = nil
        utteranceTask = nil
        response = nil
        outputActive = false
        await backend.close()
    }

    // MARK: Microphone

    private func heard(_ pcm: Data) {
        for event in vad.push(pcm) {
            switch event {
            case .start:
                // Before the clear, so VoiceModel still sees the answer as spoken over.
                emit(OnDeviceProtocol.speechStarted)
                cancel()
            case .stop(let pcm, let ms):
                // Durations and sizes only: the log must never hold what the person said.
                log("speech ended: \(ms) ms, \(pcm.count) bytes")
                emit(OnDeviceProtocol.speechStopped)
                startUtterance(pcm)
            }
        }
    }

    private func startUtterance(_ pcm: Data) {
        utteranceTask?.cancel()
        let backend = backend
        let language = language
        utteranceTask = Task { [weak self] in
            do {
                let text = try await backend.transcribe(pcm, language: language)
                if Task.isCancelled { return }
                await self?.heard(text)
            } catch {
                if Task.isCancelled { return }
                await self?.fail(error)
            }
        }
    }

    private func heard(_ text: String) {
        guard !closed else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        log("transcribed \(text.count) characters")
        guard !text.isEmpty else {
            let sorry = AppLocalization.text(LocalizedStringResource("I didn’t catch that. Could you say it again?"))
            startResponse(fixed: sorry)
            return
        }
        emit(OnDeviceProtocol.userAdded)
        emit(OnDeviceProtocol.transcription(text))
        history.append(.user(text))
        if backend.info.autoRespond { startResponse() }
    }

    // MARK: Responses

    private func startResponse(fixed: String? = nil) {
        guard response == nil, !closed else { return }
        sequence += 1
        responseEpoch += 1
        let epoch = responseEpoch
        let id = "resp_\(sequence)"
        response = Response(id: id, epoch: epoch)
        emit(OnDeviceProtocol.responseCreated(id: id, model: backend.info.model))

        let backend = backend
        let language = language
        let image = image
        let history = history
        responseTask = Task { [weak self] in
            do {
                let step: VoiceStep
                if let fixed {
                    step = .answer(VoiceAnswer(text: fixed, speech: fixed))
                } else {
                    step = try await backend.next(history: history, language: language, image: image)
                }
                if Task.isCancelled { return }
                await self?.apply(step, epoch: epoch)
            } catch {
                if Task.isCancelled { return }
                await self?.fail(error)
            }
        }
    }

    private func apply(_ step: VoiceStep, epoch: Int) async {
        guard response?.epoch == epoch, response?.cancelled == false, !closed else { return }
        switch step {
        case .tool(let callID, let name, let argumentsJSON):
            history.append(.assistantToolCall(id: callID, name: name, argumentsJSON: argumentsJSON))
            emit(OnDeviceProtocol.functionCall(callID: callID, name: name, argumentsJSON: argumentsJSON))
            finish("completed", epoch: epoch)
        case .answer(let value):
            await answer(value, epoch: epoch)
        }
    }

    private func answer(_ answer: VoiceAnswer, epoch: Int) async {
        guard response?.epoch == epoch, response?.cancelled == false, !closed else { return }
        emit(OnDeviceProtocol.transcriptDone(answer.text))
        emit(OnDeviceProtocol.outputStarted)
        outputActive = true

        if let pcm = answer.pcm {
            for chunk in OnDeviceProtocol.chunks(pcm) {
                try? await Task.sleep(for: .milliseconds(OnDeviceProtocol.frameMs))
                guard response?.epoch == epoch, response?.cancelled == false, !closed else { return }
                play(chunk)
            }
        } else if let speech = answer.speech {
            do {
                try await backend.speak(speech, language: language)
            } catch {
                // The transcript is still the answer; keep the turn moving.
            }
            guard response?.epoch == epoch, response?.cancelled == false, !closed else { return }
        }

        outputActive = false
        emit(OnDeviceProtocol.outputStopped)
        history.append(.assistant(answer.text))
        finish("completed", epoch: epoch)
    }

    private func finish(_ status: String, epoch: Int) {
        guard let current = response, current.epoch == epoch else { return }
        response = nil
        outputActive = false
        emit(OnDeviceProtocol.responseDone(id: current.id, status: status))
    }

    private func cancel() {
        let active = response != nil || outputActive
        if var current = response {
            current.cancelled = true
            response = current
        }
        responseEpoch += 1
        outputActive = false
        responseTask?.cancel()
        utteranceTask?.cancel()
        responseTask = nil
        utteranceTask = nil
        let backend = backend
        Task { await backend.stopSpeaking() }

        guard active else { return }
        emit(OnDeviceProtocol.outputCleared)
        if let current = response {
            response = nil
            emit(OnDeviceProtocol.responseDone(id: current.id, status: "cancelled"))
        }
    }

    private func fail(_ error: Error) {
        guard !closed else { return }
        let message = (error as? VoiceError)?.words
            ?? (error as? LocalizedError)?.errorDescription
            ?? error.localizedDescription
        log("on-device error: \(message)")
        emit(OnDeviceProtocol.errorEvent(message))
        guard let current = response else { return }
        response = nil
        outputActive = false
        emit(OnDeviceProtocol.responseDone(id: current.id, status: "failed"))
    }

    // MARK: VoiceModel's events

    private func receiveEvent(_ event: [String: Any]) {
        guard let type = event["type"] as? String else { return }
        switch type {
        case "conversation.item.create":
            guard let item = event["item"] as? [String: Any] else { return }
            receiveItem(item)
        case "response.create":
            if pendingUtterance {
                pendingUtterance = false
                let pcm = pendingAudio.reduce(into: Data()) { $0.append($1) }
                pendingAudio = []
                startUtterance(pcm)
            } else {
                startResponse()
            }
        case "response.cancel", "output_audio_buffer.clear":
            cancel()
        default:
            break
        }
    }

    private func receiveItem(_ item: [String: Any]) {
        if item["type"] as? String == "function_call_output", let callID = item["call_id"] as? String {
            let output = item["output"] as? String ?? "\(item["output"] ?? "")"
            history.append(.tool(callID: callID, output: output))
            return
        }
        if item["role"] as? String == "system" {
            let text = OnDeviceProtocol.text(of: item)
            if !text.isEmpty { history.append(.system(text)) }
            return
        }
        guard let parts = item["content"] as? [[String: Any]] else { return }
        for part in parts {
            switch part["type"] as? String {
            case "input_audio":
                if let encoded = part["audio"] as? String, let data = Data(base64Encoded: encoded) {
                    pendingAudio.append(data)
                    pendingUtterance = true
                }
            case "input_image":
                if let url = part["image_url"] as? String { image = url }
            default:
                break
            }
        }
    }
}
