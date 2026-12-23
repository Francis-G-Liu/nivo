import Foundation
import NivoCore

/// The feed's gathering desk: the pages a build has read so far, the evidence tokens they carry, and
/// the two tools the author model may call when the fixed pipeline could not read enough of them.
///
/// The fixed pipeline searches, reads a handful of pages and hands them to one authoring call. When
/// too few pages come back — a site drops the page, a host answers a check, the search points at
/// pages Nivo cannot read — the same author model is called with these tools instead of a failure
/// screen: it searches again with its own words, opens whatever it finds, and writes from what it
/// actually read. Tokens stay stable, so every page the tools answer can be cited and checked.
@MainActor
final class FeedDesk {
    /// Pages the desk will hold, evidence tokens `E1` to `E\(maxPages)`.
    let maxPages: Int
    /// How much of each page is shown, pinned so a page reads the same in the tool's answer and in the
    /// validator after more pages arrive.
    let textBudget = 1_800

    private(set) var pages: [FeedPageContent]
    private(set) var searches = 0

    let searchLimit = 6
    let openLimit = 8

    let profile: InterestProfile
    private let now: Date

    init(pages: [FeedPageContent], profile: InterestProfile, now: Date = Date(), maxPages: Int = 10) {
        self.pages = []
        self.maxPages = maxPages
        self.profile = profile
        self.now = now
        for page in pages { add(page) }
    }

    var evidence: FeedEvidence {
        FeedEvidence.pack(pages: pages, profile: profile, now: now, maxPages: maxPages,
                          textBudget: textBudget)
    }

    /// The token a page carries in the evidence, or nil when it is not citable (hidden because another
    /// page already has it, or too short to be a source).
    func token(for url: String) -> String? {
        let wanted = FeedURL.normalized(url) ?? url
        return evidence.pages.first { FeedURL.normalized($0.url) ?? $0.url == wanted }?.id
    }

    func hasURL(_ url: String) -> Bool {
        let wanted = FeedURL.normalized(url) ?? url
        return pages.contains { FeedURL.normalized($0.url) ?? $0.url == wanted }
    }

    /// Whether a page is long enough to be evidence at all: `FeedEvidence` leaves thinner ones out.
    static func usable(_ page: FeedPageContent) -> Bool {
        page.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 500
    }

    /// Adds the page unless its address is already here. The caller has checked `usable`.
    @discardableResult
    func add(_ page: FeedPageContent) -> Bool {
        guard pages.count < maxPages else { return false }
        guard !hasURL(page.url) else { return false }
        pages.append(page)
        return true
    }

    func countSearch() -> Bool {
        guard searches < searchLimit else { return false }
        searches += 1
        return true
    }
}

/// The two tools the gathering author may call, and the words that tell it how. Kept apart from the
/// engine so a test can read the schema and the instructions without building a feed.
enum FeedAgentTools {
    static let searchName = "feed_search"
    static let openName = "feed_open"

    static let specs: [ToolSpec] = [
        ToolSpec(name: searchName,
                 description: "Search the web for pages about the reader's interests. Answers a list of results with titles, addresses and snippets. It opens no page: a snippet is not a page read, so open the result you want with feed_open before you cite it.",
                 schema: ["type": "object",
                          "properties": [
                            "query": ["type": "string", "description": "What to look for, as you would type it in a search box."],
                            "limit": ["type": "integer", "minimum": 1, "maximum": 10, "description": "How many results to answer, 8 unless you need another number."],
                          ],
                          "required": ["query"],
                          "additionalProperties": false]),
        ToolSpec(name: openName,
                 description: "Read one web page and add it to the evidence. Answers the page's evidence token (such as E7), its title, its site and its text. From then on the page is citable exactly like E1, E2 …: cite its token in source.evidence. Open only addresses that came from a feed_search answer.",
                 schema: ["type": "object",
                          "properties": [
                            "url": ["type": "string", "description": "The full https address of one search result."],
                          ],
                          "required": ["url"],
                          "additionalProperties": false]),
    ]

    /// What the author is told about gathering, appended to the ordinary authoring instructions.
    static func instructions(evidencePageCount: Int, searchLimit: Int, openLimit: Int) -> String {
        """


        GATHERING MORE EVIDENCE:
        The EVIDENCE above holds \(evidencePageCount) usable page\(evidencePageCount == 1 ? "" : "s"), and at \
        least three are needed before you write. You have two tools for the rest:
        - \(searchName) {"query": "…"} searches the web and answers result lines with titles, addresses and \
        snippets. At most \(searchLimit) searches.
        - \(openName) {"url": "…"} reads one result. It answers a new evidence token (E7, E8 …), the page's \
        title, site and text, and that page becomes citable exactly like E1. At most \(openLimit) pages.
        Snippets are search results, not pages: open every page you use before citing it. Do not cite a \
        token \(openName) did not answer with, and never write an address, a site name or a title yourself.
        Read at least three usable pages, then stop calling tools and reply with the JSON only. This \
        changes the story count above for this call: write 3 to 6 stories, one per page of evidence, \
        never citing one page from two stories.
        """
    }
}
