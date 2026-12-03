import Foundation

/// A small energy voice-activity detector: enough to start and stop a turn from 24 kHz mono PCM16.
/// It keeps 300 ms before speech begins, waits for 450 ms of quiet to end a turn, and ignores blips
/// shorter than 90 ms. Ported from `src/local-voice/vad.mjs`.
struct EnergyVad {
    struct Config {
        var threshold: Double = 700
        var silenceMs = 450
        var prefixMs = 300
        var minSpeechMs = 90
        var maxTurnMs = 60_000
    }

    enum Event {
        case start
        case stop(pcm: Data, ms: Int)
    }

    let config: Config
    private let frameMs = OnDeviceProtocol.frameMs
    private let frameBytes = OnDeviceProtocol.frameBytes

    private var carry = Data()
    private var ring: [Data] = []
    private var capture: [Data] = []
    private var speaking = false
    private var voiced = 0
    private var quiet = 0
    private var prefixFrames = 1
    private var minFrames = 1
    private var silenceFrames = 1
    private var maxFrames = 1

    init(_ config: Config = Config()) {
        self.config = config
        reset()
    }

    mutating func reset() {
        carry = Data()
        ring = []
        capture = []
        speaking = false
        voiced = 0
        quiet = 0
        prefixFrames = max(1, OnDeviceProtocol.rounded(Double(config.prefixMs) / Double(frameMs)))
        minFrames = max(1, OnDeviceProtocol.rounded(Double(config.minSpeechMs) / Double(frameMs)))
        silenceFrames = max(1, OnDeviceProtocol.rounded(Double(config.silenceMs) / Double(frameMs)))
        maxFrames = max(1, OnDeviceProtocol.rounded(Double(config.maxTurnMs) / Double(frameMs)))
    }

    /// Feeds bytes; returns `.start` once, then `.stop` with the turn's PCM when it ends.
    mutating func push(_ buffer: Data) -> [Event] {
        var events: [Event] = []
        carry.append(buffer)
        while carry.count >= frameBytes {
            let frame = carry.prefix(frameBytes)
            carry.removeFirst(frameBytes)
            let isVoiced = EnergyVad.rms(frame) >= config.threshold

            if !speaking {
                ring.append(frame)
                if ring.count > prefixFrames { ring.removeFirst() }
                if isVoiced {
                    voiced += 1
                    if voiced >= minFrames {
                        speaking = true
                        quiet = 0
                        capture = ring
                        ring = []
                        events.append(.start)
                    }
                } else {
                    voiced = 0
                }
                continue
            }

            capture.append(frame)
            if isVoiced {
                quiet = 0
            } else {
                quiet += 1
                if quiet >= silenceFrames {
                    events.append(stop())
                    break
                }
            }
            if capture.count >= maxFrames {
                events.append(stop())
                break
            }
        }
        return events
    }

    private mutating func stop() -> Event {
        let pcm = capture.reduce(into: Data()) { $0.append($1) }
        let ms = capture.count * frameMs
        let rest = carry
        reset()
        carry = rest
        return .stop(pcm: pcm, ms: ms)
    }

    /// The signal's loudness in the same units the threshold is given in.
    static func rms(_ frame: Data) -> Double {
        let samples = frame.count / 2
        guard samples > 0 else { return 0 }
        var sum = 0.0
        for i in 0..<samples {
            let value = Double(OnDeviceProtocol.int16(frame, at: i * 2))
            sum += value * value
        }
        return (sum / Double(samples)).squareRoot()
    }
}
