import { assertPublicHttpsURL, canonicalizeURL, resolveSafeImageURL } from "./security.mjs";

/** Lightweight OpenAI-compatible chat completion helper. */
export async function completeLLM(config, { system, prompt, maxTokens = 2200, temperature = 0.3 }, fetchImpl = globalThis.fetch) {
  if (!config.llmBaseURL || !config.llmAPIKey) {
    throw new Error("LLM_API_KEY not configured");
  }
  const url = `${config.llmBaseURL.replace(/\/+$/, "")}/chat/completions`;
  const res = await fetchImpl(url, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${config.llmAPIKey}`,
    },
    body: JSON.stringify({
      model: config.llmModel || "gpt-4o-mini",
      temperature,
      max_tokens: maxTokens,
      response_format: { type: "json_object" },
      messages: [
        { role: "system", content: system },
        { role: "user", content: prompt },
      ],
    }),
    signal: AbortSignal.timeout(config.llmTimeoutMs || 90_000),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => "");
    throw new Error(`LLM HTTP ${res.status}: ${errText.slice(0, 200)}`);
  }
  const data = await res.json();
  const content = data?.choices?.[0]?.message?.content;
  if (!content) throw new Error("Empty LLM response");
  return JSON.parse(stripCodeFence(content));
}

function stripCodeFence(text) {
  const trimmed = String(text).trim();
  const m = /^```(?:json)?\s*([\s\S]*?)\s*```$/i.exec(trimmed);
  return m ? m[1] : trimmed;
}

function parseTagAttributes(tag) {
  const attrs = {};
  const attrRe = /([a-zA-Z_:][a-zA-Z0-9_.:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/g;
  let m;
  while ((m = attrRe.exec(tag)) !== null) {
    attrs[m[1].toLowerCase()] = m[2] ?? m[3] ?? m[4] ?? "";
  }
  return attrs;
}

function parsePixelDim(val) {
  if (val === undefined || val === null || val === "") return null;
  const m = /^\s*(\d+(?:\.\d+)?)\s*(?:px)?\s*$/i.exec(String(val));
  return m ? Number(m[1]) : null;
}

/** Extracts readable plain text + basic metadata + validated HTTPS hero image from HTML. */
export function extractReadablePage(html, fallbackTitle = "", baseURL = "") {
  const titleMatch = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html);
  const metaValues = new Map();
  for (const match of html.matchAll(/<meta\b[^>]*>/gi)) {
    const attrs = parseTagAttributes(match[0]);
    const key = (attrs.property || attrs.name || "").toLowerCase().trim();
    const content = (attrs.content || "").trim();
    if (!key || !content) continue;
    if (!metaValues.has(key)) metaValues.set(key, []);
    metaValues.get(key).push(content);
  }

  const firstMeta = (keys) => {
    for (const k of keys) {
      const vals = metaValues.get(k);
      if (vals?.length) return vals[0];
    }
    return null;
  };

  let heroURL = null;
  for (const key of ["og:image", "og:image:secure_url", "twitter:image", "twitter:image:src"]) {
    for (const raw of metaValues.get(key) || []) {
      const safe = resolveSafeImageURL(raw, baseURL, { skipNoiseTokens: false });
      if (safe) {
        heroURL = safe;
        break;
      }
    }
    if (heroURL) break;
  }

  if (!heroURL) {
    for (const match of html.matchAll(/<img\b[^>]*>/gi)) {
      const attrs = parseTagAttributes(match[0]);
      if (!attrs.src) continue;
      const w = parsePixelDim(attrs.width);
      const h = parsePixelDim(attrs.height);
      if ((w !== null && w <= 1) || (h !== null && h <= 1)) continue;
      const safe = resolveSafeImageURL(attrs.src, baseURL, { skipNoiseTokens: true });
      if (safe) {
        heroURL = safe;
        break;
      }
    }
  }

  const ogTitle = firstMeta(["og:title"]);
  const pubDate = firstMeta(["article:published_time", "pubdate", "date"]);

  const stripped = html
    .replace(/<script[\s\S]*?<\/script>/gi, " ")
    .replace(/<style[\s\S]*?<\/style>/gi, " ")
    .replace(/<noscript[\s\S]*?<\/noscript>/gi, " ")
    .replace(/<nav[\s\S]*?<\/nav>/gi, " ")
    .replace(/<footer[\s\S]*?<\/footer>/gi, " ")
    .replace(/<header[\s\S]*?<\/header>/gi, " ")
    .replace(/<\/(?:p|div|li|h[1-6]|br|article|section)>/gi, "\n")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/g, " ")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'");

  const lines = stripped
    .split(/\n+/)
    .map((l) => l.replace(/\s+/g, " ").trim())
    .filter((l) => l.length >= 25);

  const text = lines.join("\n").slice(0, 6000);
  return {
    title: decodeEntities((ogTitle || titleMatch?.[1] || fallbackTitle || "").trim()).slice(0, 180),
    hero_url: heroURL,
    published_at: pubDate || null,
    text,
  };
}

function decodeEntities(str) {
  return str.replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&#39;|&#x27;/gi, "'");
}

/** Default abstract Simplified Chinese style profile used before enough signals exist or when LLM is unavailable. */
export function defaultStyleProfile(sampleCount = 0, nowMs = Date.now()) {
  return {
    tone: "自然、克制、清晰直接的简体中文表达，不夸大、不啰嗦",
    reading_preference: "先给结论与核心信息，再补充关键背景与细节",
    vocabulary_notes: "保持自然现代的简体中文表达，必要专有名词可保留英文原文",
    formatting_rules: "段落简短易读，优先短句和清晰分层，避免空话与模板腔",
    summary: "默认简体中文风格：简洁、克制、重点前置、适合移动端阅读。",
    updated_at: new Date(nowMs).toISOString(),
    sample_count: sampleCount,
  };
}

/** Compact prompt snippet describing the owner's learned reading/language style. */
export function formatStyleGuideForPrompt(profile) {
  if (!profile) {
    return "Style guide: Write in clear, restrained, natural Simplified Chinese (简体中文) with concise paragraphs and key takeaways first.";
  }
  const parts = [
    profile.tone && `Tone: ${profile.tone}`,
    profile.reading_preference && `Reading preference: ${profile.reading_preference}`,
    profile.vocabulary_notes && `Vocabulary: ${profile.vocabulary_notes}`,
    profile.formatting_rules && `Formatting: ${profile.formatting_rules}`,
    profile.summary && `Summary: ${profile.summary}`,
  ].filter(Boolean);
  return parts.length
    ? `Owner language style guide (adapt expression naturally without quoting private signals):\n- ${parts.join("\n- ")}`
    : "Style guide: Write in clear, restrained, natural Simplified Chinese (简体中文).";
}

/**
 * Distills sanitized chat + Senses signals into a compact, abstract style profile (no verbatim private quotes).
 * Falls back gracefully to a concise default Chinese style note if LLM key is missing or signals are empty.
 */
export async function analyzeStyleProfile(store, config, fetchImpl = globalThis.fetch, nowFn = Date.now) {
  const signals = store.recentStyleSignals(40);
  const sampleCount = typeof store.countStyleSignals === "function" ? store.countStyleSignals() : signals.length;
  const fallback = defaultStyleProfile(sampleCount, nowFn());

  if (signals.length === 0 || !config.llmBaseURL || !config.llmAPIKey) {
    store.setStyleProfile(fallback);
    return fallback;
  }

  try {
    const raw = await completeLLM(config, {
      system: [
        "You analyze sanitized user conversation and screen-reading snippets to derive a compact, abstract writing-style profile in Simplified Chinese (简体中文).",
        "STRICT PRIVACY RULE: Never include verbatim quotes, names, emails, URLs, credentials, or private facts from the snippets.",
        "Return JSON with string fields: {\"tone\":\"...\",\"reading_preference\":\"...\",\"vocabulary_notes\":\"...\",\"formatting_rules\":\"...\",\"summary\":\"...\"}.",
      ].join(" "),
      prompt: JSON.stringify({
        signal_count: sampleCount,
        signals: signals.map((s) => ({ source: s.source, text: s.text })),
      }),
      maxTokens: 700,
      temperature: 0.2,
    }, fetchImpl);

    const pick = (v, fb, max = 240) => (typeof v === "string" && v.trim() ? v.trim().slice(0, max) : fb);
    const profile = {
      tone: pick(raw.tone, fallback.tone, 200),
      reading_preference: pick(raw.reading_preference, fallback.reading_preference, 200),
      vocabulary_notes: pick(raw.vocabulary_notes, fallback.vocabulary_notes, 200),
      formatting_rules: pick(raw.formatting_rules, fallback.formatting_rules, 200),
      summary: pick(raw.summary, fallback.summary, 320),
      updated_at: new Date(nowFn()).toISOString(),
      sample_count: sampleCount,
    };
    store.setStyleProfile(profile);
    return profile;
  } catch {
    const existing = store.getStyleProfile();
    const out = existing || fallback;
    if (!existing) store.setStyleProfile(out);
    return out;
  }
}

/** Searches SearXNG JSON endpoint. */
export async function searchSearXNG(searxngURL, query, language = "zh-Hans", fetchImpl = globalThis.fetch) {
  const base = `${searxngURL.replace(/\/+$/, "")}/search`;
  const params = new URLSearchParams({
    q: query,
    format: "json",
    language: language.startsWith("zh") ? "zh-CN" : "en-US",
  });
  const res = await fetchImpl(`${base}?${params}`, {
    headers: { Accept: "application/json" },
    signal: AbortSignal.timeout(15_000),
  });
  if (!res.ok) throw new Error(`SearXNG HTTP ${res.status}`);
  const data = await res.json();
  const out = [];
  for (const row of data.results || []) {
    try {
      const safe = assertPublicHttpsURL(row.url);
      const heroURL =
        resolveSafeImageURL(row.img_src, safe.toString(), { skipNoiseTokens: true }) ||
        resolveSafeImageURL(row.thumbnail, safe.toString(), { skipNoiseTokens: true }) ||
        null;
      out.push({
        url: safe.toString(),
        canonical_url: canonicalizeURL(safe.toString()),
        title: String(row.title || "").trim().slice(0, 180),
        snippet: String(row.content || "").trim().slice(0, 320),
        site_name: safe.hostname.replace(/^www\./, ""),
        hero_url: heroURL,
      });
    } catch {
      // Skip non-HTTPS or internal URLs
    }
    if (out.length >= 12) break;
  }
  return out;
}

/** Fetches one public HTTPS page safely (SSRF-guarded, size-capped). */
export async function fetchPublicPage(rawURL, fetchImpl = globalThis.fetch) {
  const safe = assertPublicHttpsURL(rawURL);
  const res = await fetchImpl(safe.toString(), {
    headers: {
      "User-Agent": "Mozilla/5.0 (compatible; NivoFeedBot/1.0)",
      Accept: "text/html,application/xhtml+xml",
    },
    redirect: "manual",
    signal: AbortSignal.timeout(12_000),
  });
  if (res.status >= 300 && res.status < 400) {
    const loc = res.headers.get("location");
    if (!loc) throw new Error(`Redirect without location (${res.status})`);
    const next = new URL(loc, safe).toString();
    assertPublicHttpsURL(next);
    return fetchPublicPage(next, fetchImpl);
  }
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const html = (await res.text()).slice(0, 512_000);
  const extracted = extractReadablePage(html, "", safe.toString());
  if (extracted.text.length < 120) throw new Error("Page too short");
  return {
    url: safe.toString(),
    canonical_url: canonicalizeURL(safe.toString()),
    site_name: safe.hostname.replace(/^www\./, ""),
    ...extracted,
  };
}

/**
 * Watermark refill controller: keeps `queued >= highWater` (default 500) using a single-flight lock,
 * daily cap, 7-day URL dedup, and exponential failure backoff.
 */
export function createFeedWorker({ store, config, fetchImpl = globalThis.fetch, generateBatchFn = null, nowFn = Date.now }) {
  let active = null;
  let consecutiveFailures = 0;
  let backoffUntil = 0;

  async function defaultGenerateBatch(topics, count) {
    const activeTopics = topics.length ? topics.slice(0, 5) : [{ id: "t-default", name: "AI & Tech", keywords: ["AI agents", "developer tools"] }];
    const pickedQueries = activeTopics.slice(0, 3).map((t) => (t.keywords?.[0] || t.name));
    const candidates = [];
    for (const q of pickedQueries) {
      const hits = await searchSearXNG(config.searxngURL, q, config.feedLanguage || "zh-Hans", fetchImpl).catch(() => []);
      for (const hit of hits) {
        if (!store.hasSeenURL(hit.canonical_url, config.dedupDays || 7, nowFn())) {
          if (!candidates.some((c) => c.canonical_url === hit.canonical_url)) candidates.push(hit);
        }
        if (candidates.length >= count + 4) break;
      }
      if (candidates.length >= count + 4) break;
    }
    const pages = [];
    for (const hit of candidates) {
      if (pages.length >= count) break;
      try {
        const page = await fetchPublicPage(hit.url, fetchImpl);
        pages.push({
          ...page,
          hero_url: page.hero_url || hit.hero_url || null,
          ref: `E${pages.length + 1}`,
        });
      } catch {
        // Fallback to snippet only if LLM is missing? Skip unreadable pages to preserve evidence bar.
      }
    }
    if (pages.length === 0) return [];

    const styleProfile = store.getStyleProfile();
    const systemPrompt = [
      "Write concise Feed stories strictly grounded in the provided evidence pages.",
      "MANDATORY LANGUAGE: ALL `headline`, `lead`, `summary`, and `body` paragraphs MUST be written in natural Simplified Chinese (简体中文), even when source pages are in English or another language.",
      "Keep factual accuracy strictly aligned with the evidence pages; the original source title and URL are preserved by the server.",
      formatStyleGuideForPrompt(styleProfile),
      'Return JSON: {"stories":[{"ref":"E1","emoji":"📰","headline":"简体中文标题","lead":"简体中文导语","summary":"简体中文摘要","body":["简体中文正文段落1","简体中文正文段落2"],"source_kind":"news|guide|blog|article|analysis","topics":["..."]}]}',
    ].join("\n\n");

    // Evidence-grounded LLM authoring: model cites `ref` only; URL/title/site/date/hero_url come from `pages`.
    const authored = await completeLLM(config, {
      system: systemPrompt,
      maxTokens: 3200,
      prompt: JSON.stringify({
        language: "zh-Hans",
        style_profile: styleProfile || null,
        interests: activeTopics.map((t) => t.name),
        evidence: pages.map((p) => ({ ref: p.ref, title: p.title, site: p.site_name, excerpt: p.text.slice(0, 1200) })),
      }),
    }, fetchImpl);

    const byRef = new Map(pages.map((p) => [p.ref, p]));
    const out = [];
    for (const s of authored.stories || []) {
      const ev = byRef.get(s.ref);
      if (!ev) continue;
      const summaryText = String(s.summary || s.lead || ev.text.slice(0, 320)).slice(0, 600);
      const rawBody = Array.isArray(s.body) ? s.body : [];
      const bodyBlocks = rawBody
        .map((entry) => (typeof entry === "string" ? entry : entry?.text))
        .map((t) => String(t || "").trim())
        .filter(Boolean)
        .slice(0, 8)
        .map((text, idx) => ({ id: `b${idx + 1}`, kind: "paragraph", text }));
      const body = bodyBlocks.length
        ? bodyBlocks
        : [{ id: "b1", kind: "paragraph", text: summaryText }];
      out.push({
        url: ev.url,
        canonical_url: ev.canonical_url,
        title: ev.title,
        headline: String(s.headline || ev.title).slice(0, 120),
        lead: String(s.lead || summaryText).slice(0, 240),
        summary: summaryText,
        site_name: ev.site_name,
        source_kind: s.source_kind || "article",
        source_type: "web",
        published_at: ev.published_at,
        hero_url: ev.hero_url || null,
        topics: Array.isArray(s.topics) ? s.topics.slice(0, 3) : [],
        body,
        emoji: typeof s.emoji === "string" && s.emoji.length <= 8 ? s.emoji : "📰",
      });
    }
    return out;
  }

  const runBatch = generateBatchFn || defaultGenerateBatch;

  async function refillLoop() {
    const now = nowFn();
    if (now < backoffUntil) return { skipped: "backoff", queued: store.countQueued() };
    const highWater = Math.max(0, Number(config.highWater ?? 500));
    const chunk = Math.max(1, Number(config.refillChunk ?? 10));
    const maxDaily = Math.max(0, Number(config.maxDailyItems ?? 1000));
    let added = 0;
    let rounds = 0;
    const maxRounds = Math.ceil(highWater / chunk) + 4;

    while (store.countQueued() < highWater && rounds < maxRounds) {
      const today = store.dailyCount(nowFn());
      if (today >= maxDaily) {
        return { skipped: "daily_cap", added, queued: store.countQueued(), daily: today };
      }
      const need = Math.min(chunk, highWater - store.countQueued(), maxDaily - today);
      if (need <= 0) break;
      rounds += 1;
      try {
        const topics = store.listTopics();
        const items = await runBatch(topics, need);
        let roundAdded = 0;
        for (const item of items) {
          if (store.insertFeedItem(item, nowFn())) roundAdded += 1;
        }
        added += roundAdded;
        if (roundAdded > 0) {
          store.incrementDailyCount(roundAdded, nowFn());
          consecutiveFailures = 0;
        } else {
          consecutiveFailures += 1;
          backoffUntil = nowFn() + Math.min(60, 5 * 2 ** (consecutiveFailures - 1)) * 60_000;
          break;
        }
      } catch (err) {
        consecutiveFailures += 1;
        backoffUntil = nowFn() + Math.min(60, 5 * 2 ** (consecutiveFailures - 1)) * 60_000;
        return { error: err.message, added, queued: store.countQueued() };
      }
    }
    store.setMeta("last_refill_at", String(nowFn()));
    return { ok: true, added, queued: store.countQueued() };
  }

  return {
    refillIfNeeded() {
      if (active) return active;
      active = refillLoop().finally(() => { active = null; });
      return active;
    },
    isRunning: () => Boolean(active),
    state: () => ({
      running: Boolean(active),
      queued: store.countQueued(),
      high_water: Math.max(0, Number(config.highWater ?? 500)),
      daily_generated: store.dailyCount(nowFn()),
      max_daily: Math.max(0, Number(config.maxDailyItems ?? 1000)),
      consecutive_failures: consecutiveFailures,
      backoff_until: backoffUntil > nowFn() ? new Date(backoffUntil).toISOString() : null,
    }),
  };
}
