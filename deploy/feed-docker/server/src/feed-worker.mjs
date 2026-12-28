import { assertPublicHttpsURL, canonicalizeURL, resolveSafeImageURL } from "./security.mjs";

const DEFAULT_FALLBACK_TOPICS = [
  { id: "t-ai", name: "AI与大模型", keywords: ["AI agents", "大模型 开源", "LLM inference"] },
  { id: "t-dev", name: "开发与工具", keywords: ["developer tools", "SwiftUI iOS", "开源 工具"] },
  { id: "t-tech", name: "科技与硬件", keywords: ["科技新闻 最新", "Apple Mac iPhone", "AI 硬件"] },
  { id: "t-sci", name: "科学与效率", keywords: ["科学 突破 最新", "效率工具 工作流", "robotics news"] },
  { id: "t-prod", name: "设计与产品", keywords: ["product design UI", "独立开发 案例", "open source release"] },
];

const QUERY_PAGE_CYCLE = 4;
const AUTHOR_SUB_BATCH_SIZE = 5;

/** Redacts secret-looking tokens and truncates error text before exposing via unauthenticated /health. */
export function redactErrorMessage(raw, maxLen = 160) {
  const cleaned = String(raw || "")
    .replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/gi, "Bearer [redacted]")
    .replace(/\bsk-[A-Za-z0-9_-]{8,}\b/g, "sk-[redacted]")
    .replace(/\b(api[_-]?key|token|secret|password)\s*[:=]\s*[^\s,;]+/gi, "$1=[redacted]")
    .replace(/([?&](?:key|token|api_key|access_token)=)[^&\s]+/gi, "$1[redacted]")
    .replace(/\s+/g, " ")
    .trim();
  return cleaned ? cleaned.slice(0, maxLen) : null;
}

/** Lightweight OpenAI-compatible chat completion helper. */
export async function completeLLM(config, { system, prompt, maxTokens = 4096, temperature = 0.3 }, fetchImpl = globalThis.fetch) {
  if (!config.llmBaseURL || !config.llmAPIKey) {
    throw new Error("LLM_API_KEY not configured");
  }
  const url = `${config.llmBaseURL.replace(/\/+$/, "")}/chat/completions`;
  const baseBody = {
    model: config.llmModel || "gpt-4o-mini",
    temperature,
    max_tokens: maxTokens,
    messages: [
      { role: "system", content: system },
      { role: "user", content: prompt },
    ],
  };

  async function requestLLM(useJSONFormat) {
    const body = useJSONFormat ? { ...baseBody, response_format: { type: "json_object" } } : baseBody;
    return fetchImpl(url, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${config.llmAPIKey}`,
      },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(config.llmTimeoutMs || 90_000),
    });
  }

  let res = await requestLLM(true);
  if (!res.ok) {
    const errText = await res.text().catch(() => "");
    if (res.status === 400 && /response_format/i.test(errText)) {
      res = await requestLLM(false);
      if (!res.ok) {
        const retryText = await res.text().catch(() => "");
        throw new Error(`LLM HTTP ${res.status}: ${retryText.slice(0, 200)}`);
      }
    } else {
      throw new Error(`LLM HTTP ${res.status}: ${errText.slice(0, 200)}`);
    }
  }
  const data = await res.json();
  const choice = data?.choices?.[0];
  const finishReason = choice?.finish_reason || "";
  const content = typeof choice?.message?.content === "string" ? choice.message.content.trim() : "";
  if (!content) {
    if (finishReason === "length") {
      throw new Error("LLM truncated by max_tokens (reasoning model budget exhausted)");
    }
    throw new Error(`Empty LLM response (finish_reason=${finishReason || "unknown"})`);
  }
  return parseLLMJSON(content, finishReason);
}

function stripCodeFence(text) {
  const trimmed = String(text).trim();
  const exact = /^```(?:json)?\s*([\s\S]*?)\s*```$/i.exec(trimmed);
  if (exact) return exact[1].trim();
  const embedded = /```(?:json)?\s*([\s\S]*?)\s*```/i.exec(trimmed);
  return embedded ? embedded[1].trim() : trimmed;
}

function parseLLMJSON(text, finishReason = "") {
  const stripped = stripCodeFence(text);
  try {
    return JSON.parse(stripped);
  } catch (err) {
    const start = stripped.indexOf("{");
    const end = stripped.lastIndexOf("}");
    if (start !== -1 && end > start) {
      try {
        return JSON.parse(stripped.slice(start, end + 1));
      } catch {
        // Fall through to structured error below.
      }
    }
    if (finishReason === "length") {
      throw new Error("LLM JSON truncated by max_tokens (reasoning model budget exhausted)");
    }
    throw new Error(`Invalid LLM JSON: ${err.message}`);
  }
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
      maxTokens: 2500,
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

/** Searches SearXNG JSON endpoint with optional pagination. */
export async function searchSearXNG(searxngURL, query, language = "zh-Hans", fetchImpl = globalThis.fetch, pageno = 1) {
  const base = `${searxngURL.replace(/\/+$/, "")}/search`;
  const page = Math.max(1, Math.floor(Number(pageno) || 1));
  const params = new URLSearchParams({
    q: query,
    format: "json",
    language: language.startsWith("zh") ? "zh-CN" : "en-US",
    pageno: String(page),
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
    if (out.length >= 20) break;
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
  let lastError = null;
  let queryCursor = 0;
  let lastEmptyReason = null;

  function buildSearchQueries(topics) {
    const merged = topics.length ? [...topics.slice(0, 8)] : [];
    const seen = new Set();
    const queries = [];
    const addQuery = (q) => {
      const clean = String(q || "").trim();
      if (!clean) return;
      const key = clean.toLowerCase();
      if (seen.has(key)) return;
      seen.add(key);
      queries.push(clean);
    };
    for (const t of merged) {
      if (Array.isArray(t.keywords)) {
        for (const kw of t.keywords) addQuery(kw);
      }
      addQuery(t.name);
    }
    if (queries.length < 6) {
      for (const t of DEFAULT_FALLBACK_TOPICS) {
        for (const kw of t.keywords) addQuery(kw);
      }
    }
    return queries;
  }

  async function authorPagesChunk(pages, activeTopics, styleProfile, systemPrompt) {
    const maxTokens = Math.max(4096, Number(config.llmMaxTokens || 6000));
    const authored = await completeLLM(config, {
      system: systemPrompt,
      maxTokens,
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

  async function defaultGenerateBatch(topics, count) {
    lastEmptyReason = null;
    const activeTopics = topics.length ? topics.slice(0, 8) : DEFAULT_FALLBACK_TOPICS;
    const queryPool = buildSearchQueries(topics);
    const totalSlots = Math.max(1, queryPool.length * QUERY_PAGE_CYCLE);
    const maxSearchCalls = Math.min(6, totalSlots);
    const candidates = [];
    const seenCandidates = new Set();

    for (let attempt = 0; attempt < maxSearchCalls; attempt += 1) {
      const slot = (queryCursor + attempt) % totalSlots;
      const q = queryPool[slot % queryPool.length];
      const pageno = Math.floor(slot / queryPool.length) + 1;
      const hits = await searchSearXNG(config.searxngURL, q, config.feedLanguage || "zh-Hans", fetchImpl, pageno).catch((err) => {
        console.warn(`[refill] searxng failed for "${q}" p${pageno}: ${redactErrorMessage(err?.message || err)}`);
        return [];
      });
      let freshInCall = 0;
      for (const hit of hits) {
        if (seenCandidates.has(hit.canonical_url)) continue;
        if (!store.hasSeenURL(hit.canonical_url, config.dedupDays || 7, nowFn())) {
          seenCandidates.add(hit.canonical_url);
          candidates.push(hit);
          freshInCall += 1;
        }
        if (candidates.length >= count + 6) break;
      }
      if (candidates.length >= count + 6) {
        queryCursor = (slot + 1) % totalSlots;
        break;
      }
      if (freshInCall === 0 && candidates.length >= count) {
        queryCursor = (slot + 1) % totalSlots;
        break;
      }
      if (attempt === maxSearchCalls - 1) {
        queryCursor = (slot + 1) % totalSlots;
      }
    }

    if (candidates.length === 0) {
      lastEmptyReason = "no_unseen_candidates";
      console.warn("[refill] no unseen candidates found across search pool");
      return [];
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
        // Skip unreadable pages to preserve evidence bar.
      }
    }
    if (pages.length === 0) {
      lastEmptyReason = "no_readable_pages";
      console.warn(`[refill] 0/${candidates.length} candidate pages readable`);
      return [];
    }

    const styleProfile = store.getStyleProfile();
    const systemPrompt = [
      "Write concise Feed stories strictly grounded in the provided evidence pages.",
      "MANDATORY LANGUAGE: ALL `headline`, `lead`, `summary`, and `body` paragraphs MUST be written in natural Simplified Chinese (简体中文), even when source pages are in English or another language.",
      "Keep factual accuracy strictly aligned with the evidence pages; the original source title and URL are preserved by the server.",
      formatStyleGuideForPrompt(styleProfile),
      'Return JSON: {"stories":[{"ref":"E1","emoji":"📰","headline":"简体中文标题","lead":"简体中文导语","summary":"简体中文摘要","body":["简体中文正文段落1","简体中文正文段落2"],"source_kind":"news|guide|blog|article|analysis","topics":["..."]}]}',
    ].join("\n\n");

    // Evidence-grounded LLM authoring in small sub-batches so reasoning models never truncate mid-array.
    const out = [];
    let firstErr = null;
    for (let i = 0; i < pages.length; i += AUTHOR_SUB_BATCH_SIZE) {
      const slice = pages.slice(i, i + AUTHOR_SUB_BATCH_SIZE);
      try {
        const stories = await authorPagesChunk(slice, activeTopics, styleProfile, systemPrompt);
        out.push(...stories);
      } catch (err) {
        if (!firstErr) firstErr = err;
        console.error(`[refill] author sub-batch failed (${slice.length} pages):`, err?.message || err);
      }
    }
    if (out.length === 0) {
      if (firstErr) throw firstErr;
      lastEmptyReason = "llm_returned_zero_stories";
      console.warn(`[refill] LLM returned 0 valid stories for ${pages.length} pages`);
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
        lastEmptyReason = null;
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
          lastError = null;
          console.log(`[refill] round ${rounds}: added ${roundAdded}/${need} (queued ${store.countQueued()}/${highWater})`);
        } else if (lastEmptyReason === "no_unseen_candidates") {
          lastError = "no_unseen_candidates";
          backoffUntil = nowFn() + 5 * 60_000;
          console.warn(`[refill] round ${rounds}: no unseen candidates; gentle 5m wait (queued ${store.countQueued()}/${highWater})`);
          break;
        } else {
          const reason = lastEmptyReason || "round returned 0 items";
          consecutiveFailures += 1;
          lastError = redactErrorMessage(reason);
          backoffUntil = nowFn() + Math.min(30, 2 * 2 ** (consecutiveFailures - 1)) * 60_000;
          console.warn(`[refill] round ${rounds}: added 0/${need} (${lastError}); backoff until ${new Date(backoffUntil).toISOString()}`);
          break;
        }
      } catch (err) {
        consecutiveFailures += 1;
        lastError = redactErrorMessage(err?.message || String(err));
        backoffUntil = nowFn() + Math.min(30, 2 * 2 ** (consecutiveFailures - 1)) * 60_000;
        console.error(`[refill] round ${rounds} error (backoff until ${new Date(backoffUntil).toISOString()}):`, err);
        return { error: lastError, added, queued: store.countQueued() };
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
      last_error: lastError,
    }),
  };
}
