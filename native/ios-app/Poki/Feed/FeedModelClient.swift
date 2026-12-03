import Foundation
import PiSwiftAI
import PokiCore

/// The one call shape the feed needs from a model, so a test can answer without a provider.
@MainActor
protocol FeedModelCompleting: AnyObject {
    var canRun: Bool { get }
    func complete(_ prompt: String, instructions: String, timeout: TimeInterval) async throws -> String
    func cancel()
}

/// The feed's three model calls — interests, stories, one repair — on the chat's own provider and
/// model, with no tools and one turn each. Nothing is sent without a usable key, and a call can be
/// stopped from the feed at any point.
@MainActor
final class FeedModelClient: FeedModelCompleting {
    enum Failure: Error, Equatable {
        case noModel
        case cancelled
        case timedOut
        case failed(String)

        /// The sentence shown in the feed; the raw provider text never reaches the screen.
        var isRetryable: Bool {
            switch self {
            case .cancelled: false
            default: true
            }
        }
    }

    private var loop: PiLoop?
    private var isStopped = false

    static var hasModel: Bool { ModelKeys.hasUsableKey }

    var canRun: Bool { ModelKeys.hasUsableKey }

    func cancel() {
        isStopped = true
        loop?.stop()
    }

    /// Runs one prompt to its first complete answer.
    func complete(_ prompt: String, instructions: String, timeout: TimeInterval) async throws -> String {
        isStopped = false
        guard ModelKeys.hasUsableKey else { throw Failure.noModel }
        let provider = ModelKeys.selectedProvider
        guard let model = provider.piModel(ModelKeys.selectedModel) else { throw Failure.noModel }
        let loop = PiLoop(provider: provider, model: model, sessionID: "poki-feed", tools: []) { _ in
            .init(text: "No tools.", jpeg: nil, isError: true)
        }
        self.loop = loop
        defer { if self.loop === loop { self.loop = nil } }

        let reply = FeedReply()
        let outcome = await withTaskGroup(of: FeedRace.self) { group -> FeedRace in
            group.addTask { @MainActor in
                let outcome = await loop.run(prompt, instructions: instructions, maxTurns: 1) { text in
                    reply.add(text)
                }
                return .finished(outcome)
            }
            group.addTask { @MainActor in
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(5, timeout) * 1_000_000_000))
                } catch {
                    return .cancelled
                }
                loop.stop()
                return .timedOut
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }

        if isStopped { throw Failure.cancelled }
        switch outcome {
        case .timedOut:
            throw Failure.timedOut
        case .cancelled:
            throw Failure.cancelled
        case .finished(let result):
            switch result {
            case .done:
                let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw Failure.failed("The model returned an empty answer.") }
                return text
            case .stopped:
                throw Failure.cancelled
            case .failed(let message):
                throw Failure.failed(message)
            case .waitingForReply, .authorizationDeclined, .overTurns, .stuck:
                throw Failure.failed("The model did not finish the answer.")
            }
        }
    }

    private enum FeedRace: Sendable {
        case finished(PiLoop.Outcome)
        case timedOut
        case cancelled
    }
}

@MainActor
private final class FeedReply {
    private(set) var text = ""

    func add(_ block: String) {
        let clean = block.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        text += text.isEmpty ? clean : "\n\n" + clean
    }
}
