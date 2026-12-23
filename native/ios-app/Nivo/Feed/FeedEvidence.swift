import Foundation

/// A page Nivo read on the web, as the hidden browser extracted it. The author model only ever sees
/// this through evidence tokens, and never supplies addresses itself.
struct FeedPageContent: Sendable {
    var url: String
    var canonicalURL: String
    var title: String
    var siteName: String
    var siteIconURL: String?
    var publishedAt: Date?
    var updatedAt: Date?
    var paragraphs: [String]
    var images: [FeedPageImage]
    var text: String
    var topicID: String?
}

struct FeedPageImage: Sendable {
    var url: String
    var alt: String?
    var width: Int
    var height: Int
    var isLead: Bool
}

/// The pages, pictures and interests one authoring call sees, named by tokens the model may cite:
/// `E1` a page, `I1` a picture, `T1` an interest. The validator turns tokens back into the fetched
/// facts, so the model cannot invent a source, a title, a date or an address.
struct FeedEvidence: Sendable {
    struct Page: Identifiable, Sendable {
        var id: String
        var url: String
        var siteName: String
        var title: String
        var publishedAt: Date?
        var updatedAt: Date?
        var text: String
        var images: [Image]
        var topicID: String?
    }

    struct Image: Identifiable, Sendable {
        var id: String
        var url: String
        var alt: String?
        var pageID: String
    }

    struct Topic: Identifiable, Sendable {
        var id: String
        var topicID: String
        var name: String
        var keywords: [String]
        var weight: Double
    }

    var pages: [Page]
    var images: [Image]
    var topics: [Topic]

    /// `textBudget` pins how much of each page the author sees. The feed's gathering desk passes it so a
    /// page opened later reads the same in the tool's answer and in the validator, however many pages the
    /// desk holds by then; a one-shot authoring call leaves it out and shares its budget by page count.
    static func pack(pages contents: [FeedPageContent], profile: InterestProfile,
                     now: Date = Date(), maxPages: Int = 6, textBudget: Int? = nil) -> FeedEvidence {
        var seen = Set<String>()
        var chosen: [FeedPageContent] = []
        var keptImages: [Image] = []
        var seenImageURLs = Set<String>()
        for content in contents {
            guard chosen.count < maxPages else { break }
            let url = FeedURL.normalized(content.url) ?? content.url
            guard !seen.contains(url) else { continue }
            let body = content.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard body.count >= 500 else { continue }
            seen.insert(url)
            let pageID = "E\(chosen.count + 1)"
            var images: [Image] = []
            for picture in content.images.prefix(3) {
                guard let imageURL = FeedURL.normalized(picture.url) else { continue }
                guard seenImageURLs.insert(imageURL).inserted else { continue }
                let imageID = "I\(keptImages.count + 1)"
                let image = Image(id: imageID, url: imageURL, alt: picture.alt, pageID: pageID)
                images.append(image)
                keptImages.append(image)
                if keptImages.count >= 16 { break }
            }
            let budget = textBudget ?? max(1_200, 14_000 / max(1, min(maxPages, contents.count)))
            chosen.append(FeedPageContent(url: url, canonicalURL: content.canonicalURL,
                                          title: content.title, siteName: content.siteName,
                                          siteIconURL: content.siteIconURL,
                                          publishedAt: content.publishedAt, updatedAt: content.updatedAt,
                                          paragraphs: content.paragraphs, images: content.images,
                                          text: excerpt(content, budget: budget), topicID: content.topicID))
        }

        let orderedTopics = Array(profile.topics
            .sorted { $0.effectiveWeight(now: now) > $1.effectiveWeight(now: now) }
            .prefix(5))
        let topics = orderedTopics.enumerated().map { index, topic in
            Topic(id: "T\(index + 1)", topicID: topic.id, name: topic.name,
                  keywords: topic.keywords, weight: topic.effectiveWeight(now: now))
        }

        let pages = chosen.enumerated().map { index, content in
            Page(id: "E\(index + 1)", url: content.url, siteName: content.siteName,
                 title: content.title, publishedAt: content.publishedAt,
                 updatedAt: content.updatedAt, text: content.text,
                 images: keptImages.filter { $0.pageID == "E\(index + 1)" },
                 topicID: content.topicID)
        }
        return FeedEvidence(pages: pages, images: keptImages, topics: topics)
    }

    func page(for token: String) -> Page? { pages.first { $0.id == token.uppercased() } }
    func image(for token: String) -> Image? { images.first { $0.id == token.uppercased() } }
    func topic(for token: String) -> Topic? { topics.first { $0.id == token.uppercased() } }

    /// The page's own paragraphs, up to the call's budget, instead of a cut through a sentence.
    private static func excerpt(_ content: FeedPageContent, budget: Int) -> String {
        var text = ""
        for paragraph in content.paragraphs {
            let clean = FeedText.clean(paragraph)
            guard !clean.isEmpty else { continue }
            if !text.isEmpty, text.count + clean.count + 2 > budget { break }
            text += text.isEmpty ? clean : "\n\n" + clean
            if text.count >= budget { break }
        }
        if text.isEmpty { text = String(content.text.prefix(budget)) }
        return FeedText.truncated(text, limit: budget)
    }
}
