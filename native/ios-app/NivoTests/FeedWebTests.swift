import XCTest
@testable import Nivo

/// The feed's web edges that need no network: where it searches by language, which result links it
/// opens, how redirectors are unpacked, what counts as a wall instead of an article, and how failures
/// are named.
final class FeedWebTests: XCTestCase {
    // MARK: Searching by language

    func testSearchAddressesFollowTheAppsLanguage() throws {
        // Simplified Chinese tries Bing's mainland host and then the world host, so a mobile network
        // that drops one of them still gets a search; DuckDuckGo is the last turn.
        try checkSearch(query: "agents", language: "zh-Hans", bingHosts: ["cn.bing.com", "www.bing.com"],
                        setlang: "zh-hans", cc: "cn", region: "cn-zh")
        try checkSearch(query: "agents", language: "zh-Hant", bingHosts: ["www.bing.com"],
                        setlang: "zh-hant", cc: "tw", region: "tw-zh")
        try checkSearch(query: "agents", language: "en", bingHosts: ["www.bing.com"],
                        setlang: "en", cc: nil, region: "us-en")
    }

    private func checkSearch(query: String, language: String, bingHosts: [String],
                             setlang: String, cc: String?, region: String,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let urls = FeedSearchURL.urls(query: query, language: language)
        XCTAssertEqual(urls.count, bingHosts.count + 1, file: file, line: line)

        for (index, host) in bingHosts.enumerated() {
            let bing = try XCTUnwrap(URLComponents(url: urls[index], resolvingAgainstBaseURL: false), file: file, line: line)
            XCTAssertEqual(bing.host, host, file: file, line: line)
            XCTAssertEqual(bing.path, "/search", file: file, line: line)
            let bingItems = Dictionary(uniqueKeysWithValues: (bing.queryItems ?? []).map { ($0.name, $0.value) })
            XCTAssertEqual(bingItems["q"], query, file: file, line: line)
            XCTAssertEqual(bingItems["setlang"], setlang, file: file, line: line)
            XCTAssertEqual(bingItems["cc"] ?? nil, cc, file: file, line: line)
        }

        let duck = try XCTUnwrap(URLComponents(url: urls[urls.count - 1], resolvingAgainstBaseURL: false), file: file, line: line)
        XCTAssertEqual(duck.host, "html.duckduckgo.com", file: file, line: line)
        XCTAssertEqual(duck.path, "/html/", file: file, line: line)
        let duckItems = Dictionary(uniqueKeysWithValues: (duck.queryItems ?? []).map { ($0.name, $0.value) })
        XCTAssertEqual(duckItems["q"], query, file: file, line: line)
        XCTAssertEqual(duckItems["kl"], region, file: file, line: line)
    }

    // MARK: Redirectors

    func testBingRedirectsAreUnpacked() {
        let address = "https://example.com/x?q=1"
        let encoded = Data(address.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(FeedSearchFilter.unwrapRedirect("https://www.bing.com/ck/a?u=a1\(encoded)&ntb=1"), address)
        XCTAssertEqual(FeedSearchFilter.unwrapRedirect("https://www.bing.com/ck/a?u=\(encoded)"), address)
        XCTAssertNil(FeedSearchFilter.unwrapRedirect("https://www.bing.com/ck/a?u=a1not-a-real-payload"))
    }

    func testDuckDuckGoRedirectsAreUnpacked() {
        XCTAssertEqual(
            FeedSearchFilter.unwrapRedirect("https://duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fy%3Fv%3D2"),
            "https://example.com/y?v=2"
        )
    }

    func testPlainAddressesPassThroughAndSchemalessOnesDoNot() {
        XCTAssertEqual(FeedSearchFilter.unwrapRedirect("https://example.com/z"), "https://example.com/z")
        let schemaless = FeedSearchFilter.unwrapRedirect("example.com/z") ?? ""
        XCTAssertNil(FeedURL.normalized(schemaless), "a schemaless result was treated as a page to read")
    }

    // MARK: Which results are worth reading

    private func hit(_ url: String, title: String = "A field guide", snippet: String = "") -> FeedSearchHit {
        FeedSearchHit(title: title, url: url, snippet: snippet, topicID: nil)
    }

    private func profile(name: String = "Agents", keywords: [String] = ["automation"]) -> InterestProfile {
        InterestProfile(updatedAt: Date(timeIntervalSince1970: 1_800_000_000), language: "en", brief: "",
                        briefEdited: false, signalsDigest: "d",
                        topics: [InterestTopic(id: "t-agents", name: name, keywords: keywords, weight: 0.9,
                                               feedback: 0, evidenceCount: 1, origin: .model,
                                               ownerEdited: false, dampenedAt: nil)],
                        suppressed: [])
    }

    func testFeedsAndStoresAndSignInWallsAreLeftOut() {
        let hits = [
            hit("https://www.youtube.com/watch?v=1"),
            hit("https://www.reddit.com/r/swift/comments/1"),
            hit("https://www.google.com/search?q=agents"),
            hit("https://apps.apple.com/app/id1"),
            hit("https://example.com/article"),
        ]
        let chosen = FeedSearchFilter.choose(hits, profile: profile(), hidden: [])
        XCTAssertEqual(chosen.map(\.url), ["https://example.com/article"])
    }

    func testOnlyHTTPSPagesWithAPathAreRead() {
        let hits = [
            hit("http://example.com/a"),
            hit("https://example.com/"),
            hit("https://example.com"),
            hit("https://example.com/login?next=/a"),
            hit("https://example.com/paper.pdf"),
            hit("https://example.com/article"),
        ]
        let chosen = FeedSearchFilter.choose(hits, profile: profile(), hidden: [])
        XCTAssertEqual(chosen.map(\.url), ["https://example.com/article"])
    }

    func testHiddenAndRepeatedResultsAreLeftOut() {
        let hits = [
            hit("https://example.com/hidden"),
            hit("https://example.com/a?utm_source=news"),
            hit("https://example.com/a"),
        ]
        let chosen = FeedSearchFilter.choose(hits, profile: profile(), hidden: ["https://example.com/hidden"])
        XCTAssertEqual(chosen.map(\.url), ["https://example.com/a"])
    }

    func testOneSiteContributesAtMostTwoResults() {
        let hits = [
            hit("https://example.com/a"),
            hit("https://example.com/b"),
            hit("https://example.com/c"),
            hit("https://other.com/d"),
        ]
        let chosen = FeedSearchFilter.choose(hits, profile: profile(), hidden: [])
        XCTAssertEqual(chosen.count, 3)
        XCTAssertEqual(chosen.filter { FeedURL.host($0.url) == "example.com" }.count, 2)
    }

    func testResultsThatNameTheOwnersInterestsComeFirst() {
        let hits = [
            hit("https://example.com/a", title: "A quiet garden"),
            hit("https://example.com/b", title: "Agents and automation in 2026", snippet: "What changed"),
        ]
        let chosen = FeedSearchFilter.choose(hits, profile: profile(), hidden: [], limit: 1)
        XCTAssertEqual(chosen.map(\.url), ["https://example.com/b"])
    }

    func testTheLimitIsRespected() {
        let hits = (0..<6).map { hit("https://site\($0).com/a") }
        XCTAssertEqual(FeedSearchFilter.choose(hits, profile: profile(), hidden: [], limit: 2).count, 2)
    }

    // MARK: Walls

    func testWallsAreRecognized() {
        XCTAssertTrue(FeedHumanCheck.looksLikeHumanCheck(title: "Just a moment...", text: ""))
        XCTAssertTrue(FeedHumanCheck.looksLikeHumanCheck(title: "Security check",
                                                          text: "Please verify you are human to continue"))
        XCTAssertTrue(FeedHumanCheck.looksLikeHumanCheck(title: "访问验证", text: ""))
        XCTAssertTrue(FeedHumanCheck.looksLikeHumanCheck(title: "Attention Required",
                                                          text: "Please complete the CAPTCHA"))
        XCTAssertFalse(FeedHumanCheck.looksLikeHumanCheck(title: "A small agent, a big weekend",
                                                           text: "The week in tools, notes and links."))
    }

    // MARK: Deadlines

    /// Each page's deadline belongs to that page. Once the page finishes, its deadline is cancelled,
    /// so it can never stop the next page the feed loads in the same browser. Before the fix every
    /// load left a 20-second `stopLoading` behind it, which killed later navigations and ended builds
    /// silently as if the owner had stopped them.
    func testAFinishedPagesDeadlineNeverStopsTheNextLoad() async throws {
        let stops = StopRecorder()

        let first = FeedLoadWaiter()
        first.armDeadline(after: 0.05) { stops.record() }
        let done = FeedWeb.LoadResult(url: URL(string: "https://example.com/a"), status: 200)
        XCTAssertTrue(first.finish(.success(done)))

        let second = FeedLoadWaiter()
        second.armDeadline(after: 0.4) { stops.record() }

        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(stops.count, 1, "a finished page's deadline stopped a later load")
        XCTAssertFalse(second.finish(.failure(FeedWebError.timeout)), "the deadline already ended the load")
    }

    // MARK: Failures

    func testFailuresKeepTheirNames() {
        XCTAssertEqual(FeedWebError.map(FeedWebError.timeout), .timeout)
        XCTAssertEqual(FeedWebError.map(CancellationError()), .cancelled)
        XCTAssertEqual(FeedWebError.map(URLError(.cancelled)), .cancelled)
        XCTAssertEqual(FeedWebError.map(URLError(.timedOut)), .timeout)
        XCTAssertEqual(FeedWebError.map(NSError(domain: "SomeDomain", code: 1)), .navigation)
    }

    // MARK: Addresses

    func testAddressesAreNormalizedForPermanentIdentity() {
        XCTAssertEqual(FeedURL.normalized("HTTPS://Example.com/path/?utm_source=x&b=2&a=1#frag"),
                       "https://example.com/path?a=1&b=2")
        XCTAssertEqual(FeedURL.normalized("https://example.com:443/x"), "https://example.com/x")
        XCTAssertEqual(FeedURL.normalized("https://example.com"), "https://example.com/")
        XCTAssertNil(FeedURL.normalized("http://example.com/a"))
        XCTAssertNil(FeedURL.normalized("ftp://example.com/a"))
        XCTAssertNil(FeedURL.normalized("not a url"))
    }

    func testOnlyPublicHTTPSAddressesAreLoadable() {
        XCTAssertTrue("https://example.com/a".feedLoadable)
        XCTAssertFalse("http://example.com/a".feedLoadable)
        XCTAssertFalse("https://".feedLoadable)
        XCTAssertFalse("not a url".feedLoadable)
    }
}

/// Counts deadline stops across the main actor and the test.
private final class StopRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }

    func record() { lock.withLock { value += 1 } }
}
