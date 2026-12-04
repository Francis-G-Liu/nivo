import AVFoundation
import Foundation

/// The microphone and speaker for a conversation with a voice server of the person's own.
///
/// Capture: the input node with voice processing on (echo cancellation, so Nivo does not hear itself),
/// resampled by AVAudioConverter to 24 kHz mono PCM16 and handed over in 20 ms pieces. Playback: an
/// AVAudioPlayerNode fed the same format; stopping it drops what is still queued (a barge-in).
final class LocalAudioIO: @unchecked Sendable {
    /// 20 ms of 24 kHz mono PCM16: the frame the server expects, and the one it sends.
    static let frameBytes = 960

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!
    private let playQueue = DispatchQueue(label: "nivo.localvoice.play")
    private let state = NSLock()
    private var running = false
    private var tapped = false
    private var observers: [NSObjectProtocol] = []

    /// Audio thread only.
    private var converter: AVAudioConverter?
    private var pending = Data()

    /// 20 ms of 24 kHz mono PCM16, from the microphone.
    var onAudio: ((Data) -> Void)?

    var isRunning: Bool { state.withLock { running } }

    /// Starts the microphone and the speaker. Asks for the microphone once; a refusal is `VoiceError.microphone`.
    func start() async throws {
        guard !isRunning else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw VoiceError.microphone }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
        } catch {
            throw VoiceError.localAudio(error.localizedDescription)
        }
        let input = engine.inputNode
        // Echo cancellation: without it Nivo's own answer comes back through the microphone.
        try? input.setVoiceProcessingEnabled(true)
        let inputFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else {
            throw VoiceError.localAudio("the microphone's format cannot be converted")
        }
        self.converter = converter
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.convert(buffer)
        }
        tapped = true
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        do { try engine.start() } catch {
            throw VoiceError.localAudio(error.localizedDescription)
        }
        player.play()
        state.withLock { running = true }
        observe()
    }

    /// Resamples one microphone buffer and cuts it into frames. Called on the audio thread.
    private func convert(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard capacity > 0, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if fed {
                // A converter can be asked again for the tail of one buffer; there is none this time.
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0, let channel = output.int16ChannelData?[0] else { return }
        emit(Data(bytes: channel, count: Int(output.frameLength) * 2))
    }

    /// Audio thread only: 960-byte frames on to the connection.
    private func emit(_ data: Data) {
        pending.append(data)
        while pending.count >= Self.frameBytes {
            let frame = pending.prefix(Self.frameBytes)
            pending.removeFirst(Self.frameBytes)
            onAudio?(Data(frame))
        }
    }

    /// Schedules one frame of the answer. Extra frames queue behind the ones already playing.
    func play(_ pcm: Data) {
        guard isRunning, pcm.count >= 2 else { return }
        playQueue.async { [weak self] in
            guard let self else { return }
            guard self.isRunning,
                  let buffer = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: AVAudioFrameCount(pcm.count / 2)) else { return }
            buffer.frameLength = AVAudioFrameCount(pcm.count / 2)
            pcm.withUnsafeBytes { raw in
                if let base = raw.baseAddress, let channel = buffer.int16ChannelData?[0] { memcpy(channel, base, pcm.count & ~1) }
            }
            self.player.scheduleBuffer(buffer)
            if !self.player.isPlaying { self.player.play() }
        }
    }

    /// Drops what is queued: the person spoke over the answer, or stopped it.
    func stopPlaying() {
        playQueue.async { [player] in player.stop() }
    }

    /// 0 mutes the answer (silent test runs); 1 is normal.
    func setVolume(_ value: Double) {
        let level = Float(max(0, min(1, value)))
        playQueue.async { [player] in player.volume = level }
    }

    func close() {
        let wasRunning = state.withLock { () -> Bool in
            let was = running
            running = false
            return was
        }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        playQueue.sync { [player] in player.stop() }
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        if wasRunning { engine.stop() }
        // The voice bridge's WebRTC path hands the session back the same way, so Nivo's keep-alive can
        // take it again (its .playback session cannot record).
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        pending = Data()
    }

    // MARK: Interruptions

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                // A call, a recording app: the microphone goes to it. The conversation stays open; the
                // person can talk again when it comes back.
                self.playQueue.async { [player = self.player] in player.stop() }
                if self.isRunning { self.engine.pause() }
            case .ended:
                let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
                if self.isRunning, options.contains(.shouldResume) {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    try? self.engine.start()
                    self.playQueue.async { [player = self.player] in player.play() }
                }
            @unknown default:
                break
            }
        })
    }
}
