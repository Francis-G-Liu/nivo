import Foundation
import PiSwiftAI
import NivoCore

/// The call shapes the feed needs from a model, so a test can answer without a provider: one prompt to
/// one answer, and — when the feed's own reading could not gather enough sources — the same call with
/// tools the model may use itself before it writes.
@MainActor
protocol FeedModelCompleting: AnyObject {
    var canRun: Bool { get }
    func complete(_ prompt: String, instructions: String, timeout: TimeInterval) async throws -> String
    func complete(_ prompt: String, instructions: String, timeout: TimeInterval, maxTurns: Int,
                  tools: [ToolSpec],
                  perform: @escaping @MainActor (ToolCall) async -> NivoCore.ToolAnswer) async throws -> String
    func cancel()
}

extension FeedModelCompleting {
    /// A model double without tools answers the plain call: the tool-enabled shape is the same request
    /// with the option of using them, never a different one.
    func complete(_ prompt: String, instructions: String, timeout: TimeInterval, maxTurns: Int,
                  tools: [ToolSpec],
                  perform: @escaping @MainActor (ToolCall) async -> NivoCore.ToolAnswer) async throws -> String {
        try await complete(prompt, instructions: instructions, timeout: timeout)
    }
}

/// The feed's model calls — interests, stories, one repair, and the gathering call that may use the
/// feed's search and page-reading tools — on the chat's own provider and model. Nothing is sent
/// without a usable key, and a call can be stopped from the feed at any point.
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
        try await complete(prompt, instructions: instructions, timeout: timeout, maxTurns: 1, tools: []) { _ in
            NivoCore.ToolAnswer(text: "No tools.", jpeg: nil, isError: true)
        }
    }

    /// Runs one prompt, letting the model call the tools it was given before it answers. The turn and
    /// time budgets are the caller's: a feed gathers a few pages and writes, it does not run a task.
    func complete(_ prompt: String, instructions: String, timeout: TimeInterval, maxTurns: Int,
                  tools: [ToolSpec],
                  perform: @escaping @MainActor (ToolCall) async -> NivoCore.ToolAnswer) async throws -> String {
        isStopped = false
        guard ModelKeys.hasUsableKey else { throw Failure.noModel }
        let provider = ModelKeys.selectedProvider
        guard let model = provider.piModel(ModelKeys.selectedModel) else { throw Failure.noModel }
        let loop = PiLoop(provider: provider, model: model, sessionID: "nivo-feed", tools: tools,
                          perform: perform)
        self.loop = loop
        defer { if self.loop === loop { self.loop = nil } }

        let reply = FeedReply()
        let outcome = await withTaskGroup(of: FeedRace.self) { group -> FeedRace in
            group.addTask { @MainActor in
                let outcome = await loop.run(prompt, instructions: instructions,
                                             maxTurns: max(1, maxTurns)) { text in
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
