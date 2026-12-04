#if DEBUG
import Foundation
import NivoCore

/// Black-box UI test data. Installed only for the explicit -nivoUITestMemorySource
/// launch argument; never used by release builds or normal app launches.
@MainActor
enum MemorySourceUITestFixture {
    static let sourceID = "nivo-uitest-memory-source"
    static let activeID = "nivo-uitest-active-chat"
    static let marker = "Synthetic saved source transcript"
    static let draft = "Synthetic unsent composer draft"
    static let normalSearchMarker = "Synthetic ordinary search needle"
    static let greetingSearchMarker = "Synthetic greeting search needle"
    static let unrelatedGreeting = "Synthetic unrelated approval greeting"
    private static var wantsLiveTask: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-nivoUITestMemorySource") && args.contains("-nivoUITestLiveTask")
    }

    static func beginActualLiveTaskIfRequested(_ chat: ChatModel) {
        guard wantsLiveTask else { return }
        // This follows the real send path; no synthetic running=true flag.
        // The model request is held by the URLProtocol below.
        chat.send("Synthetic owner task held while reading Memory Source")
    }

    static func installIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        let searchFixture = args.contains("-nivoUITestConversationSearch")
        guard args.contains("-nivoUITestMemorySource") || searchFixture else { return }
        let defaults = UserDefaults.standard
        defaults.set(searchFixture ? "details" : "memoryRecent", forKey: "nivoScreen")
        defaults.set(draft, forKey: "nivoDraft")
        defaults.set(FirstRun.Record.done.rawValue, forKey: FirstRun.key)
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)

        // Only the narrow UI scenario needs a genuinely running ChatModel.
        // The intercepted stream leaves its HTTP request open so the saved
        // source must enter a preview instead of replacing the active chat.
        if wantsLiveTask {
            let provider = CustomProviders.upsert(CustomProvider(
                endpoints: [CustomEndpoint(url: "https://model-server.test/v1", api: .chatCompletions)],
                model: "memory-source-live-fixture"
            ))
            ModelKeys.selectedProvider = .custom
            ModelKeys.selectedModel = CustomProviders.choiceID(provider.id, provider.model)
            URLProtocol.registerClass(MemorySourceLiveModelProtocol.self)
        }

        let folder = SessionStore.defaultFolder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let now = Date()
            let active = SavedSession(
                id: activeID, kind: .nivo, title: "Active synthetic chat",
                started: now.addingTimeInterval(-1800), updated: now,
                live: false, outcome: .done,
                entries: [ChatEntry(.you("Active synthetic chat", delivered: true))], calls: []
            )
            let source = SavedSession(
                id: sourceID, kind: .nivo, title: "Saved synthetic conversation",
                started: now.addingTimeInterval(-7200), updated: now.addingTimeInterval(-3600),
                live: false, outcome: .done,
                entries: [ChatEntry(.you(marker, delivered: true))], calls: []
            )
            // Search acceptance fixture: an opening greeting and a separate ordinary
            // match, followed by enough content to make an exact-message jump observable.
            let searchEntries: [ChatEntry] = [
                ChatEntry(.nivo(greetingSearchMarker)),
                ChatEntry(.nivo(unrelatedGreeting)),
                ChatEntry(.you(normalSearchMarker, delivered: true))
            ] + (0..<35).map { ChatEntry(.you("Synthetic later message \($0)", delivered: true)) }
            let searchable = SavedSession(
                id: "nivo-uitest-search-target", kind: .nivo,
                title: "Synthetic search destination",
                started: now.addingTimeInterval(-10000), updated: now.addingTimeInterval(-5000),
                live: false, outcome: .done, entries: searchEntries, calls: []
            )
            let encoder = JSONEncoder()
            for session in (searchFixture ? [active, source, searchable] : [active, source]) {
                try encoder.encode(session).write(
                    to: folder.appendingPathComponent(session.id + ".json"),
                    options: .atomic
                )
            }
            _ = RoutineStore.shared.remember(
                "Synthetic source memory", by: RoutineStore.owner,
                heard: NoteOrigin(session: sourceID, app: nil)
            )
        } catch {
            assertionFailure("Memory source UI fixture failed to seed: \(error)")
        }
    }
}

final class MemorySourceLiveModelProtocol: URLProtocol {
    private var heartbeat: DispatchSourceTimer?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "model-server.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "text/event-stream", "Cache-Control": "no-cache"]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // Keep the actual streaming HTTP request alive throughout a slower
        // XCUITest navigation. A header-only response could time out before
        // the owner returns to the composer and create a false failure.
        // SSE comments do not terminate the provider stream or complete a turn.
        let ticker = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "nivo-uitest-live-model-heartbeat"))
        ticker.schedule(deadline: .now() + .milliseconds(100), repeating: .seconds(1))
        ticker.setEventHandler { [weak self] in
            guard let self else { return }
            self.client?.urlProtocol(self, didLoad: Data(": fixture keepalive\n\n".utf8))
        }
        heartbeat = ticker
        ticker.resume()
        // Neither [DONE] nor didFinishLoading is sent: the ChatModel request
        // stays genuinely in flight, not just marked running by test state.
    }

    override func stopLoading() {
        heartbeat?.cancel()
        heartbeat = nil
    }
}

#endif
