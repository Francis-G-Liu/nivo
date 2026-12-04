import CryptoKit
import Foundation

/// One story on the feed: what Nivo wrote about a page it read, with the page's own source facts
/// (URL, site, title, dates, pictures) filled in here, never by the model.
struct FeedStory: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var emoji: String?
    var symbol: String?
    var headline: String
    /// The site's name, drawn blue at the front of the lead.
    var leadSourceName: String
    var leadText: String
    var summary: String
    var source: FeedSource
    var images: [FeedImage]
    var body: [FeedBlock]
    var topics: [FeedTopicRef]
    var generatedAt: Date
    var liked: Bool
    var read: Bool

    /// The time the card shows: the page's own update, then its publication, then when Nivo built it.
    var displayDate: Date { source.updatedAt ?? source.publishedAt ?? generatedAt }
    var heroImage: FeedImage? { images.first { $0.isHero } }
    func image(id: String) -> FeedImage? { images.first { $0.id == id } }
    var topicNames: [String] { topics.map(\.name) }
}

/// What a source is, in the small chip on its paper card. The model picks one; an unknown word falls
/// back to the page's title.
enum FeedSourceKind: String, Codable, CaseIterable, Sendable {
    case guide, news, blog, docs, review, report, analysis, tutorial, article

    static func detect(_ title: String) -> FeedSourceKind {
        let lower = title.lowercased()
        let table: [(FeedSourceKind, [String])] = [
            (.guide, ["guide", "how to", "how-to", "指南", "教程"]),
            (.tutorial, ["tutorial", "walkthrough", "入门", "教学"]),
            (.docs, ["docs", "documentation", "reference", "文档", "文档"]),
            (.review, ["review", "hands-on", "评测", "体验"]),
            (.report, ["report", "survey", "报告", "研究"]),
            (.analysis, ["analysis", "deep dive", "分析", "解读"]),
            (.news, ["news", "announces", "launch", "新闻", "发布"]),
            (.blog, ["blog", "notes", "博客"]),
        ]
        for (kind, words) in table where words.contains(where: { lower.contains($0) }) { return kind }
        return .article
    }
}

/// The page a story was calibrated against. The URL is the normalized one Nivo actually fetched.
struct FeedSource: Codable, Hashable, Sendable {
    var url: String
    var siteName: String
    var title: String
    var kind: FeedSourceKind
    var publishedAt: Date?
    var updatedAt: Date?
    /// At most two short facts the page states ("9 questions answered"); their numbers are checked
    /// against the page's text before they are shown.
    var extraPills: [String]
    /// A downloaded site icon in the image cache; nil draws a monogram instead.
    var iconFile: String?
}

/// A picture from the page, kept as its remote URL and (after the pictures are fetched) a local file.
struct FeedImage: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var remoteURL: String
    var localFile: String?
    var alt: String?
    var isHero: Bool
}

/// A block of the reader's body.
struct FeedBlock: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case paragraph, heading, quote, image }

    var id: String
    var kind: Kind
    var text: String?
    var imageID: String?
}

/// One of the owner's interests a story was chosen for.
struct FeedTopicRef: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
}

/// Addresses as the feed keeps them: https, no fragment, no tracking parameters, a stable string for
/// ids, likes and hidden stories.
enum FeedURL {
    private static let tracking: Set<String> = ["fbclid", "gclid", "mc_cid", "mc_eid", "igshid", "ref_src", "ref"]

    static func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "https",
              let host = comps.host?.lowercased(), !host.isEmpty else { return nil }
        comps.scheme = "https"
        comps.host = host
        comps.fragment = nil
        comps.user = nil
        comps.password = nil
        if comps.port == 443 { comps.port = nil }
        if let items = comps.queryItems {
            let kept = items
                .filter { item in
                    let name = item.name.lowercased()
                    return !name.hasPrefix("utm_") && !tracking.contains(name)
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            comps.queryItems = kept.isEmpty ? nil : kept
        }
        var path = comps.percentEncodedPath
        if path.isEmpty { path = "/" } else if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        comps.percentEncodedPath = path
        return comps.url?.absoluteString
    }

    static func host(_ raw: String) -> String? { URL(string: raw)?.host?.lowercased() }

    /// The story's id from its source: the same page keeps its id (and its heart) between refreshes.
    static func storyID(url: String) -> String {
        let digest = SHA256.hash(data: Data(url.utf8))
        return "s-" + digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// A readable site name from an address when the page gives none.
    static func siteName(_ raw: String) -> String {
        guard let host = host(raw) else { return raw }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return bare
    }
}

/// Text as the feed compares and shows it.
enum FeedText {
    /// One line: runs of whitespace become a single space; trimmed.
    static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Control characters removed, whitespace cleaned.
    static func sanitize(_ text: String) -> String {
        let filtered = text.unicodeScalars.filter { scalar in
            !(scalar.value < 0x20 && scalar != "\n" && scalar != "\t")
        }
        return clean(String(String.UnicodeScalarView(filtered)))
    }

    static func truncated(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(max(0, limit - 1))).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// Runs of digits, with grouping commas removed, as numbers read ("3,000" and "3000" are the same).
    static func digitRuns(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\d[\d,]*"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range).replacingOccurrences(of: ",", with: "")
        }
    }

    /// Every number a story states must appear on the page it cites.
    static func numbersAppear(claims: String, evidence: String) -> Bool {
        let have = Set(digitRuns(evidence))
        return digitRuns(claims).allSatisfy { have.contains($0) }
    }

    /// A quote must be a run of the page's own words.
    static func quotes(_ quote: String, from text: String) -> Bool {
        let needle = clean(quote).lowercased()
        guard needle.count >= 8 else { return false }
        return clean(text).lowercased().contains(needle)
    }
}

/// Dates as pages write them: ISO 8601 with or without fractions, plain days, and the formats the
/// English and Chinese web use.
enum FeedDate {
    static func parse(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd", "yyyy/MM/dd", "MMM d, yyyy", "MMMM d, yyyy",
                       "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy年M月d日"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        if let range = text.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) {
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.date(from: String(text[range]))
        }
        return nil
    }
}

/// JSON as the feed's two files are written.
enum FeedJSON {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Where the feed's files and pictures live. Both folders are kept out of backups, like Screen
/// History's, so the owner's interests and reading are this iPhone's alone.
enum FeedPaths {
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nivo/Feed", isDirectory: true)
    }

    static var images: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nivo/FeedImages", isDirectory: true)
    }

    static func prepare(_ folder: URL) {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                     attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    static func write(_ data: Data, to url: URL) {
        prepare(url.deletingLastPathComponent())
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var fileURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? fileURL.setResourceValues(values)
    }

    static func removeImages() {
        try? FileManager.default.removeItem(at: images)
    }
}
