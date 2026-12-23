import Foundation

/// The feed's prompts. Pure string building, so what is sent can be read and tested without a model:
/// the profile call sees only the capped signal lines; the author call sees only the fetched pages,
/// through evidence tokens.
@MainActor
enum FeedPrompts {
    static func languageName(_ code: String) -> String {
        switch code {
        case "zh-Hans": "Simplified Chinese"
        case "zh-Hant": "Traditional Chinese"
        default: "English"
        }
    }

    // MARK: Interests

    static func profile(signals: FeedSignals, existing: InterestProfile?, language: String) -> (instructions: String, prompt: String) {
        let ownerTopics = existing?.topics.filter { $0.origin == .owner || $0.ownerEdited }.map(\.name) ?? []
        let ideaIDs = HomeIdeas.all.map(\.id).joined(separator: ", ")
        let instructions = """
        You keep one person's private interest profile for the reading feed inside Nivo, an iPhone app.
        The lines below come from their own chats, goals, spaces and notes, and — only when its switch is \
        on — on-device Screen History topics. They are hints about subjects, not facts about who they are.

        Name 3 to 8 lasting interests that articles can be found about. Each one:
        - a concrete subject the person reads about, works on, or keeps returning to; not a personality trait;
        - 1 to 4 short search keywords in \(languageName(language)), the words a search engine would use;
        - a weight from 0 to 1 for how central it is.

        Then suggest at most 3 things for each of the owner's Tasks, Spaces and Ideas pages, under \
        "suggestions":
        - goals: a short title and 2 to 4 small steps, each something a person or Nivo can do on an iPhone;
        - spaces: a short title and one sentence Nivo can run again, written as the owner's request;
        - ideaIDs: ids copied exactly from this list and nothing else: \(ideaIDs);
        - why: one short sentence, only when the signals support it.
        Do not repeat the owner's existing goals or spaces, and do not repeat one suggestion as another.
        A suggestion is a starting point, never a fact about the owner.

        Leave out health, money, other people and their names, messages or conversations, relationships, \
        religion, politics, sex, URLs, @handles, and anything private or identifying. Do not repeat \
        interests the owner added themselves. Write everything, including every suggestion, in \
        \(languageName(language)). If the lines name nothing lasting, return empty lists.

        Reply with only JSON in this shape, with all words written in \(languageName(language)):
        {"version":1,"brief":"one sentence about what this person follows","topics":[{"name":"…","keywords":["…"],"weight":0.7}],\
        "suggestions":{"goals":[{"title":"…","steps":["…","…"],"why":"…"}],\
        "spaces":[{"title":"…","prompt":"…","why":"…"}],"ideaIDs":["…"]}}
        No markdown fences, no commentary, no extra keys.
        """
        var prompt = ""
        if !ownerTopics.isEmpty {
            prompt += "OWNER-ADDED INTERESTS (never repeat these):\n" + ownerTopics.joined(separator: "\n") + "\n\n"
        }
        prompt += "SIGNALS:\n" + signals.lines.joined(separator: "\n")
        return (instructions, prompt)
    }

    // MARK: The stories

    static func author(profile: InterestProfile, evidence: FeedEvidence, language: String, now: Date) -> (instructions: String, prompt: String) {
        let instructions = """
        You are the editor of a personal reading feed inside Nivo, an iPhone app. You write short, \
        article-like stories from the pages listed under EVIDENCE, and only from them.

        Hard rules:
        - Use only the EVIDENCE below. Never use outside knowledge. If the evidence does not support a \
        claim, leave the claim out. Never invent a number, a date, a company, a person or an event.
        - Cite pages only by their token (E1, E2 …). Never write a URL, a site name, an article title or \
        a date yourself: Nivo fills those in from the page. Pictures are cited only by token (I1, I2 …).
        - Write in \(languageName(language)). Article titles may stay in their original language inside \
        the summary if you name them, but your sentences are in \(languageName(language)).
        - No clickbait, no second-person hype, no calls to action in the headline.
        - Leave out health, medical, financial, legal, political and private material, and stories about \
        identifiable private people.

        Write 4 to 6 stories, best first for this person. For each story:
        - emoji: exactly one emoji character; or symbol: one SF Symbol name instead. One of the two.
        - headline: 8–90 characters, concrete, no site name, no trailing period.
        - lead: 1–2 sentences, 40–240 characters, a fresh fact or angle. Do not start with the site name.
        - summary: 2–4 sentences, 80–420 characters. Add context; do not repeat the lead.
        - source.evidence: the E token of the page the story is drawn from.
        - source.kind: one of guide, news, blog, docs, review, report, analysis, tutorial, article.
        - source.extraPills: 0–2 very short phrases from that page (a count, an update label); every \
        number in a pill must appear in the page text.
        - heroImage: optional I token from that page.
        - body: 2–8 blocks, 250–1,800 characters in total. Block types:
          {"type":"paragraph","text":"…"} 40–1,200 characters;
          {"type":"heading","text":"…"} at most 80 characters;
          {"type":"quote","text":"…"} at most 240 characters, copied exactly from the page;
          {"type":"image","image":"I2"} at most two image blocks.
        - topics: 1–3 T tokens from TOPICS, closest first.

        brief: 1–2 sentences, second person, at most 220 characters, about what today's set is about. \
        No greeting, no date.

        Reply with only JSON in this shape:
        {"version":1,"brief":"…","stories":[{"emoji":"…","headline":"…","lead":"…","summary":"…",\
        "source":{"evidence":"E1","kind":"guide","extraPills":["…"]},"heroImage":"I1",\
        "body":[{"type":"paragraph","text":"…"},{"type":"heading","text":"…"}],"topics":["T1"]}]}
        No markdown fences, no commentary, no keys other than those shown.
        """
        return (instructions, prompt(profile: profile, evidence: evidence, language: language))
    }

    /// The authoring call for a build whose own reading fell short: the same rules, plus the two tools
    /// that let the model search and read for itself instead of the build stopping with "not enough
    /// sources could be read".
    static func agentAuthor(profile: InterestProfile, evidence: FeedEvidence, language: String,
                            now: Date) -> (instructions: String, prompt: String) {
        let author = author(profile: profile, evidence: evidence, language: language, now: now)
        let gathering = FeedAgentTools.instructions(evidencePageCount: evidence.pages.count,
                                                    searchLimit: 6, openLimit: 8)
        var prompt = author.prompt
        prompt += "\n\nPAGES READ SO FAR: \(evidence.pages.count) usable page\(evidence.pages.count == 1 ? "" : "s"); at least 3 are needed.\n"
        return (author.instructions + gathering, prompt)
    }

    static func repair(previous: String, problems: [String], evidence: FeedEvidence,
                       profile: InterestProfile, language: String, now: Date) -> (instructions: String, prompt: String) {
        let author = author(profile: profile, evidence: evidence, language: language, now: now)
        let repair = """


        Your previous reply had problems:
        \(problems.map { "- \($0)" }.joined(separator: "\n"))

        Here is the previous reply (truncated):
        \(FeedText.truncated(previous, limit: 6_000))

        Reply again with one complete corrected JSON object, following every rule above exactly.
        """
        return (author.instructions + repair, author.prompt)
    }

    private static func prompt(profile: InterestProfile, evidence: FeedEvidence, language: String) -> String {
        var text = "TODAY: \(ISO8601DateFormatter().string(from: Date()))\n"
        text += "READER'S INTERESTS:\n"
        if profile.brief.isEmpty == false {
            text += "brief: \(FeedText.truncated(profile.brief, limit: 240))\n"
        }
        text += evidence.topics.map { topic in
            "[\(topic.id)] \(topic.name) | keywords: \(topic.keywords.joined(separator: ", ")) | weight \(String(format: "%.2f", topic.weight))"
        }.joined(separator: "\n")
        text += "\n\nEVIDENCE:\n"
        for page in evidence.pages {
            text += "\n[\(page.id)] site: \(page.siteName) | title: \(page.title)"
            if let published = page.publishedAt {
                text += " | published: \(Self.day(published))"
            }
            if let updated = page.updatedAt {
                text += " | updated: \(Self.day(updated))"
            }
            text += "\n"
            if !page.images.isEmpty {
                text += "images: " + page.images.map { image in
                    image.alt.map { "\(image.id) (\(FeedText.truncated($0, limit: 80)))" } ?? image.id
                }.joined(separator: ", ") + "\n"
            }
            text += "text:\n\(page.text)\n"
        }
        return text
    }

    private static func day(_ date: Date) -> String {
        String(ISO8601DateFormatter().string(from: date).prefix(10))
    }

    // MARK: Talking it over

    static func discussPrompt(story: FeedStory, question: String?) -> String {
        let asked = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let body = story.body.compactMap { block -> String? in
            guard block.kind == .paragraph || block.kind == .heading else { return nil }
            return block.text
        }.joined(separator: "\n")
        return """
        Let's talk about this story from my feed.

        Headline: \(story.headline)
        Source: \(story.source.siteName) — \(story.source.url)
        Summary: \(story.summary)
        \(FeedText.truncated(body, limit: 1_200))

        \(asked.isEmpty ? "Give me the context behind this, what is uncertain, and what to watch next." : asked)
        """
    }
}
