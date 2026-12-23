import Foundation
import WebKit

/// A search result, before Nivo decides whether it is worth reading.
struct FeedSearchHit: Hashable, Sendable {
    var title: String
    var url: String
    var snippet: String
    var topicID: String?

    func withTopic(_ id: String?) -> FeedSearchHit {
        var copy = self
        copy.topicID = id
        return copy
    }
}

/// The web work the feed does: search and page reading through the hidden browser.
@MainActor
protocol FeedWebReading: AnyObject {
    func search(_ query: String, language: String) async throws -> [FeedSearchHit]
    func fetch(_ url: String, topicID: String?) async throws -> FeedPageContent
    func cancel()
}

enum FeedWebError: Error, Equatable {
    case refusedURL
    case notHTTPS
    case httpStatus(Int)
    case timeout
    case emptyPage
    case humanCheck
    case noResults
    case navigation
    case cancelled
}

/// Reads the public web for the feed in a web view of its own: no cookies, no sign-ins, no panel,
/// and never the chat's browser. Pages are loaded one at a time; leaving the feed stops the work.
@MainActor
final class FeedWeb: NSObject, FeedWebReading {
    static let shared = FeedWeb()

    private var webView: WKWebView?
    private var waiter: FeedLoadWaiter?
    private(set) var isCancelled = false

    func host() -> WKWebView? {
        if webView == nil { webView = Self.makeWebView() }
        return webView
    }

    func cancel() {
        isCancelled = true
        waiter?.finish(.failure(CancellationError()))
        webView?.stopLoading()
    }

    private static func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        view.isInspectable = false
        view.isUserInteractionEnabled = false
        view.alpha = 0.01
        return view
    }

    // MARK: Searching

    func search(_ query: String, language: String) async throws -> [FeedSearchHit] {
        isCancelled = false
        var sawHumanCheck = false
        var lastError: FeedWebError?
        for url in FeedSearchURL.urls(query: query, language: language) {
            try Task.checkCancellation()
            do {
                _ = try await load(url)
                let raw: [FeedSearchPayload] = try await script(FeedScripts.searchJS)
                let hits = raw.compactMap { item -> FeedSearchHit? in
                    guard let normalized = FeedSearchFilter.unwrapRedirect(item.url),
                          FeedURL.normalized(normalized) != nil else { return nil }
                    return FeedSearchHit(title: FeedText.clean(item.title), url: normalized,
                                         snippet: FeedText.clean(item.snippet), topicID: nil)
                }
                if hits.count >= 3 { return hits }
            } catch FeedWebError.humanCheck {
                sawHumanCheck = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // One engine that failed — including a navigation WebKit dropped — leaves the next
                // one its turn; a stop the owner asked for is reported below.
                lastError = FeedWebError.map(error)
            }
        }
        if isCancelled { throw FeedWebError.cancelled }
        if sawHumanCheck { throw FeedWebError.humanCheck }
        if let lastError { throw lastError }
        throw FeedWebError.noResults
    }

    // MARK: Reading

    func fetch(_ url: String, topicID: String?) async throws -> FeedPageContent {
        guard let normalized = FeedURL.normalized(url), let target = URL(string: normalized) else {
            throw FeedWebError.refusedURL
        }
        let result = try await load(target)
        guard let finalURL = result.url else { throw FeedWebError.emptyPage }
        let final = FeedURL.normalized(finalURL.absoluteString) ?? normalized
        let raw: FeedPagePayload = try await script(FeedScripts.pageJS)

        let text = FeedText.clean(raw.text)
        guard text.count >= 300 else { throw FeedWebError.emptyPage }
        let siteName = FeedText.clean(raw.siteName).isEmpty
            ? FeedURL.siteName(final) : FeedText.clean(raw.siteName)
        let title = FeedText.clean(raw.title).isEmpty ? siteName : FeedText.clean(raw.title)
        let blocks = raw.blocks.map { block in
            (type: FeedText.clean(block.type), text: FeedText.clean(block.text))
        }.filter { !$0.text.isEmpty }
        let paragraphs = blocks.filter { $0.type != "heading" }.map(\.text)
        let images: [FeedPageImage] = raw.images.compactMap { image -> FeedPageImage? in
            guard let normalizedImage = FeedURL.normalized(image.url) else { return nil }
            let alt = image.alt.map(FeedText.clean).flatMap { $0.isEmpty ? nil : $0 }
            return FeedPageImage(url: normalizedImage, alt: alt,
                                 width: image.width ?? 0, height: image.height ?? 0, isLead: false)
        }
        let canonical = raw.canonical.flatMap { FeedURL.normalized($0) } ?? final
        return FeedPageContent(url: final, canonicalURL: canonical, title: title, siteName: siteName,
                               siteIconURL: raw.icon.flatMap { FeedURL.normalized($0) },
                               publishedAt: FeedDate.parse(raw.published),
                               updatedAt: FeedDate.parse(raw.updated),
                               paragraphs: paragraphs, images: images, text: text, topicID: topicID)
    }

    // MARK: Loading one page

    struct LoadResult {
        var url: URL?
        var status: Int
    }
    private func load(_ url: URL) async throws -> LoadResult {
        try Task.checkCancellation()
        guard url.scheme?.lowercased() == "https" else { throw FeedWebError.notHTTPS }
        if BrowserAddress.refusal(url) != nil { throw FeedWebError.refusedURL }
        guard let view = host() else { throw FeedWebError.navigation }

        let loadWaiter = FeedLoadWaiter()
        waiter = loadWaiter
        let result: LoadResult
        do {
            result = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    loadWaiter.begin(continuation)
                    // The deadline belongs to this page alone: a slow page stops its own navigation,
                    // and a page that finishes in time cancels its deadline, so an earlier page can
                    // never stop the next one the feed loads in the same browser.
                    loadWaiter.armDeadline(after: 20) { view.stopLoading() }
                    view.navigationDelegate = loadWaiter
                    view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                         timeoutInterval: 20))
                }
            } onCancel: {
                Task { @MainActor in
                    loadWaiter.finish(.failure(CancellationError()))
                    view.stopLoading()
                }
            }
        } catch {
            if waiter === loadWaiter { waiter = nil; view.navigationDelegate = nil }
            if isCancelled || Task.isCancelled { throw CancellationError() }
            // A navigation WebKit drops on its own (a redirect replaced, a page torn down) is a page
            // that failed to load, not the owner stopping the feed; only an owner stop stays quiet.
            let mapped = FeedWebError.map(error)
            throw mapped == .cancelled ? FeedWebError.navigation : mapped
        }
        if waiter === loadWaiter { waiter = nil; view.navigationDelegate = nil }
        if result.status >= 400 { throw FeedWebError.httpStatus(result.status) }
        try await Task.sleep(nanoseconds: 400_000_000)
        let head: FeedHeadPayload = try await script(FeedScripts.humanCheckJS)
        if FeedHumanCheck.looksLikeHumanCheck(title: head.title, text: head.text) {
            throw FeedWebError.humanCheck
        }
        return result
    }

    private func script<T: Decodable>(_ js: String) async throws -> T {
        guard let view = host() else { throw FeedWebError.navigation }
        let value: Any?
        do {
            value = try await withCheckedThrowingContinuation { continuation in
                view.evaluateJavaScript(js) { result, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: result) }
                }
            }
        } catch {
            throw FeedWebError.navigation
        }
        guard let string = value as? String, let data = string.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            throw FeedWebError.navigation
        }
        return decoded
    }

    // MARK: Wiring

    private struct FeedSearchPayload: Decodable {
        var title: String
        var url: String
        var snippet: String
    }

    private struct FeedPagePayload: Decodable {
        struct Block: Decodable { var type: String; var text: String }
        struct Image: Decodable {
            var url: String
            var alt: String?
            var width: Int?
            var height: Int?
        }

        var url: String
        var canonical: String?
        var title: String
        var siteName: String
        var icon: String?
        var published: String?
        var updated: String?
        var text: String
        var blocks: [Block]
        var images: [Image]
    }

    private struct FeedHeadPayload: Decodable {
        var title: String
        var text: String
    }
}

/// One load's delegate: finished exactly once, whichever comes first — the page, a failure, this
/// load's own deadline, or the feed being stopped. The deadline is cancelled with the wait, so a page
/// that finished in time can never stop a later page's navigation in the shared browser.
final class FeedLoadWaiter: NSObject, WKNavigationDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<FeedWeb.LoadResult, Error>?
    private var outcome: Result<FeedWeb.LoadResult, Error>?
    private var deadline: Task<Void, Never>?
    private var finished = false
    private var status = 200

    func begin(_ continuation: CheckedContinuation<FeedWeb.LoadResult, Error>) {
        var immediate: Result<FeedWeb.LoadResult, Error>?
        lock.withLock {
            if let outcome { immediate = outcome } else { self.continuation = continuation }
        }
        if let immediate { continuation.resume(with: immediate) }
    }

    /// Starts this load's deadline. When it passes before the page, the load ends as a timeout and
    /// `stop` stops this navigation. A load that already ended cancels the deadline instead, so the
    /// stop never reaches the next page.
    func armDeadline(after seconds: TimeInterval, stop: @escaping @MainActor @Sendable () -> Void) {
        let deadline = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }
            catch { return }
            if self.finish(.failure(FeedWebError.timeout)) { stop() }
        }
        let cancelNow = lock.withLock { () -> Bool in
            guard !finished else { return true }
            self.deadline = deadline
            return false
        }
        if cancelNow { deadline.cancel() }
    }

    /// Ends the wait once. Returns whether this call ended it, so a deadline can tell whether it is
    /// the load it was armed for before it stops the browser.
    @discardableResult
    func finish(_ result: Result<FeedWeb.LoadResult, Error>) -> Bool {
        var resumed: CheckedContinuation<FeedWeb.LoadResult, Error>?
        var deadline: Task<Void, Never>?
        let ended = lock.withLock { () -> Bool in
            guard !finished else { return false }
            finished = true
            outcome = result
            resumed = continuation
            continuation = nil
            deadline = self.deadline
            self.deadline = nil
            return true
        }
        deadline?.cancel()
        resumed?.resume(with: result)
        return ended
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let http = navigationResponse.response as? HTTPURLResponse { status = http.statusCode }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(FeedWeb.LoadResult(url: webView.url, status: status)))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }
}

extension FeedWeb.LoadResult: @unchecked Sendable {}

extension FeedWebError {
    static func map(_ error: Error) -> FeedWebError {
        if let feed = error as? FeedWebError { return feed }
        if error is CancellationError { return .cancelled }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return .cancelled }
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorTimedOut { return .timeout }
        return .navigation
    }
}

/// Where the hidden browser searches. Bing first, in the reader's region — for Simplified Chinese
/// the mainland host, then the world host, since one of the two is reachable from where the owner is
/// and mobile networks sometimes drop one of them. DuckDuckGo's plain HTML page is the last turn.
enum FeedSearchURL {
    static func urls(query: String, language: String) -> [URL] {
        var urls: [URL] = []
        let hosts: [(host: String, lang: String, country: String?)] = switch language {
        case "zh-Hans":
            [("cn.bing.com", "zh-hans", "cn"), ("www.bing.com", "zh-hans", "cn")]
        case "zh-Hant":
            [("www.bing.com", "zh-hant", "tw")]
        default:
            [("www.bing.com", "en", nil)]
        }
        for entry in hosts {
            var bing = URLComponents()
            bing.scheme = "https"
            bing.host = entry.host
            bing.path = "/search"
            var items: [URLQueryItem] = [.init(name: "q", value: query), .init(name: "setlang", value: entry.lang)]
            if let country = entry.country { items.append(.init(name: "cc", value: country)) }
            bing.queryItems = items
            if let url = bing.url { urls.append(url) }
        }

        var duck = URLComponents()
        duck.scheme = "https"
        duck.host = "html.duckduckgo.com"
        duck.path = "/html/"
        let region = language == "zh-Hans" ? "cn-zh" : language == "zh-Hant" ? "tw-zh" : "us-en"
        duck.queryItems = [.init(name: "q", value: query), .init(name: "kl", value: region)]
        if let url = duck.url { urls.append(url) }
        return urls
    }
}

/// Which search results are worth loading: public https article pages, no social feeds, no stores,
/// no sign-in walls, at most two per site, and the interests' own words first.
enum FeedSearchFilter {
    private static let excludedHosts: [String] = [
        "bing.com", "duckduckgo.com", "google.com", "youtube.com", "youtu.be", "x.com",
        "twitter.com", "facebook.com", "instagram.com", "tiktok.com", "pinterest.com",
        "linkedin.com", "reddit.com", "apps.apple.com", "play.google.com", "vimeo.com",
        "spotify.com", "netflix.com",
    ]
    private static let excludedExtensions = [".pdf", ".zip", ".dmg", ".mp3", ".mp4", ".m4a",
                                             ".jpg", ".jpeg", ".png", ".gif", ".webp", ".svg"]

    static func choose(_ hits: [FeedSearchHit], profile: InterestProfile, hidden: Set<String>,
                       limit: Int = 10, perHost: Int = 2) -> [FeedSearchHit] {
        let keywords = profile.topics
            .sorted { $0.effectiveWeight() > $1.effectiveWeight() }
            .prefix(4)
            .flatMap { topic in [topic.name] + topic.keywords }
            .map { $0.lowercased() }
            .filter { $0.count >= 2 }
        var chosen: [FeedSearchHit] = []
        var seen = Set<String>()
        var hostCounts: [String: Int] = [:]
        var ranked: [(hit: FeedSearchHit, score: Int, index: Int)] = []

        for (index, hit) in hits.enumerated() {
            guard let normalized = FeedURL.normalized(hit.url),
                  let url = URL(string: normalized),
                  url.scheme?.lowercased() == "https",
                  BrowserAddress.refusal(url) == nil,
                  let host = url.host?.lowercased() else { continue }
            let bareHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            guard !excludedHosts.contains(where: { bareHost == $0 || bareHost.hasSuffix("." + $0) }) else { continue }
            guard !hidden.contains(normalized) else { continue }
            let path = url.path.lowercased()
            guard path != "", path != "/" else { continue }
            guard !excludedExtensions.contains(where: { path.hasSuffix($0) }) else { continue }
            guard !path.contains("/login"), !path.contains("/signin") else { continue }
            guard seen.insert(normalized).inserted else { continue }

            let haystack = (hit.title + " " + hit.snippet).lowercased()
            var score = 0
            for keyword in keywords where haystack.contains(keyword) { score += 2 }
            if hit.topicID != nil { score += 1 }
            if path.split(separator: "/").count >= 2 { score += 1 }
            ranked.append((FeedSearchHit(title: hit.title, url: normalized, snippet: hit.snippet,
                                         topicID: hit.topicID), score, index))
        }

        for item in ranked.sorted(by: { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.index < b.index
        }) {
            guard chosen.count < limit else { break }
            guard let host = FeedURL.host(item.hit.url) else { continue }
            let bareHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            let count = hostCounts[bareHost, default: 0]
            guard count < perHost else { continue }
            hostCounts[bareHost] = count + 1
            chosen.append(item.hit)
        }
        return chosen
    }

    /// Bing and DuckDuckGo wrap result links in redirectors; the real address is unpacked first.
    static func unwrapRedirect(_ raw: String) -> String? {
        guard let url = URL(string: raw), let host = url.host?.lowercased(),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return raw }
        if host.hasSuffix("bing.com"), comps.path.hasPrefix("/ck/a"),
           let value = comps.queryItems?.first(where: { $0.name == "u" })?.value {
            var encoded = value
            if encoded.hasPrefix("a1") { encoded.removeFirst(2) }
            encoded = encoded.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            while encoded.count % 4 != 0 { encoded += "=" }
            if let data = Data(base64Encoded: encoded),
               let address = String(data: data, encoding: .utf8) {
                return address
            }
            return nil
        }
        if host.hasSuffix("duckduckgo.com"), comps.path.hasPrefix("/l/"),
           let address = comps.queryItems?.first(where: { $0.name == "uddg" })?.value {
            return address
        }
        if comps.scheme == nil { return nil }
        return raw
    }
}

/// A page that is a wall, not an article: a consent or human-check page the feed should not read or
/// mistake for content.
enum FeedHumanCheck {
    private static let markers = [
        "captcha", "verify you are human", "are you a robot", "unusual traffic",
        "access denied", "just a moment", "enable javascript and cookies",
        "人机验证", "访问验证", "安全验证", "異常流量", "請完成驗證", "验证码",
    ]

    static func looksLikeHumanCheck(title: String, text: String) -> Bool {
        let haystack = (title + " " + text).lowercased()
        return markers.contains { haystack.contains($0) }
    }
}
