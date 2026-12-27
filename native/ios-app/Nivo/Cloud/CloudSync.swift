import Foundation
import Observation
import PiSwiftAgent
import PiSwiftAI
import SwiftUI

// MARK: - Models

struct CloudFeedItem: Codable, Sendable {
    var id: String
    var url: String
    var canonical_url: String?
    var title: String
    var headline: String
    var lead: String
    var summary: String
    var site_name: String
    var source_kind: String?
    var source_type: String?
    var connector_id: String?
    var published_at: String?
    var hero_url: String?
    var topics: [String]?
    var body: [CloudFeedBlock]?
    var emoji: String?
    var created_at: String?

    func toFeedStory(now: Date = Date()) -> FeedStory? {
        let normalized = FeedURL.normalized(url) ?? url
        let kind = source_kind.flatMap(FeedSourceKind.init(rawValue:)) ?? FeedSourceKind.detect(title)
        let iso = ISO8601DateFormatter()
        let pub = published_at.flatMap { iso.date(from: $0) }
        let created = created_at.flatMap { iso.date(from: $0) } ?? now
        let src = FeedSource(
            url: normalized,
            siteName: site_name,
            title: title,
            kind: kind,
            publishedAt: pub,
            updatedAt: nil,
            extraPills: source_type == "connector" ? [AppLocalization.text("Connector")] : [],
            iconFile: nil
        )
        let imgs: [FeedImage] = hero_url.flatMap { remote in
            let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.hasPrefix("https://")
                ? [FeedImage(id: "hero", remoteURL: trimmed, localFile: nil, alt: nil, isHero: true)]
                : nil
        } ?? []
        let blocks: [FeedBlock] = (body ?? []).enumerated().map { idx, b in
            FeedBlock(id: b.id ?? "b\(idx + 1)", kind: .paragraph, text: b.text, imageID: nil)
        }
        let topicRefs = (topics ?? []).map { FeedTopicRef(id: "t-" + $0.lowercased(), name: $0) }
        return FeedStory(
            id: id,
            emoji: emoji ?? (source_type == "connector" ? "🔌" : "📰"),
            symbol: nil,
            headline: headline,
            leadSourceName: site_name,
            leadText: lead,
            summary: summary,
            source: src,
            images: imgs,
            body: blocks.isEmpty ? [FeedBlock(id: "b1", kind: .paragraph, text: summary, imageID: nil)] : blocks,
            topics: topicRefs,
            generatedAt: created,
            liked: false,
            read: false
        )
    }
}

struct CloudFeedBlock: Codable, Sendable {
    var id: String?
    var kind: String?
    var text: String
}

struct CloudFeedPullResponse: Codable, Sendable {
    var batch_id: String
    var items: [CloudFeedItem]
    var queued_remaining: Int
    var high_water: Int?
}

struct CloudHealthResponse: Codable, Sendable {
    struct FeedState: Codable, Sendable {
        var running: Bool?
        var queued: Int?
        var high_water: Int?
        var daily_generated: Int?
        var max_daily: Int?
    }
    var ok: Bool
    var service: String?
    var feed: FeedState?
}

struct CloudProactiveMessage: Codable, Identifiable, Sendable {
    struct ContextPayload: Codable, Sendable {
        var connector_id: String?
        var connector_name: String?
        var event_kind: String?
        var summary: String?
    }
    var id: String
    var target_role: String?
    var scheduled_task_id: String?
    var title: String
    var text: String
    var context: ContextPayload?
    var created_at: String?
}

struct CloudMessagesPullResponse: Codable, Sendable {
    var messages: [CloudProactiveMessage]
}

struct CloudStyleProfile: Codable, Sendable, Equatable {
    var tone: String?
    var reading_preference: String?
    var vocabulary_notes: [String]?
    var formatting_rules: [String]?
    var summary: String?
    var updated_at: String?
    var sample_count: Int?

    var hasContent: Bool {
        !(summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(tone ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(reading_preference ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(vocabulary_notes ?? []).isEmpty
            || !(formatting_rules ?? []).isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case tone, reading_preference, vocabulary_notes, formatting_rules, summary, updated_at, sample_count
    }

    init(tone: String? = nil,
         reading_preference: String? = nil,
         vocabulary_notes: [String]? = nil,
         formatting_rules: [String]? = nil,
         summary: String? = nil,
         updated_at: String? = nil,
         sample_count: Int? = nil) {
        self.tone = tone
        self.reading_preference = reading_preference
        self.vocabulary_notes = vocabulary_notes
        self.formatting_rules = formatting_rules
        self.summary = summary
        self.updated_at = updated_at
        self.sample_count = sample_count
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tone = try? c.decodeIfPresent(String.self, forKey: .tone)
        reading_preference = try? c.decodeIfPresent(String.self, forKey: .reading_preference)
        summary = try? c.decodeIfPresent(String.self, forKey: .summary)
        sample_count = try? c.decodeIfPresent(Int.self, forKey: .sample_count)
        if let list = try? c.decodeIfPresent([String].self, forKey: .vocabulary_notes) {
            vocabulary_notes = list
        } else if let single = try? c.decodeIfPresent(String.self, forKey: .vocabulary_notes), !single.isEmpty {
            vocabulary_notes = [single]
        }
        if let list = try? c.decodeIfPresent([String].self, forKey: .formatting_rules) {
            formatting_rules = list
        } else if let single = try? c.decodeIfPresent(String.self, forKey: .formatting_rules), !single.isEmpty {
            formatting_rules = [single]
        }
        if let str = try? c.decodeIfPresent(String.self, forKey: .updated_at) {
            updated_at = str
        } else if let ms = try? c.decodeIfPresent(Double.self, forKey: .updated_at), ms > 0 {
            let seconds = ms > 10_000_000_000 ? ms / 1000 : ms
            updated_at = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: seconds))
        }
    }
}

struct CloudRemoteTool: Codable, Identifiable, Sendable {
    var name: String
    var title: String?
    var description: String?
    var annotations: Annotations?
    var id: String { name }

    struct Annotations: Codable, Sendable {
        var title: String?
        var readOnlyHint: Bool?
    }
}

struct CloudRemoteConnector: Codable, Identifiable, Sendable {
    var id: String
    var name: String
    var url: String
    var sign_type: String
    var enabled: Bool
    var automatic: Bool
    var status: String
    var last_error: String?
    var tools: [CloudRemoteTool]?
}

struct CloudRemoteConnectorsResponse: Codable, Sendable {
    var connectors: [CloudRemoteConnector]
}

struct CloudProxyCallResponse: Codable, Sendable {
    var status: String
    var approval_id: String?
    var expires_at: Double?
    var summary: String?
    var error: String?
    var result: AnyCodableValue?
}

/// Lossless JSON wrapper for proxied MCP tool responses.
enum AnyCodableValue: Codable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: AnyCodableValue]), array([AnyCodableValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([AnyCodableValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: AnyCodableValue].self) { self = .object(o) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    var jsonString: String {
        guard let data = try? JSONEncoder().encode(self), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

// MARK: - Persistent Config Store

@MainActor
@Observable
final class CloudServerStore {
    static let shared = CloudServerStore()
    static let enabledKey = "cloud.server.enabled"
    static let urlKey = "cloud.server.url"
    static let tokenKeychainAccount = "cloud.server.apiToken"
    static let lastOpenPullKey = "cloud.server.lastOpenPullAt"
    static let syncStyleKey = "cloud.server.syncStyleSignals"
    static let lastStyleUploadKey = "cloud.server.lastStyleUploadAt"
    static let refreshGraceSeconds: TimeInterval = 10 * 60
    static let styleUploadThrottleSeconds: TimeInterval = 30 * 60

    var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey) }
    }
    var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.urlKey) }
    }
    var apiToken: String {
        didSet {
            let trimmed = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                Keychain.delete(Self.tokenKeychainAccount)
            } else if let data = trimmed.data(using: .utf8) {
                try? Keychain.write(data, account: Self.tokenKeychainAccount)
            }
        }
    }
    var lastOpenPullAt: Date? {
        didSet {
            if let lastOpenPullAt {
                UserDefaults.standard.set(lastOpenPullAt.timeIntervalSince1970, forKey: Self.lastOpenPullKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.lastOpenPullKey)
            }
        }
    }
    var syncStyleSignals: Bool {
        didSet { UserDefaults.standard.set(syncStyleSignals, forKey: Self.syncStyleKey) }
    }
    var lastStyleUploadAt: Date? {
        didSet {
            if let lastStyleUploadAt {
                UserDefaults.standard.set(lastStyleUploadAt.timeIntervalSince1970, forKey: Self.lastStyleUploadKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.lastStyleUploadKey)
            }
        }
    }

    var remoteConnectors: [CloudRemoteConnector] = []
    var styleProfile: CloudStyleProfile?
    var lastHealth: CloudHealthResponse?
    var lastError: String?

    private init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        serverURL = UserDefaults.standard.string(forKey: Self.urlKey) ?? ""
        if let data = try? Keychain.read(Self.tokenKeychainAccount),
           let token = String(data: data, encoding: .utf8) {
            apiToken = token
        } else {
            apiToken = ""
        }
        let ts = UserDefaults.standard.double(forKey: Self.lastOpenPullKey)
        lastOpenPullAt = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        syncStyleSignals = UserDefaults.standard.object(forKey: Self.syncStyleKey) as? Bool ?? true
        let styleTS = UserDefaults.standard.double(forKey: Self.lastStyleUploadKey)
        lastStyleUploadAt = styleTS > 0 ? Date(timeIntervalSince1970: styleTS) : nil
    }

    var normalizedBaseURL: URL? {
        var raw = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        while raw.hasSuffix("/") { raw.removeLast() }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    var isConfigured: Bool {
        enabled && normalizedBaseURL != nil && !apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func shouldPullFreshOpenBatch(now: Date = Date()) -> Bool {
        guard let last = lastOpenPullAt else { return true }
        return now.timeIntervalSince(last) >= Self.refreshGraceSeconds
    }
}

// MARK: - HTTP & SSE Client

enum CloudSyncError: Error, LocalizedError {
    case notConfigured
    case badStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return AppLocalization.text("Cloud server is not configured.")
        case .badStatus(let code, let msg): return "HTTP \(code): \(msg)"
        }
    }
}

struct CloudSyncClient: Sendable {
    var baseURL: URL
    var token: String
    var session: URLSession = .shared

    private func request(_ path: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 20) -> URLRequest {
        var url = baseURL
        let clean = path.hasPrefix("/") ? String(path.dropFirst()) : path
        if let queryIdx = clean.firstIndex(of: "?") {
            let route = String(clean[..<queryIdx])
            let query = String(clean[clean.index(after: queryIdx)...])
            url = url.appendingPathComponent(route)
            if var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                comps.percentEncodedQuery = query
                if let composed = comps.url { url = composed }
            }
        } else {
            url = url.appendingPathComponent(clean)
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    private func send<T: Decodable>(_ req: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CloudSyncError.badStatus(0, "Invalid response")
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
            throw CloudSyncError.badStatus(http.statusCode, String(msg))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func health() async throws -> CloudHealthResponse {
        try await send(request("/health", timeout: 10), as: CloudHealthResponse.self)
    }

    func pullFeed(limit: Int = 25, reason: String = "open", language: String = AppLocalization.language) async throws -> CloudFeedPullResponse {
        let body = try JSONSerialization.data(withJSONObject: [
            "limit": limit,
            "reason": reason,
            "language": language,
        ])
        return try await send(request("/feed/pull", method: "POST", body: body), as: CloudFeedPullResponse.self)
    }

    func ackFeed(itemIDs: [String]) async throws {
        guard !itemIDs.isEmpty else { return }
        let body = try JSONSerialization.data(withJSONObject: ["item_ids": itemIDs])
        _ = try await send(request("/feed/ack", method: "POST", body: body), as: AckResponse.self)
    }

    func sendFeedback(topicID: String?, kind: String, url: String?) async throws {
        var payload: [String: Any] = ["kind": kind]
        if let topicID, !topicID.isEmpty { payload["topic_id"] = topicID }
        if let url, !url.isEmpty { payload["url"] = url }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = request("/feed/feedback", method: "POST", body: body)
        let (_, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw CloudSyncError.badStatus(http.statusCode, "Feedback failed")
        }
    }

    func uploadStyleSignals(_ signals: [[String: Any]]) async throws {
        guard !signals.isEmpty else { return }
        let body = try JSONSerialization.data(withJSONObject: ["signals": signals])
        let req = request("/style/signals", method: "POST", body: body)
        let (_, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw CloudSyncError.badStatus(http.statusCode, "Style signals upload failed")
        }
    }

    func fetchStyleProfile() async throws -> CloudStyleProfile? {
        let req = request("/style/profile", timeout: 15)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CloudSyncError.badStatus(0, "Invalid response")
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 404 { return nil }
            let msg = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
            throw CloudSyncError.badStatus(http.statusCode, String(msg))
        }
        if let wrapped = try? JSONDecoder().decode(StyleProfileEnvelope.self, from: data),
           let profile = wrapped.profile {
            return profile
        }
        return try JSONDecoder().decode(CloudStyleProfile.self, from: data)
    }

    func clearStyleProfile() async throws {
        let req = request("/style/profile", method: "DELETE")
        let (_, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw CloudSyncError.badStatus(http.statusCode, "Clear style profile failed")
        }
    }

    func uploadSensesEvents(_ events: [[String: Any]]) async throws {
        guard !events.isEmpty else { return }
        let body = try JSONSerialization.data(withJSONObject: ["events": events])
        let req = request("/senses/events", method: "POST", body: body)
        let (_, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw CloudSyncError.badStatus(http.statusCode, "Senses upload failed")
        }
    }

    func clearSensesLearning() async throws {
        let req = request("/interests/senses", method: "DELETE")
        let (_, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw CloudSyncError.badStatus(http.statusCode, "Clear senses failed")
        }
    }

    func listRemoteConnectors() async throws -> [CloudRemoteConnector] {
        try await send(request("/connectors/proxy/tools"), as: CloudRemoteConnectorsResponse.self).connectors
    }

    func proxyCall(connectorID: String, toolName: String, arguments: [String: Any]) async throws -> CloudProxyCallResponse {
        let body = try JSONSerialization.data(withJSONObject: [
            "connector_id": connectorID,
            "tool_name": toolName,
            "arguments": arguments,
        ])
        return try await send(request("/connectors/proxy/call", method: "POST", body: body, timeout: 30), as: CloudProxyCallResponse.self)
    }

    func proxyApprove(approvalID: String) async throws -> CloudProxyCallResponse {
        let body = try JSONSerialization.data(withJSONObject: ["approval_id": approvalID])
        return try await send(request("/connectors/proxy/approve", method: "POST", body: body, timeout: 30), as: CloudProxyCallResponse.self)
    }

    func pullMessages() async throws -> [CloudProactiveMessage] {
        try await send(request("/messages/pull?limit=50"), as: CloudMessagesPullResponse.self).messages
    }

    func ackMessages(ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let body = try JSONSerialization.data(withJSONObject: ["message_ids": ids])
        _ = try await send(request("/messages/ack", method: "POST", body: body), as: AckResponse.self)
    }

    private struct AckResponse: Codable { var acked: Int? }
    private struct StyleProfileEnvelope: Codable { var profile: CloudStyleProfile? }
}

// MARK: - Coordinator (Rule B Main Chat Queue + SSE + Senses Sync)

@MainActor
@Observable
final class CloudSyncCoordinator {
    static let shared = CloudSyncCoordinator()

    private(set) var pendingMainMessages: [CloudProactiveMessage] = []
    private var sseTask: Task<Void, Never>?
    private var deliveredMessageIDs = Set<String>()

    func currentClient() -> CloudSyncClient? {
        let store = CloudServerStore.shared
        guard store.isConfigured, let url = store.normalizedBaseURL else { return nil }
        return CloudSyncClient(baseURL: url, token: store.apiToken.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func onAppBecameActive(chat: ChatModel, sessionStore: SessionStore) {
        guard let client = currentClient() else {
            stopSSE()
            return
        }
        startSSE(client: client, chat: chat, sessionStore: sessionStore)
        Task {
            await pullAndRouteMessages(client: client, chat: chat, sessionStore: sessionStore)
            if let connectors = try? await client.listRemoteConnectors() {
                CloudServerStore.shared.remoteConnectors = connectors
            }
            if CloudServerStore.shared.shouldPullFreshOpenBatch() {
                await FeedEngine.shared.pullCloudBatch(reason: "open")
            }
            if CloudServerStore.shared.syncStyleSignals {
                await uploadStyleSignalsIfNeeded(sessionStore: sessionStore, force: false)
            }
        }
    }

    func stopSSE() {
        sseTask?.cancel()
        sseTask = nil
    }

    private func startSSE(client: CloudSyncClient, chat: ChatModel, sessionStore: SessionStore) {
        guard sseTask == nil else { return }
        sseTask = Task { [weak self] in
            var req = URLRequest(url: client.baseURL.appendingPathComponent("messages/stream"))
            req.timeoutInterval = 3600
            req.setValue("Bearer \(client.token)", forHTTPHeaderField: "Authorization")
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            while !Task.isCancelled {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        try? await Task.sleep(for: .seconds(15))
                        continue
                    }
                    var eventName = ""
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line.hasPrefix("event:") {
                            eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:"), eventName == "message" {
                            let jsonText = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            if let data = jsonText.data(using: .utf8),
                               let msg = try? JSONDecoder().decode(CloudProactiveMessage.self, from: data) {
                                await self?.route(msg, client: client, chat: chat, sessionStore: sessionStore)
                            }
                            eventName = ""
                        }
                    }
                } catch {
                    if Task.isCancelled { break }
                    try? await Task.sleep(for: .seconds(10))
                }
            }
            self?.sseTask = nil
        }
    }

    func pullAndRouteMessages(client: CloudSyncClient? = nil, chat: ChatModel, sessionStore: SessionStore) async {
        guard let activeClient = client ?? currentClient() else { return }
        do {
            let messages = try await activeClient.pullMessages()
            for msg in messages {
                await route(msg, client: activeClient, chat: chat, sessionStore: sessionStore)
            }
        } catch {
            CloudServerStore.shared.lastError = error.localizedDescription
        }
    }

    /// Rule B routing:
    /// - Messages bound to a `scheduled_task_id` go directly to that task's thread.
    /// - All other messages belong in Main Chat; if Main Chat is busy running a task, buffer until idle.
    private func route(_ msg: CloudProactiveMessage, client: CloudSyncClient, chat: ChatModel, sessionStore: SessionStore) async {
        guard !deliveredMessageIDs.contains(msg.id) else {
            try? await client.ackMessages(ids: [msg.id])
            return
        }
        let ctx = ProactiveContext(
            messageID: msg.id,
            connectorID: msg.context?.connector_id,
            connectorName: msg.context?.connector_name,
            eventKind: msg.context?.event_kind,
            summary: msg.context?.summary,
            title: msg.title,
            relatedTaskID: msg.scheduled_task_id
        )
        if let taskID = msg.scheduled_task_id, !taskID.isEmpty, sessionStore.session(taskID) != nil {
            if chat.sessionID == taskID && !chat.running {
                chat.appendProactive(text: msg.text, context: ctx)
            } else {
                sessionStore.appendProactive(to: taskID, text: msg.text, context: ctx)
            }
            deliveredMessageIDs.insert(msg.id)
            try? await client.ackMessages(ids: [msg.id])
            return
        }
        if chat.sessionID == SessionStore.mainID && chat.running {
            if !pendingMainMessages.contains(where: { $0.id == msg.id }) {
                pendingMainMessages.append(msg)
            }
            return
        }
        deliverToMain(msg, context: ctx, chat: chat, sessionStore: sessionStore)
        deliveredMessageIDs.insert(msg.id)
        try? await client.ackMessages(ids: [msg.id])
    }

    func drainPendingMainIfIdle(chat: ChatModel, sessionStore: SessionStore) {
        guard !chat.running, !pendingMainMessages.isEmpty else { return }
        let queued = pendingMainMessages
        pendingMainMessages.removeAll()
        let client = currentClient()
        var ackIDs: [String] = []
        for msg in queued {
            guard !deliveredMessageIDs.contains(msg.id) else { continue }
            let ctx = ProactiveContext(
                messageID: msg.id,
                connectorID: msg.context?.connector_id,
                connectorName: msg.context?.connector_name,
                eventKind: msg.context?.event_kind,
                summary: msg.context?.summary,
                title: msg.title,
                relatedTaskID: msg.scheduled_task_id
            )
            deliverToMain(msg, context: ctx, chat: chat, sessionStore: sessionStore)
            deliveredMessageIDs.insert(msg.id)
            ackIDs.append(msg.id)
        }
        if let client, !ackIDs.isEmpty {
            Task { try? await client.ackMessages(ids: ackIDs) }
        }
    }

    private func deliverToMain(_ msg: CloudProactiveMessage, context: ProactiveContext, chat: ChatModel, sessionStore: SessionStore) {
        let header = msg.context?.connector_name.map { "[\($0)] \(msg.title)\n" } ?? (msg.title.isEmpty ? "" : "\(msg.title)\n")
        let fullText = header + msg.text
        _ = sessionStore.mainSession()
        if chat.sessionID == SessionStore.mainID {
            chat.appendProactive(text: fullText, context: context)
        } else {
            sessionStore.appendProactive(to: SessionStore.mainID, text: fullText, context: context)
        }
    }

    /// Uploads only sanitized abstract topics (never raw screenshots or OCR text).
    func uploadSensesTopics(_ topics: [SensesTopic]) async {
        guard SensesUse.shared.learning, let client = currentClient(), !topics.isEmpty else { return }
        let payload: [[String: Any]] = topics.compactMap { topic in
            guard !HomeShortcuts.isPrivate(topic.text) else { return nil }
            return [
                "summary": topic.text,
                "app_category": "senses",
                "weight": 1.0,
                "occurred_at": ISO8601DateFormatter().string(from: topic.learnedAt),
            ]
        }
        try? await client.uploadSensesEvents(payload)
    }

    func clearSensesOnServer() async {
        guard let client = currentClient() else { return }
        try? await client.clearSensesLearning()
    }

    func sendFeedback(story: FeedStory, kind: String) {
        guard CloudServerStore.shared.isConfigured, !FeedStore.shared.isSample, let client = currentClient() else { return }
        let normalizedURL = FeedURL.normalized(story.source.url) ?? story.source.url
        let topicID = story.topics.first?.id
        Task {
            try? await client.sendFeedback(topicID: topicID, kind: kind, url: normalizedURL)
        }
    }

    private static let styleSecretMarkers = [
        #"(?i)(sk-[a-z0-9]{10,}|ghp_[a-z0-9]{10,}|gho_[a-z0-9]{10,}|xox[baprs]-[a-z0-9\-]{10,}|bearer\s+[a-z0-9._\-]{12,}|api[_\s-]?key|secret[_\s-]?key|access[_\s-]?token|private[_\s-]?key)"#,
        #"(?i)(密码|口令|密钥|私钥|令牌|password|passcode|otp|2fa|verification\s+code|验证码|校验码)"#,
    ]

    private static func isSafeForStyleUpload(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        guard !HomeShortcuts.isPrivate(trimmed) else { return false }
        return !styleSecretMarkers.contains { trimmed.range(of: $0, options: .regularExpression) != nil }
    }

    /// Collects sanitized owner prompts (never assistant text, tool outputs, or secrets) and
    /// abstract Senses topics to learn the owner's Chinese reading/writing style on the server.
    func uploadStyleSignalsIfNeeded(sessionStore: SessionStore = .shared, force: Bool = false) async {
        let store = CloudServerStore.shared
        guard store.isConfigured, store.syncStyleSignals, let client = currentClient() else { return }
        let now = Date()
        if !force, let last = store.lastStyleUploadAt,
           now.timeIntervalSince(last) < CloudServerStore.styleUploadThrottleSeconds {
            return
        }

        let iso = ISO8601DateFormatter()
        var signals: [[String: Any]] = []

        let eligibleSessions = sessionStore.sessions
            .filter { $0.kind == .nivo && $0.archived == nil }
            .sorted { $0.updated > $1.updated }
        var chatCount = 0
        outer: for session in eligibleSessions {
            for entry in session.entries.reversed() {
                guard case .you(let text, _) = entry.kind else { continue }
                let cleaned = text
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.isSafeForStyleUpload(cleaned) else { continue }
                signals.append([
                    "source": "chat",
                    "text": String(cleaned.prefix(240)),
                    "occurred_at": iso.string(from: entry.at),
                ])
                chatCount += 1
                if chatCount >= 30 { break outer }
            }
        }

        if SensesUse.shared.learning {
            let sensesTopics = SensesMemories.shared.topics
                .sorted { $0.learnedAt > $1.learnedAt }
                .prefix(12)
            for topic in sensesTopics {
                let cleaned = topic.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.isSafeForStyleUpload(cleaned) else { continue }
                signals.append([
                    "source": "senses",
                    "text": String(cleaned.prefix(240)),
                    "occurred_at": iso.string(from: topic.learnedAt),
                ])
            }
        }

        guard !signals.isEmpty else { return }
        do {
            try await client.uploadStyleSignals(signals)
            store.lastStyleUploadAt = now
            if let profile = try? await client.fetchStyleProfile() {
                store.styleProfile = profile
            }
        } catch {
            store.lastError = error.localizedDescription
        }
    }

    func clearStyleProfileOnServer() async throws {
        guard let client = currentClient() else { throw CloudSyncError.notConfigured }
        try await client.clearStyleProfile()
        CloudServerStore.shared.styleProfile = nil
        CloudServerStore.shared.lastStyleUploadAt = nil
    }
}

// MARK: - Remote Connector Tools Adapter

extension ConnectorTools {
    /// Proxied tools hosted on the user's Windows Docker server (zero dual-device OAuth collision).
    static func remoteTools(clear: @escaping Clearance) -> [AgentTool] {
        guard CloudServerStore.shared.isConfigured else { return [] }
        var out: [AgentTool] = []
        var taken = Set<String>()
        for connector in CloudServerStore.shared.remoteConnectors where connector.enabled && connector.automatic {
            let slug = connector.name.lowercased().filter { $0.isASCII && $0.isLetter || $0.isNumber }
            let prefix = "srv_" + (slug.isEmpty ? "mcp" : String(slug.prefix(12)))
            for tool in connector.tools ?? [] {
                let name = uniqueName(prefix: prefix, tool: tool.name, taken: &taken)
                let readOnly = tool.annotations?.readOnlyHint == true
                let label = tool.annotations?.title ?? tool.title ?? tool.name
                let connectorID = connector.id
                let connectorName = connector.name
                let toolName = tool.name
                out.append(AgentTool(
                    label: label,
                    name: name,
                    description: "[\(connectorName) · Cloud Server] \(tool.description ?? label)",
                    parameters: ["type": AnyCodable("object"), "properties": AnyCodable([String: Any]())]
                ) { _, params, _, _ in
                    guard let client = await MainActor.run(body: { CloudSyncCoordinator.shared.currentClient() }) else {
                        return AgentToolResult(content: [.text(TextContent(text: "Cloud server unavailable."))], isError: true)
                    }
                    let rawArgs = params.mapValues { $0.value }
                    do {
                        let first = try await client.proxyCall(connectorID: connectorID, toolName: toolName, arguments: rawArgs)
                        if first.status == "approval_required", let approvalID = first.approval_id {
                            let summary = first.summary ?? AppLocalization.text(LocalizedStringResource("Use \(label) in \(connectorName)"))
                            let allowed = await clear(connectorName, summary, true)
                            if !allowed {
                                return AgentToolResult(content: [.text(TextContent(text: "The owner did not approve this \(connectorName) step."))], isError: true)
                            }
                            let approved = try await client.proxyApprove(approvalID: approvalID)
                            if approved.status != "ok" {
                                return AgentToolResult(content: [.text(TextContent(text: approved.error ?? "Approval rejected."))], isError: true)
                            }
                            let text = approved.result?.jsonString ?? "Done."
                            return AgentToolResult(content: [.text(TextContent(text: String(text.prefix(64 * 1024))))], isError: false)
                        }
                        if first.status == "ok" && readOnly {
                            let text = first.result?.jsonString ?? "Done."
                            return AgentToolResult(content: [.text(TextContent(text: String(text.prefix(64 * 1024))))], isError: false)
                        }
                        return AgentToolResult(content: [.text(TextContent(text: first.result?.jsonString ?? first.error ?? "Done."))], isError: first.status != "ok")
                    } catch {
                        return AgentToolResult(content: [.text(TextContent(text: "\(connectorName) proxy failed: \(error.localizedDescription)"))], isError: true)
                    }
                })
            }
        }
        return out
    }
}

// MARK: - Settings UI

struct CloudServerSettingsView: View {
    @State private var store = CloudServerStore.shared
    @State private var checking = false
    @State private var statusMessage: String?

    var body: some View {
        List {
            Section {
                Toggle("Use Cloud Feed & Connectors", isOn: $store.enabled)
                    .accessibilityIdentifier("cloud.enabled")
                TextField("http://192.168.1.50:8787", text: $store.serverURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("cloud.url")
                SecureField("Bearer API Token", text: $store.apiToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("cloud.token")
            } header: {
                Text("Windows Docker Server").settingsHeader()
            } footer: {
                Text("Same Wi-Fi supports HTTP via local networking. Outside your home network, use Tailscale or Cloudflare Tunnel HTTPS. Token is stored in Keychain.")
                    .settingsFooter()
            }

            Section {
                Toggle("Sync Conversation Style for Feed", isOn: $store.syncStyleSignals)
                    .accessibilityIdentifier("cloud.syncStyle")
                if let profile = store.styleProfile, profile.hasContent {
                    VStack(alignment: .leading, spacing: 6) {
                        if let summary = profile.summary, !summary.isEmpty {
                            Text(verbatim: summary)
                                .font(.subheadline)
                                .foregroundStyle(Color(.label))
                        }
                        if let tone = profile.tone, !tone.isEmpty {
                            styleRow(label: "Tone", value: tone)
                        }
                        if let pref = profile.reading_preference, !pref.isEmpty {
                            styleRow(label: "Reading Preference", value: pref)
                        }
                        if let notes = profile.vocabulary_notes, !notes.isEmpty {
                            styleRow(label: "Vocabulary", value: notes.joined(separator: "、"))
                        }
                        if let rules = profile.formatting_rules, !rules.isEmpty {
                            styleRow(label: "Formatting", value: rules.joined(separator: "、"))
                        }
                        if let count = profile.sample_count {
                            Text(verbatim: AppLocalization.text(LocalizedStringResource("Based on \(count) samples")))
                                .font(.caption2)
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                    }
                    .padding(.vertical, 2)
                } else {
                    Text("No learned style profile yet.")
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                }
            } header: {
                Text("Style Profile").settingsHeader()
            } footer: {
                Text("Uploads up to 30 recent non-private prompts and Senses topics to tailor your feed's Chinese style. Assistant replies, tool outputs, and secrets are never sent.")
                    .settingsFooter()
            }

            Section {
                Button {
                    Task { await testConnection() }
                } label: {
                    HStack {
                        Text("Test Connection")
                        Spacer()
                        if checking { ProgressView() }
                    }
                }
                .disabled(store.normalizedBaseURL == nil || checking)

                Button("Pull Next 25 Stories") {
                    Task {
                        await FeedEngine.shared.pullCloudBatch(reason: "open")
                        if let err = store.lastError {
                            statusMessage = err
                        } else {
                            statusMessage = AppLocalization.text("Pulled latest feed batch.")
                        }
                    }
                }
                .disabled(!store.isConfigured)

                Button("Clear Senses Learning on Server", role: .destructive) {
                    Task {
                        await CloudSyncCoordinator.shared.clearSensesOnServer()
                        statusMessage = AppLocalization.text("Cleared Senses topics on server.")
                    }
                }
                .disabled(!store.isConfigured)

                Button("Clear Learned Style on Server", role: .destructive) {
                    Task {
                        do {
                            try await CloudSyncCoordinator.shared.clearStyleProfileOnServer()
                            statusMessage = AppLocalization.text("Cleared learned style on server.")
                        } catch {
                            store.lastError = error.localizedDescription
                            statusMessage = error.localizedDescription
                        }
                    }
                }
                .disabled(!store.isConfigured)
            } header: {
                Text("Actions").settingsHeader()
            } footer: {
                if let msg = statusMessage ?? store.lastError {
                    Text(verbatim: msg).settingsFooter()
                } else if let feed = store.lastHealth?.feed {
                    let queued = feed.queued ?? 0
                    let high = feed.high_water ?? 500
                    Text(verbatim: AppLocalization.text(LocalizedStringResource("Feed pool: \(queued)/\(high)")))
                        .settingsFooter()
                }
            }

            if !store.remoteConnectors.isEmpty {
                Section {
                    ForEach(store.remoteConnectors) { conn in
                        HStack {
                            Image(systemName: conn.status == "auth_expired" ? "exclamationmark.triangle.fill" : "puzzlepiece.extension")
                                .foregroundStyle(conn.status == "auth_expired" ? Tint.amber : Tint.brandLinkText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: conn.name).font(.body)
                                Text(verbatim: AppLocalization.text(LocalizedStringResource("\(conn.status) · \(conn.tools?.count ?? 0) tools")))
                                    .font(.caption)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                        }
                    }
                } header: {
                    Text("Server Connectors").settingsHeader()
                }
            }
        }
        .navigationTitle(AppLocalization.text("Cloud Server"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshStyleProfile()
        }
    }

    private func styleRow(label: LocalizedStringResource, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: AppLocalization.text(label))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))
            Text(verbatim: value)
                .font(.caption)
                .foregroundStyle(Color(.label))
        }
    }

    private func refreshStyleProfile() async {
        guard let client = CloudSyncCoordinator.shared.currentClient() else { return }
        do {
            store.styleProfile = try await client.fetchStyleProfile()
        } catch {
            // Leave any previously cached readout intact when unreachable.
        }
    }

    private func testConnection() async {
        checking = true
        defer { checking = false }
        guard let url = store.normalizedBaseURL else {
            statusMessage = AppLocalization.text("Invalid server URL.")
            return
        }
        let client = CloudSyncClient(baseURL: url, token: store.apiToken.trimmingCharacters(in: .whitespacesAndNewlines))
        do {
            let health = try await client.health()
            store.lastHealth = health
            store.lastError = nil
            let queued = health.feed?.queued ?? 0
            let high = health.feed?.high_water ?? 500
            if let conns = try? await client.listRemoteConnectors() {
                store.remoteConnectors = conns
            }
            do {
                store.styleProfile = try await client.fetchStyleProfile()
            } catch {
                // Optional endpoint on older servers; keep existing readout if any.
            }
            statusMessage = AppLocalization.text(LocalizedStringResource("Connected · Feed pool \(queued)/\(high)"))
        } catch {
            store.lastError = error.localizedDescription
            statusMessage = error.localizedDescription
        }
    }
}
