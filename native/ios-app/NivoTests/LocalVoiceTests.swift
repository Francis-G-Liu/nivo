import XCTest
@testable import Nivo

/// The local voice server's token and health, served to URLSession.shared without a server.
final class LocalVoiceStub: URLProtocol {
    static let address = "ws://local-voice.test/voice/0123456789abcdef"
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "local-voice.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = request.url?.path().hasSuffix("/health") == true
            ? #"{"ok":true,"model":"mock-realtime","mock":true}"#
            : #"{"value":"local-session","model":"mock-realtime","local_tools":["get_ios_version","look","open_app","do"]}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// A local voice server in trouble: it answers with a status and a reason.
final class LocalVoiceFailureStub: URLProtocol {
    static let address = "ws://local-voice-bad.test/voice/0123456789abcdef"
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "local-voice-bad.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"error":"no model configured"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// The local voice server's address, engine choice and WebSocket: the parts that need no network.
final class LocalVoiceTests: XCTestCase {
    private var savedEngine: String?
    private var savedServer: String?
    private var savedName: String?

    override func setUp() {
        savedEngine = UserDefaults.standard.string(forKey: VoiceEngine.key)
        savedServer = UserDefaults.standard.string(forKey: "voice.localServer")
        savedName = UserDefaults.standard.string(forKey: "voice.localVoice")
    }

    override func tearDown() {
        UserDefaults.standard.set(savedEngine, forKey: VoiceEngine.key)
        UserDefaults.standard.set(savedServer, forKey: "voice.localServer")
        UserDefaults.standard.set(savedName, forKey: "voice.localVoice")
    }

    func testTakesTheAddressTheServerPrintsAndTheFormsAPersonMayPaste() {
        XCTAssertEqual(LocalVoice("ws://192.168.1.10:47840/voice/0123456789abcdef")?.base.absoluteString,
                       "http://192.168.1.10:47840/voice/0123456789abcdef")
        XCTAssertEqual(LocalVoice("wss://nivo.example.com/voice/0123456789abcdef")?.base.absoluteString,
                       "https://nivo.example.com/voice/0123456789abcdef")
        XCTAssertEqual(LocalVoice("http://192.168.1.10:47840/voice/0123456789abcdef/")?.base.host(), "192.168.1.10")
        // A URL copied from a browser may carry the WebSocket's own path.
        XCTAssertEqual(LocalVoice("ws://192.168.1.10:47840/voice/0123456789abcdef/ws")?.base.absoluteString,
                       "http://192.168.1.10:47840/voice/0123456789abcdef")
        XCTAssertEqual(LocalVoice("  ws://192.168.1.10:47840/voice/0123456789abcdef  ")?.display, "192.168.1.10:47840")
    }

    func testRefusesWhatIsNotALocalVoiceAddress() {
        XCTAssertNil(LocalVoice(""))
        XCTAssertNil(LocalVoice("https://example.com"))
        XCTAssertNil(LocalVoice("192.168.1.10:47840/voice/0123456789abcdef"))
        XCTAssertNil(LocalVoice("ws://192.168.1.10:47840/voice/short"))
        XCTAssertNil(LocalVoice("ws://192.168.1.10:47840/voice/0123456789abcdef/extra"))
        XCTAssertNil(LocalVoice("ws:///voice/0123456789abcdef"))
    }

    func testTheWebSocketCarriesTheSessionToken() {
        let local = LocalVoice("ws://192.168.1.10:47840/voice/0123456789abcdef")!
        let url = local.websocket(token: "session-token")
        XCTAssertEqual(url?.scheme, "ws")
        XCTAssertEqual(url?.path(), "/voice/0123456789abcdef/ws")
        XCTAssertEqual(URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems, [URLQueryItem(name: "session", value: "session-token")])
        XCTAssertEqual(LocalVoice("https://nivo.example.com/voice/0123456789abcdef")?.websocket(token: "t")?.scheme, "wss")
    }

    func testTheEngineIsOpenAIUntilThePersonChoosesOtherwise() {
        UserDefaults.standard.removeObject(forKey: VoiceEngine.key)
        XCTAssertEqual(VoiceEngine.saved, .openAI)
        VoiceEngine.saved = .local
        XCTAssertEqual(VoiceEngine.saved, .local)
        XCTAssertEqual(VoiceEngine(rawValue: "openai"), .openAI)
    }

    func testTheAddressAndVoiceNameAreKept() {
        LocalVoice.saved = LocalVoice("ws://192.168.1.10:47840/voice/0123456789abcdef")
        XCTAssertEqual(LocalVoice.saved?.base.port, 47840)
        LocalVoice.name = "test-voice"
        XCTAssertEqual(LocalVoice.name, "test-voice")
        LocalVoice.saved = nil
        XCTAssertNil(LocalVoice.saved)
    }

    /// The token is the shape VoiceModel already uses, so the local engine needs no new contract.
    func testTheServerHandsOutTheTokenVoiceModelRuns() async throws {
        URLProtocol.registerClass(LocalVoiceStub.self)
        defer { URLProtocol.unregisterClass(LocalVoiceStub.self) }
        let local = try XCTUnwrap(LocalVoice(LocalVoiceStub.address))
        let token = try await local.token(voice: "test-voice")
        XCTAssertEqual(token.value, "local-session")
        XCTAssertEqual(token.model, "mock-realtime")
        XCTAssertEqual(token.local_tools, ["get_ios_version", "look", "open_app", "do"])
        let health = try await local.health()
        XCTAssertTrue(health.ok)
        XCTAssertEqual(health.model, "mock-realtime")
        XCTAssertEqual(health.mock, true)
    }

    func testAServerThatAnswersWithAnErrorKeepsItsReason() async {
        URLProtocol.registerClass(LocalVoiceFailureStub.self)
        defer { URLProtocol.unregisterClass(LocalVoiceFailureStub.self) }
        let local = try! XCTUnwrap(LocalVoice(LocalVoiceFailureStub.address))
        do {
            _ = try await local.token(voice: nil)
            XCTFail("a 503 must not pass for a token")
        } catch VoiceError.local(let code, let reason) {
            XCTAssertEqual(code, 503)
            XCTAssertEqual(reason, "no model configured")
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}
