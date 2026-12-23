import Foundation

/// Web search for the chat, beside `WebTools`' page tools: DuckDuckGo's Lite page read as titles,
/// addresses and snippets. It needs no key and opens nothing in Nivo's browser, so the model can
/// look for sources first and then read one result with `web_open`.
enum WebSearch {
    struct Result: Equatable {
        let title: String
        let url: String
        let snippet: String
    }

    enum Failure: LocalizedError {
        case address
        case status(Int)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .address: AppLocalization.text(LocalizedStringResource("The search address is not valid."))
            case .status(let code): AppLocalization.text(LocalizedStringResource("The search service answered \(code)."))
            case .unreadable: AppLocalization.text(LocalizedStringResource("The search service sent a page Nivo could not read."))
            }
        }
    }

    private static let endpoint = "https://lite.duckduckgo.com/lite/"
    private static let limitBytes = 1_048_576
    /// A normal mobile browser, so the Lite page answers with results rather than a block notice.
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// The address for a query, or nil when the words cannot be put in it.
    static func address(for query: String) -> URL? {
        guard var parts = URLComponents(string: endpoint) else { return nil }
        parts.queryItems = [URLQueryItem(name: "q", value: query)]
        return parts.url
    }

    /// The first `limit` web results, in the order the page lists them. Empty means the service
    /// answered without results (a block notice or words with no match), which the caller reports.
    static func search(_ query: String, limit: Int = 8) async throws -> [Result] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let url = address(for: words) else { throw Failure.address }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure.status(http.statusCode)
        }
        guard let html = String(data: data.prefix(limitBytes), encoding: .utf8) else { throw Failure.unreadable }
        return Array(parse(html).prefix(max(0, limit)))
    }

    /// Reads DuckDuckGo Lite's result rows: each `a.result-link` is a title and address, and the
    /// matching `td.result-snippet` is its summary. Links that are not http(s), and DuckDuckGo's own
    /// advertisement links, are dropped.
    static func parse(_ html: String) -> [Result] {
        let links = matches(of: linkPattern, in: html)
        let snippets = matches(of: snippetPattern, in: html)
        var out: [Result] = []
        for (index, link) in links.enumerated() {
            guard link.numberOfRanges >= 3,
                  let attrs = text(link, 1, in: html),
                  let href = firstMatch(of: hrefPattern, in: attrs, group: 1).map({ decodeEntities($0) }),
                  let target = target(for: href),
                  let title = text(link, 2, in: html).map({ flat($0) }), !title.isEmpty else { continue }
            let snippet = index < snippets.count ? snippets[index].numberOfRanges >= 2 ? text(snippets[index], 1, in: html).map({ flat($0) }) ?? "" : "" : ""
            out.append(Result(title: title, url: target, snippet: snippet))
        }
        return out
    }

    /// The page a result link opens: DuckDuckGo redirects carry the address in `uddg`.
    static func target(for href: String) -> String? {
        let absolute = href.hasPrefix("//") ? "https:" + href : href
        guard let url = URL(string: absolute), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        if url.host?.hasSuffix("duckduckgo.com") == true {
            guard let redirect = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "uddg" })?.value,
                let target = URL(string: redirect), let targetScheme = target.scheme?.lowercased(),
                targetScheme == "http" || targetScheme == "https" else { return nil }
            return target.absoluteString
        }
        return url.absoluteString
    }

    // MARK: Reading the page

    private static let linkPattern = try! NSRegularExpression(
        pattern: #"<a\b([^>]*\bclass\s*=\s*['"]result-link['"][^>]*)>(.*?)</a>"#,
        options: [.dotMatchesLineSeparators, .caseInsensitive])
    private static let snippetPattern = try! NSRegularExpression(
        pattern: #"<td\b[^>]*\bclass\s*=\s*['"]result-snippet['"][^>]*>(.*?)</td>"#,
        options: [.dotMatchesLineSeparators, .caseInsensitive])
    private static let hrefPattern = try! NSRegularExpression(
        pattern: #"\bhref\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive])
    private static let tagPattern = try! NSRegularExpression(pattern: #"<[^>]*>"#)
    private static let numericEntityPattern = try! NSRegularExpression(pattern: #"&#(x?)([0-9A-Fa-f]+);"#)
    private static let spacePattern = try! NSRegularExpression(pattern: #"[ \t\r\n]+"#)

    private static func matches(of pattern: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func firstMatch(of pattern: NSRegularExpression, in text: String, group: Int) -> String? {
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return self.text(match, group, in: text)
    }

    private static func text(_ match: NSTextCheckingResult, _ group: Int, in text: String) -> String? {
        guard group < match.numberOfRanges, let range = Range(match.range(at: group), in: text) else { return nil }
        return String(text[range])
    }

    /// A snippet or title as one line: tags removed, entities decoded, spacing collapsed.
    static func flat(_ html: String) -> String {
        var text = tagPattern.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: " ")
        text = decodeEntities(text)
        text = spacePattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ text: String) -> String {
        var out = text
        let numeric = numericEntityPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in numeric.reversed() {
            guard let whole = Range(match.range, in: out),
                  let radixRange = Range(match.range(at: 1), in: text),
                  let digitsRange = Range(match.range(at: 2), in: text) else { continue }
            let radix = text[radixRange].isEmpty ? 10 : 16
            guard let value = UInt32(text[digitsRange], radix: radix), let scalar = Unicode.Scalar(value) else { continue }
            out.replaceSubrange(whole, with: String(Character(scalar)))
        }
        let named: [(String, String)] = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&")]
        // `amp` last, so `&amp;lt;` becomes `&lt;` and is not decoded twice.
        for (entity, character) in named {
            out = out.replacingOccurrences(of: entity, with: character, options: .caseInsensitive)
        }
        return out
    }
}
