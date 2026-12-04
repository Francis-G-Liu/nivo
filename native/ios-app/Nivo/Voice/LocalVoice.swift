import Foundation

/// A voice server of the person's own (`bin/local-voice.mjs`), entered once like the Mac's voice bridge:
/// `ws://192.168.1.10:47840/voice/<secret>` (or the `wss://`, `http://` or `https://` form of it).
///
/// The server answers two things over HTTP under that address: a session token, with the model name and
/// the tools the phone answers itself, and a health check for the settings page. The conversation itself
/// is a WebSocket at `<address>/ws`.
struct LocalVoice: Equatable {
    /// http(s)://<host>:<port>/voice/<secret>, with no trailing slash.
    let base: URL

    init?(_ text: String) {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), ["ws", "wss", "http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { return nil }
        var parts = components.path.split(separator: "/").map(String.init)
        // The address the server prints has no /ws; one copied from a URL bar may carry it.
        if parts.last == "ws" { parts.removeLast() }
        guard parts.count == 2, parts[0] == "voice", parts[1].count >= 16 else { return nil }
        components.scheme = scheme == "wss" || scheme == "https" ? "https" : "http"
        components.path = "/" + parts.joined(separator: "/")
        components.query = nil
        components.fragment = nil
        guard let base = components.url else { return nil }
        self.base = base
    }

    var display: String { "\(base.host() ?? "")\(base.port.map { ":\($0)" } ?? "")" }

    /// The conversation's WebSocket for one session token.
    func websocket(token: String) -> URL? {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.scheme = base.scheme == "https" ? "wss" : "ws"
        components?.path = base.path() + "/ws"
        components?.queryItems = [URLQueryItem(name: "session", value: token)]
        return components?.url
    }

    static var saved: LocalVoice? {
        get { UserDefaults.standard.string(forKey: "voice.localServer").flatMap(LocalVoice.init) }
        set { UserDefaults.standard.set(newValue?.base.absoluteString, forKey: "voice.localServer") }
    }

    /// The text-to-speech voice the person asked the server for; empty uses the server's own choice.
    static var name: String {
        get { UserDefaults.standard.string(forKey: "voice.localVoice") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "voice.localVoice") }
    }

    struct Health: Decodable {
        let ok: Bool
        let model: String
        let mock: Bool?
    }

    /// A session token for one conversation: the same shape the voice bridge hands out.
    func token(voice: String?) async throws -> VoiceBridge.Token {
        var items = [URLQueryItem(name: "language", value: AppLocalization.language)]
        if let voice, !voice.isEmpty { items.append(URLQueryItem(name: "voice", value: voice)) }
        let url = base.appending(path: "token").appending(queryItems: items)
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse else { throw VoiceError.localOffline }
            guard http.statusCode == 200 else {
                let reason = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                throw VoiceError.local(http.statusCode, reason)
            }
            return try JSONDecoder().decode(VoiceBridge.Token.self, from: data)
        } catch let error as VoiceError {
            throw error
        } catch {
            throw VoiceError.localOffline
        }
    }

    /// The server's own answer about what it will run: the model and whether it is the mock.
    func health() async throws -> Health {
        do {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "health"))
            guard let http = response as? HTTPURLResponse else { throw VoiceError.localOffline }
            guard http.statusCode == 200 else {
                let reason = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                throw VoiceError.local(http.statusCode, reason)
            }
            guard let health = try? JSONDecoder().decode(Health.self, from: data) else { throw VoiceError.local(http.statusCode, nil) }
            return health
        } catch let error as VoiceError {
            throw error
        } catch {
            throw VoiceError.localOffline
        }
    }
}
