# Nivo iOS 0.5.3 Feed specification

This note records the decisions behind the 0.5.3 Feed: where its content comes from, what it shows,
what a person can do with it, how it is ordered and refreshed, and how it behaves when it is empty,
loading, failing, offline or stale. The ADIT task "完善动态（Feed）体验" leaves these five points
open; this note answers them against the shipped implementation so product review can check the app
against one written rule set. Each section ends with the code that owns the behaviour and the tests
that pin it.

## 1. Content sources

**Decision.** The feed is written from real web pages Nivo reads, not from a bundled content list,
and every story carries the source it was checked against.

The pipeline is:

1. **Local signals.** Nivo reads up to 24 recent conversations, 8 open goals, 8 Spaces, 12 notes and
   8 Screen History/Senses topics (the last only while Senses learning is on). The collector keeps at
   most 80 lines / 8,000 characters, removes private lines and duplicates.
   `native/ios-app/Nivo/Feed/InterestProfile.swift`
2. **Interest profile.** The chosen model turns those signals into named interests with keywords.
   The profile also proposes Tasks/Spaces/Ideas suggestions for other pages.
   `FeedPrompts.swift`, `FeedEngine.swift`, `FeedValidation.swift`
3. **Web search.** The top three interests become at most five queries. Nivo searches Bing, then
   DuckDuckGo HTML, through a hidden browser, and uses only public HTTPS pages.
   `FeedWeb.swift`
4. **Page reads.** At most 8 results are chosen (at most two per site); at most 6 pages are read, and
   6 pages are required for a build to count as evidence.
   `FeedEngine.swift`, `FeedEvidence.swift`
5. **Authoring.** The model writes 3–6 stories and a brief using that evidence only. It may not
   supply URLs, site names, titles, dates or pictures: validation resolves every reference back to
   the fetched page facts.
   `FeedPrompts.swift`, `FeedValidation.swift`
6. **Pictures.** Hero images and site icons are downloaded over ephemeral HTTPS sessions, downscaled
   and cached. A picture that fails to load is dropped; the story stays.
   `FeedImages.swift`

**Persisted on this iPhone:** `feed.json` (stories, brief, times, language, liked/hidden/read marks
by normalized URL), `profile.json` (interests and suggestions), and cached images. Both folders are
excluded from backup and use file protection. Marks are pruned after 180 days and capped at 500 per
map.

**Not a source:** the personal plan engine only shares the profile call and writes suggestions; the
sample feed (`-nivoFeedSample 1`) is memory-only, never built, saved, cleared or auto-refreshed.

## 2. Content types and display rules

**Decision.** A feed row is a headline, a short lead that names the source, a summary, a source card
and optional picture; the full story opens in a reader.

A story (`FeedStory` in `FeedModel.swift`) has a mark (emoji or SF Symbol), headline, lead source
name and lead text, summary, source facts, images, reader body, topics, and liked/read marks.
Source kinds are `guide, news, blog, docs, review, report, analysis, tutorial, article`, shown as a
localized chip; an unknown kind falls back to title detection.

| Rule | Value |
| --- | --- |
| Page order | Header → status/problem card → interest pill → brief → stories → sample banner |
| Story order | The model's stored order ("best first"); no date sort on screen |
| Row | Mark, headline (2 lines), blue site name + lead, summary (5 lines), source card, 16:9 hero |
| Source card | Site icon or monogram, site name (1 line), kind chip, source title (2 lines), short date, up to two extra pills |
| Actions per row | Like, Discuss, relative date, About this story; the whole card opens the reader |
| Truncation | Headline 120 / lead 40–240 / summary 80–600 characters at validation; pills 1–40, max 2 |
| Missing picture | No picture area; missing icon falls back to a colored monogram |
| Reader | Hero 3:2, mark + headline, source line, body blocks, footer with source card, "Open Original" and provenance |

Body blocks are `paragraph, heading, quote, image`; image blocks whose picture did not survive are
removed. "Field Notes" and "Guide" are sample content and a source kind, not separate card types.

## 3. User operations

**Decision.** A person can build, refresh, stop, read, discuss, like, tune interests, hide a story,
say "not interested", and clear the feed. No other operation is part of 0.5.3.

| Operation | Where | Effect |
| --- | --- | --- |
| Build My Feed | Empty state `feed.build` | Starts the first build |
| Refresh | Header `feed.refresh` / pull-to-refresh | Rebuilds; no-op while running or in sample mode |
| Stop | Header (same control) / `feed.stop` | Cancels quietly; the saved feed stays |
| Open story | `feed.story.open.<id>` | Reader; marks the story read |
| Share / Open Original | `feed.reader.share`, `feed.reader.original` | Share sheet; opens the page in Safari |
| Like | `feed.like.<id>`, `feed.reader.like` | Toggles the heart and nudges topic feedback ±0.08 |
| About this story | `feed.info.<id>` | Interests matched, source, build time, disclosure, Not Interested, Hide, Open Original |
| Discuss | `feed.discuss.<id>` | Suggestions + free-text question → a chat turn carrying the story |
| Tune interests | `feed.interests`, `feed.interests.button` | Edit brief/add/edit/remove interests, auto-refresh switch, rebuild, clear |
| Not Interested | Info sheet | Damps the story's topics for two weeks and hides it |
| Hide This Story | Info sheet | Hides the source URL from this and future feeds |
| Clear Everything | Interests sheet | Deletes `feed.json`, `profile.json` and cached images; chats stay |

**While building:** the refresh control becomes Stop, a second build is blocked, the empty build card
is replaced by the status card, and Discuss is disabled while Nivo is busy with another task.

## 4. Ordering and refresh rules

**Decision.** Order is the model's "best first" order. The feed refreshes when a person asks, or on
open when it is at least six hours old, automatic refresh is on, a model is set, and the last
attempt was at least an hour ago.

- **Replacement, not append.** A successful build replaces the whole feed. It drops hidden sources,
  deduplicates by normalized URL (first wins), restores liked/read marks, and stamps the build time.
- **Failure keeps the old feed.** Any failure before replacement leaves the saved stories in place;
  the attempt time is recorded so a failure does not look fresh.
- **First build.** With a model and no stories, opening the page starts the first build itself.
- **Attempt floor.** At most one automatic attempt per hour. A build without signals does not consume
  the floor, so the next open can still try.
- **Language change** counts as stale and rebuilds on open.
- **Limits.** 3 interests → 5 queries → 8 chosen results (≤2 per site) → 6 pages read → 6 stored
  stories; duplicates and near-duplicate headlines are dropped.
- **Sample mode** never refreshes and never writes.
- **Profile** rebuilds when missing, when the language changes, when older than 24 hours, or when
  signals changed and it is older than 6 hours.

Code: `FeedStore.swift` (`needsRefresh`, `replace`, `recordAttempt`), `FeedEngine.swift`
(`autoRefreshIfNeeded`, `refresh`, `cancel`); tests in `FeedStoreTests` and `FeedEngineTests`.

## 5. Empty, loading, failure, offline and stale states

**Decision.** Every state says what happened in words and offers the one useful action. A state is
never signalled by colour alone.

**Empty (no stories, not running, no problem)**

- **No model:** "Set up a model" + "The feed is written from real web pages with the model you choose.
  Set one up first." + Open Settings (`feed.empty.model`).
- **Model ready:** "Your feed starts here" + "Nivo builds your first feed from your chats and
  interests, plus the pages it reads on the web. This may cost money." + Build My Feed
  (`feed.empty.build`). Build My Feed is always offered, even while the one-hour attempt floor waits.

**Loading:** a status card (`feed.status`) with the current stage — Reading your conversations,
Searching the web, Reading sources, Writing your feed, Adding pictures — a progress line for
searching/reading, a Stop button, and the companion. Existing stories stay visible below.

**Failure:** a problem card (`feed.problem`) with a title, a message and a button:

| Problem | Title | Action |
| --- | --- | --- |
| noModel | No model set up | Open Settings |
| noSignals | Not enough to go on yet | Add Interests |
| modelTimeout | The model took too long | Try Again |
| model | The model could not write your feed | Try Again |
| interests | Nivo could not work out your interests | Try Again |
| humanCheck | The search engine asked for a check | Try Again (finish the check in Safari) |
| noResults | Nothing to read was found | Try Again |
| sources | Not enough sources could be read | Try Again |
| network | The web could not be reached | Try Again |
| unverified | Nivo could not verify enough stories | Try Again |

With saved stories, the card adds "Your saved feed is below." and the list stays. Cancellation is
deliberately quiet: no card, no error, the saved feed is unchanged.

**Offline:** there is no separate reachability banner; an offline build fails as `network` ("The web
could not be reached" / "Check your connection and try again.") with Try Again. The saved feed stays
readable because stories, marks and pictures are on disk.

**Stale:** no badge and no copy. Staleness is only a refresh trigger (six hours, auto-refresh on,
one-hour attempt floor); the old feed remains until a new one passes every check.

**Reader:** if the story is gone, "This story is no longer in your feed" / "It may have been hidden.
Go back for the rest of your feed." (`feed.reader.missing`).

## Verification

- The Feed suites cover the five areas: `FeedEngineTests` (25), `FeedValidationTests` (27),
  `FeedWebTests` (15), `FeedPageTests` (17), `FeedStoreTests` (11), `FeedLocalizationTests` (6),
  all passing in the simulator runs.
- Screenshots: `-nivoScreen feed -nivoFeedSample 1` in light and dark shows the row layout, source
  card, actions and the sample banner.
- Status card stage/progress rendering (`feed.status`, `feed.stop`, omission outside searching/reading)
  and problem card button routing (`.noModel`, `.noSignals`, `.network`, saved-feed note) are now
  covered by `FeedPageTests` (17/17 passing on `iPhone 18 Pro`, iOS 27.0, using the `#if DEBUG`
  `FeedEngine.setPreviewState` seam and `isActive: false`).
