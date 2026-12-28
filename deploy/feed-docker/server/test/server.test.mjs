import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { createApp, loadConfig } from "../src/server.mjs";
import { analyzeStyleProfile, completeLLM, createFeedWorker, extractReadablePage, redactErrorMessage, searchSearXNG } from "../src/feed-worker.mjs";
import { assertPublicHttpsURL, decryptSecret, encryptSecret, normalizeEncryptionKey, sanitizeSummaryLine } from "../src/security.mjs";
import { createNotifier } from "../src/notifier.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DEPLOY_DIR = path.resolve(__dirname, "../..");

function makeTempDir() {
  return fs.mkdtempSync(path.join(os.tmpdir(), "nivo-feed-test-"));
}

async function startTestApp(opts = {}) {
  const dataDir = makeTempDir();
  const config = {
    port: 0,
    dataDir,
    apiToken: "test-secret-token",
    encryptionKey: "a".repeat(64),
    searxngURL: "http://searxng.invalid",
    llmBaseURL: "https://llm.invalid/v1",
    llmAPIKey: "test-llm-key",
    llmModel: "test-model",
    highWater: opts.highWater ?? 500,
    pullBatch: 25,
    refillChunk: opts.refillChunk ?? 10,
    maxDailyItems: opts.maxDailyItems ?? 1000,
    dedupDays: 7,
    expireHours: 72,
    feedLanguage: "zh-Hans",
    approvalTTLSec: 600,
    barkServerURL: "http://bark.invalid:8080",
    barkDeviceKey: "devkey",
    barkMinimalPrivacy: false,
  };
  let seq = 0;
  const generateBatchFn = opts.generateBatchFn || (async (_topics, need) => {
    const out = [];
    for (let i = 0; i < need; i += 1) {
      seq += 1;
      out.push({
        url: `https://news.example.com/story-${seq}`,
        canonical_url: `https://news.example.com/story-${seq}`,
        title: `Story ${seq}`,
        headline: `Headline ${seq}`,
        lead: `Lead for story ${seq}`,
        summary: `Summary for story ${seq}`,
        site_name: "news.example.com",
        source_kind: "news",
        source_type: "web",
        topics: ["AI"],
        body: [{ id: "b1", kind: "paragraph", text: `Body ${seq}` }],
      });
    }
    return out;
  });

  const notifications = [];
  const notifier = opts.notifier || {
    async notify(msg) {
      notifications.push(msg);
      return [{ channel: "bark", ok: true }];
    },
  };

  const app = createApp(config, {
    generateBatchFn,
    notifier,
    fetchImpl: opts.fetchImpl,
    mcpCallFn: opts.mcpCallFn,
    triageFn: opts.triageFn,
    analyzeStyleFn: opts.analyzeStyleFn,
  });
  await new Promise((resolve) => app.server.listen(0, "127.0.0.1", resolve));
  const { port } = app.server.address();
  const base = `http://127.0.0.1:${port}`;

  async function req(method, urlPath, body, token = "test-secret-token") {
    const headers = { "Content-Type": "application/json" };
    if (token) headers.Authorization = `Bearer ${token}`;
    const res = await fetch(`${base}${urlPath}`, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: res.status, json: await res.json() };
  }

  return {
    app,
    base,
    req,
    notifications,
    async close() {
      await new Promise((resolve) => app.server.close(resolve));
      fs.rmSync(dataDir, { recursive: true, force: true });
    },
  };
}

test("SSRF guard blocks internal/private/non-HTTPS URLs and allows public HTTPS", () => {
  assert.ok(assertPublicHttpsURL("https://example.com/article"));
  for (const bad of [
    "http://example.com/article",
    "https://localhost/api",
    "https://127.0.0.1/admin",
    "https://10.0.0.5/secret",
    "https://192.168.1.1/router",
    "https://169.254.169.254/latest/meta-data/",
    "https://100.64.0.1/tailnet",
    "https://user:pass@example.com/",
    "https://host.internal/x",
  ]) {
    assert.throws(() => assertPublicHttpsURL(bad), `expected block for ${bad}`);
  }
});

test("AES-256-GCM secret encryption round-trips cleanly", () => {
  const key = normalizeEncryptionKey("b".repeat(64));
  const enc = encryptSecret({ access_token: "tok_123", refresh_token: "ref_456" }, key);
  assert.ok(!enc.includes("tok_123"));
  const dec = decryptSecret(enc, key);
  assert.deepEqual(dec, { access_token: "tok_123", refresh_token: "ref_456" });
});

test("auth rejects missing or invalid bearer tokens while /health stays open", async () => {
  const t = await startTestApp();
  try {
    const h = await t.req("GET", "/health", undefined, null);
    assert.equal(h.status, 200);
    assert.equal(h.json.ok, true);
    assert.equal(h.json.high_water, 500);
    assert.equal(h.json.style_ready, false);

    const noAuth = await t.req("GET", "/feed/pull", undefined, null);
    assert.equal(noAuth.status, 401);

    const badAuth = await t.req("GET", "/feed/pull", undefined, "wrong");
    assert.equal(badAuth.status, 401);
  } finally {
    await t.close();
  }
});

test("500/25 watermark defaults and pool refill cleanly after pull + ACK", async () => {
  const defaults = loadConfig({});
  assert.equal(defaults.highWater, 500);
  assert.equal(defaults.pullBatch, 25);
  assert.equal(defaults.refillChunk, 10);
  assert.equal(defaults.maxDailyItems, 1000);

  const t = await startTestApp();
  try {
    const trig = await t.req("POST", "/admin/trigger", { action: "refill" });
    assert.equal(trig.status, 200);
    assert.equal(trig.json.refill.queued, 500);
    assert.equal(trig.json.refill.added, 500);

    // Pull first 25
    const p1 = await t.req("POST", "/feed/pull", { limit: 25, reason: "open" });
    assert.equal(p1.status, 200);
    assert.equal(p1.json.items.length, 25);
    assert.equal(p1.json.queued_remaining, 475);
    assert.equal(p1.json.high_water, 500);

    // ACK first 25 -> marks delivered and asynchronously refills back to 500
    const ack1 = await t.req("POST", "/feed/ack", { item_ids: p1.json.items.map((x) => x.id) });
    assert.equal(ack1.status, 200);
    assert.equal(ack1.json.acked, 25);

    // Wait briefly for microtask refill loop to top back up to 500
    await new Promise((r) => setTimeout(r, 120));
    await t.app.worker.refillIfNeeded();
    assert.equal(t.app.store.countQueued(), 500);
    assert.equal(t.app.store.dailyCount(), 525);

    // Pull next 25 -> completely disjoint fresh stories
    const p2 = await t.req("POST", "/feed/pull", { limit: 25, reason: "paginate" });
    assert.equal(p2.json.items.length, 25);
    const ids1 = new Set(p1.json.items.map((x) => x.id));
    for (const item of p2.json.items) {
      assert.ok(!ids1.has(item.id), `duplicate item returned: ${item.id}`);
    }
  } finally {
    await t.close();
  }
});

test("daily generation cap prevents runaway refill", async () => {
  const t = await startTestApp({ maxDailyItems: 15 });
  try {
    const trig = await t.req("POST", "/admin/trigger", { action: "refill" });
    assert.equal(trig.json.refill.skipped, "daily_cap");
    assert.equal(t.app.store.countQueued(), 15);
  } finally {
    await t.close();
  }
});

test("Senses events redact secrets and DELETE /interests/senses preserves owner topics", async () => {
  assert.equal(sanitizeSummaryLine("验证码是 123456"), null);
  assert.equal(sanitizeSummaryLine("password=mysecret"), null);
  assert.equal(sanitizeSummaryLine("SwiftUI Liquid Glass design"), "SwiftUI Liquid Glass design");

  const t = await startTestApp();
  try {
    await t.req("POST", "/interests", { name: "Space", keywords: ["rockets"], origin: "owner" });
    const ev = await t.req("POST", "/senses/events", {
      events: [
        { summary: "SwiftUI Liquid Glass design", app_category: "developer" },
        { summary: "My OTP verification code is 884211", app_category: "messages" },
      ],
    });
    assert.equal(ev.json.accepted, 1);

    const before = await t.req("GET", "/interests");
    assert.equal(before.json.topics.length, 2);

    const cleared = await t.req("DELETE", "/interests/senses");
    assert.equal(cleared.json.topics_deleted, 1);

    const after = await t.req("GET", "/interests");
    assert.equal(after.json.topics.length, 1);
    assert.equal(after.json.topics[0].name, "Space");
  } finally {
    await t.close();
  }
});

test("extractReadablePage and searchSearXNG resolve valid HTTPS hero images and reject unsafe/noise assets", async () => {
  const baseURL = "https://news.example.com/articles/demo";

  const ogPage = extractReadablePage(
    `<html><head>
      <meta property="og:image" content="https://cdn.example.com/og-hero.jpg?w=1200&amp;q=85">
      <meta name="twitter:image" content="https://cdn.example.com/tw-hero.jpg">
    </head><body><p>A sufficiently long article body paragraph for extraction.</p></body></html>`,
    "Fallback",
    baseURL
  );
  assert.equal(ogPage.hero_url, "https://cdn.example.com/og-hero.jpg?w=1200&q=85");

  const twPage = extractReadablePage(
    `<html><head>
      <meta content="http://insecure.example.com/bad.jpg" property="og:image">
      <meta content="https://127.0.0.1/private.jpg" property="og:image:secure_url">
      <meta content="/assets/twitter-card.webp" name="twitter:image">
    </head><body><p>Body text long enough to extract cleanly from the HTML page.</p></body></html>`,
    "Fallback",
    baseURL
  );
  assert.equal(twPage.hero_url, "https://news.example.com/assets/twitter-card.webp");

  const imgFallbackPage = extractReadablePage(
    `<html><body>
      <img src="data:image/png;base64,iVBORw0KGgo=">
      <img src="/static/hero.svg?v=2">
      <img src="https://cdn.example.com/tracker/1x1.gif">
      <img src="https://cdn.example.com/assets/pixel.png">
      <img src="https://cdn.example.com/assets/spacer.gif">
      <img src="https://cdn.example.com/assets/site-logo.png">
      <img src="https://cdn.example.com/assets/icon-32.png">
      <img src="https://cdn.example.com/users/avatar_42.jpg">
      <img src="https://169.254.169.254/latest/meta-data/img.png">
      <img src="https://192.168.1.10/cam.jpg">
      <img src="/tiny.png" width="1" height="1">
      <img src="../media/cover-story.jpg" width="1200" height="630">
    </body></html>`,
    "Fallback",
    baseURL
  );
  assert.equal(imgFallbackPage.hero_url, "https://news.example.com/media/cover-story.jpg");

  const onlyNoisePage = extractReadablePage(
    `<html><head><meta property="og:image" content="https://cdn.example.com/card.svg?size=lg"></head>
     <body><img src="/images/pixel.png"><img src="https://cdn.example.com/a/logo.webp"></body></html>`,
    "Fallback",
    baseURL
  );
  assert.equal(onlyNoisePage.hero_url, null);

  const hits = await searchSearXNG(
    "http://searxng.invalid",
    "AI",
    "zh-Hans",
    async () =>
      new Response(JSON.stringify({
        results: [
          {
            url: "https://news.example.com/post-1",
            title: "Post 1",
            content: "Snippet 1",
            img_src: "https://cdn.example.com/bad.svg?v=1",
            thumbnail: "https://cdn.example.com/thumbs/post-1.jpg",
          },
          {
            url: "https://news.example.com/post-2",
            title: "Post 2",
            content: "Snippet 2",
            img_src: "http://cdn.example.com/insecure.jpg",
            thumbnail: "https://127.0.0.1/ssrf.png",
          },
        ],
      }), { status: 200 })
  );
  assert.equal(hits[0].hero_url, "https://cdn.example.com/thumbs/post-1.jpg");
  assert.equal(hits[1].hero_url, null);
});

test("style signals redact secrets, trigger refresh, clear cleanly, and Senses syncs style signals", async () => {
  let analyzeCalls = 0;
  const t = await startTestApp({
    analyzeStyleFn: async () => {
      analyzeCalls += 1;
      const profile = {
        tone: "简洁克制、自然专业",
        reading_preference: "结论先行，保留关键数据",
        vocabulary_notes: "简体中文为主，保留必要英文专有名词",
        formatting_rules: "短段落，不堆砌修辞",
        summary: "偏好简短直白的科技简报风格。",
        updated_at: new Date().toISOString(),
        sample_count: 3,
      };
      t.app.store.setStyleProfile(profile);
      return profile;
    },
  });
  try {
    // First signal with missing profile triggers initial refresh
    const s1 = await t.req("POST", "/style/signals", {
      signals: [
        { source: "chat", text: "帮我总结一下今天的重点，尽量短一点" },
        { source: "chat", text: "My api_key is sk-1234567890abcdefghijklmnop" },
        { source: "invalid", text: "should be ignored" },
      ],
    });
    assert.equal(s1.status, 200);
    assert.equal(s1.json.accepted, 1);
    assert.equal(s1.json.refresh_scheduled, true);

    await new Promise((r) => setTimeout(r, 40));
    assert.equal(analyzeCalls, 1);

    const h = await t.req("GET", "/health", undefined, null);
    assert.equal(h.json.style_ready, true);

    // Next 2 new signals do not trigger refresh yet; 3rd triggers refresh
    const s2 = await t.req("POST", "/style/signals", {
      signals: [
        { source: "chat", text: "结论放最前面，少说废话" },
        { source: "chat", text: "结论放最前面，少说废话" }, // duplicate
      ],
    });
    assert.equal(s2.json.accepted, 1);
    assert.equal(s2.json.refresh_scheduled, false);

    const s3 = await t.req("POST", "/senses/events", {
      events: [{ summary: "Reading Swift concurrency benchmarks", app_category: "developer" }],
    });
    assert.equal(s3.json.accepted, 1);

    const s4 = await t.req("POST", "/style/signals", {
      signals: [{ source: "chat", text: "多给点具体数字和背景" }],
    });
    assert.equal(s4.json.accepted, 1);
    assert.equal(s4.json.refresh_scheduled, true);

    await new Promise((r) => setTimeout(r, 40));
    assert.equal(analyzeCalls, 2);

    const prof = await t.req("GET", "/style/profile");
    assert.equal(prof.status, 200);
    assert.equal(prof.json.signal_count, 4);
    assert.equal(prof.json.profile.tone, "简洁克制、自然专业");

    // DELETE /interests/senses removes senses style signals while keeping chat signals
    const clearedSenses = await t.req("DELETE", "/interests/senses");
    assert.equal(clearedSenses.json.style_signals_deleted, 1);
    const afterSenses = await t.req("GET", "/style/profile");
    assert.equal(afterSenses.json.signal_count, 3);

    // DELETE /style/profile clears all signals and profile
    const clearedStyle = await t.req("DELETE", "/style/profile");
    assert.equal(clearedStyle.json.signals_deleted, 3);
    assert.equal(clearedStyle.json.profile_cleared, true);
    const afterClear = await t.req("GET", "/style/profile");
    assert.equal(afterClear.json.signal_count, 0);
    assert.equal(afterClear.json.profile, null);
  } finally {
    await t.close();
  }
});

test("feed authoring and connector triage enforce Simplified Chinese, inject style_profile, and preserve hero_url", async () => {
  const capturedLLM = [];
  const longEnglishBody = "Engineers released a major update to open-source inference runtimes today, reducing memory usage significantly across mobile devices and laptops. ".repeat(3);

  const mockFetch = async (url, opts) => {
    const u = String(url);
    if (u.startsWith("http://searxng.invalid/search")) {
      return new Response(JSON.stringify({
        results: [{
          url: "https://news.example.com/en-article",
          title: "Original English Article Title",
          content: "English snippet",
          thumbnail: "https://cdn.example.com/searx-thumb.jpg",
        }],
      }), { status: 200 });
    }
    if (u === "https://news.example.com/en-article") {
      return new Response(`<html><head><title>Original English Article Title</title></head><body><p>${longEnglishBody}</p></body></html>`, { status: 200 });
    }
    if (u === "https://llm.invalid/v1/chat/completions") {
      const payload = JSON.parse(opts.body);
      capturedLLM.push(payload);
      const sys = payload.messages[0].content;
      if (sys.includes("autonomous read-only inspector")) {
        return new Response(JSON.stringify({
          choices: [{ message: { content: JSON.stringify({ calls: [{ name: "list_unread", arguments: {} }] }) } }],
        }), { status: 200 });
      }
      if (sys.includes("Triage new connector updates")) {
        return new Response(JSON.stringify({
          choices: [{
            message: {
              content: JSON.stringify({
                feed_items: [{
                  id: "c1",
                  headline: "连接器中文摘要标题",
                  lead: "连接器中文导语",
                  summary: "连接器中文摘要内容",
                  url: "https://mail.example.com/thread/1",
                  image_url: "https://cdn.example.com/conn-hero.webp",
                }],
                alerts: [{
                  dedup_key: "a1",
                  title: "连接器重要提醒",
                  text: "请尽快查看服务器证书续期状态。",
                  summary: "证书即将续期",
                }],
                next_cursor: { v: 2 },
              }),
            },
          }],
        }), { status: 200 });
      }
      return new Response(JSON.stringify({
        choices: [{
          message: {
            content: JSON.stringify({
              stories: [{
                ref: "E1",
                emoji: "🧠",
                headline: "开源推理引擎大幅降低内存占用",
                lead: "新版运行时在移动与笔记本端显著降低内存开销。",
                summary: "工程师发布开源推理运行时更新，明显减少设备内存使用。",
                body: ["第一段简体中文正文。", "第二段简体中文正文。"],
                source_kind: "news",
                topics: ["AI"],
              }],
            }),
          },
        }],
      }), { status: 200 });
    }
    throw new Error(`Unexpected fetch: ${u}`);
  };

  const t = await startTestApp({
    highWater: 1,
    refillChunk: 1,
    fetchImpl: mockFetch,
    mcpCallFn: async (_row, method) => {
      if (method === "tools/list") {
        return { tools: [{ name: "list_unread", description: "List items", annotations: { readOnlyHint: true } }] };
      }
      return { content: [{ type: "text", text: "Server cert renews in 3 days; image https://cdn.example.com/conn-hero.webp" }] };
    },
  });

  try {
    // Seed style profile (also tests fallback when LLM key is absent separately below)
    t.app.store.setStyleProfile({
      tone: "直接犀利",
      reading_preference: "先说数字和结论",
      vocabulary_notes: "简体中文",
      formatting_rules: "两三句一段",
      summary: "偏好高效简报风格。",
      updated_at: new Date().toISOString(),
      sample_count: 5,
    });

    const worker = createFeedWorker({
      store: t.app.store,
      config: {
        searxngURL: "http://searxng.invalid",
        llmBaseURL: "https://llm.invalid/v1",
        llmAPIKey: "test-key",
        llmModel: "test-model",
        highWater: 1,
        refillChunk: 1,
        maxDailyItems: 10,
        dedupDays: 7,
        feedLanguage: "zh-Hans",
      },
      fetchImpl: mockFetch,
    });
    const refill = await worker.refillIfNeeded();
    assert.equal(refill.added, 1);

    const feedPrompt = capturedLLM[0];
    assert.match(feedPrompt.messages[0].content, /Simplified Chinese|简体中文/);
    assert.match(feedPrompt.messages[0].content, /直接犀利/);
    assert.match(feedPrompt.messages[1].content, /"style_profile"/);

    const pulled = await t.req("POST", "/feed/pull", { limit: 10 });
    assert.equal(pulled.json.items.length, 1);
    assert.equal(pulled.json.items[0].title, "Original English Article Title");
    assert.equal(pulled.json.items[0].url, "https://news.example.com/en-article");
    assert.equal(pulled.json.items[0].headline, "开源推理引擎大幅降低内存占用");
    assert.equal(pulled.json.items[0].hero_url, "https://cdn.example.com/searx-thumb.jpg");
    assert.equal(pulled.json.items[0].body[0].text, "第一段简体中文正文。");

    // Connector patrol uses defaultTriage -> Chinese prompt + style_profile + hero_url passthrough
    const conn = await t.req("POST", "/connectors", {
      name: "OpsMail",
      url: "https://mcp.example.com/ops",
      sign_type: "token",
      secrets: { token: "tok" },
    });
    await t.req("POST", `/connectors/${conn.json.id}/refresh`);
    const patrol = await t.req("POST", "/admin/trigger", { action: "patrol" });
    assert.equal(patrol.json.patrol[0].feed_added, 1);
    assert.equal(patrol.json.patrol[0].alerts_sent, 1);

    const triagePrompt = capturedLLM.find((p) => p.messages[0].content.includes("Triage new connector updates"));
    assert.ok(triagePrompt);
    assert.match(triagePrompt.messages[0].content, /Simplified Chinese|简体中文/);
    assert.match(triagePrompt.messages[0].content, /直接犀利/);
    assert.match(triagePrompt.messages[1].content, /"style_profile"/);

    const pulled2 = await t.req("POST", "/feed/pull", { limit: 10 });
    const connItem = pulled2.json.items.find((x) => x.source_type === "connector");
    assert.ok(connItem);
    assert.equal(connItem.hero_url, "https://cdn.example.com/conn-hero.webp");

    // Fallback style profile when LLM key is missing
    const fb = await analyzeStyleProfile(t.app.store, { llmBaseURL: "", llmAPIKey: "" });
    assert.ok(fb.tone && fb.summary && fb.updated_at);
  } finally {
    await t.close();
  }
});

test("install.sh passes bash -n and installers list all deploy/feed-docker files", () => {
  const installSh = path.join(DEPLOY_DIR, "install.sh");
  const installPs1 = path.join(DEPLOY_DIR, "install.ps1");
  execFileSync("bash", ["-n", installSh]);

  const shText = fs.readFileSync(installSh, "utf8");
  const ps1Text = fs.readFileSync(installPs1, "utf8");
  const envText = fs.readFileSync(path.join(DEPLOY_DIR, ".env.example"), "utf8");
  for (const text of [shText, ps1Text, envText]) {
    assert.match(text, /FEED_HIGH_WATER=500/);
    assert.match(text, /FEED_MAX_DAILY_ITEMS=1000/);
    assert.match(text, /FEED_REFILL_CHUNK=10/);
  }

  const allFiles = [];
  function walk(dir) {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      if (entry.name === "data" || entry.name === "node_modules" || entry.name === ".DS_Store") continue;
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) walk(full);
      else allFiles.push(path.relative(DEPLOY_DIR, full).split(path.sep).join("/"));
    }
  }
  walk(DEPLOY_DIR);
  for (const rel of allFiles) {
    assert.ok(shText.includes(`"${rel}"`), `install.sh missing ${rel}`);
    assert.ok(ps1Text.includes(`"${rel}"`), `install.ps1 missing ${rel}`);
  }
});

test("server-hosted connector proxy enforces one-time approvals and autonomous patrol emits Feed + Main Chat alert", async () => {
  const executed = [];
  const t = await startTestApp({
    mcpCallFn: async (_row, method, params) => {
      if (method === "tools/list") {
        return {
          tools: [
            { name: "list_unread", description: "Read unread emails", annotations: { readOnlyHint: true } },
            { name: "send_reply", description: "Send email reply", annotations: { readOnlyHint: false } },
          ],
        };
      }
      executed.push({ method, params });
      return { content: [{ type: "text", text: `ran:${params.name}` }], isError: false };
    },
    triageFn: async () => ({
      feed_items: [{ id: "mail-digest-1", headline: "今日 5 封新邮件", summary: "包含 2 封 GitHub 通知与 1 封账单提醒。" }],
      alerts: [{ dedup_key: "urgent-bill-1", title: "Gmail 重要提醒", text: "域名将于 3 天后到期，建议立即处理。", summary: "域名即将到期" }],
      next_cursor: { last_id: "m100" },
    }),
  });

  try {
    const added = await t.req("POST", "/connectors", {
      name: "Gmail",
      url: "https://mcp.example.com/gmail",
      sign_type: "oauth",
      secrets: { access_token: "super-secret-oauth-token" },
    });
    assert.equal(added.status, 201);
    assert.ok(!("secrets_enc" in added.json));

    const refreshed = await t.req("POST", `/connectors/${added.json.id}/refresh`);
    assert.equal(refreshed.json.tools.length, 2);

    // Read-only executes directly
    const ro = await t.req("POST", "/connectors/proxy/call", {
      connector_id: added.json.id,
      tool_name: "list_unread",
      arguments: {},
    });
    assert.equal(ro.json.status, "ok");
    assert.equal(executed.length, 1);

    // Write tool requires one-time approval_id
    const wr = await t.req("POST", "/connectors/proxy/call", {
      connector_id: added.json.id,
      tool_name: "send_reply",
      arguments: { to: "boss@example.com" },
    });
    assert.equal(wr.json.status, "approval_required");
    assert.ok(wr.json.approval_id);
    assert.equal(executed.length, 1);

    // Approve once -> executes
    const ok = await t.req("POST", "/connectors/proxy/approve", { approval_id: wr.json.approval_id });
    assert.equal(ok.status, 200);
    assert.equal(ok.json.status, "ok");
    assert.equal(executed.length, 2);

    // Replay same approval_id -> rejected!
    const replay = await t.req("POST", "/connectors/proxy/approve", { approval_id: wr.json.approval_id });
    assert.equal(replay.status, 400);
    assert.equal(replay.json.status, "rejected");
    assert.equal(executed.length, 2);

    // Autonomous patrol -> adds Feed item + proactive Main Chat message + Bark notification
    const patrol = await t.req("POST", "/admin/trigger", { action: "patrol" });
    assert.equal(patrol.json.patrol[0].feed_added, 1);
    assert.equal(patrol.json.patrol[0].alerts_sent, 1);
    assert.equal(t.notifications.length, 1);

    const msgs = await t.req("GET", "/messages/pull");
    assert.equal(msgs.json.messages.length, 1);
    assert.equal(msgs.json.messages[0].target_role, "main");
    assert.equal(msgs.json.messages[0].context.connector_name, "Gmail");

    const ack = await t.req("POST", "/messages/ack", { message_ids: [msgs.json.messages[0].id] });
    assert.equal(ack.json.acked, 1);
    const msgsAfter = await t.req("GET", "/messages/pull");
    assert.equal(msgsAfter.json.messages.length, 0);
  } finally {
    await t.close();
  }
});

test("Bark notifier sends minimal privacy body and nivo://chat deep link when enabled", async () => {
  let captured = null;
  const notifier = createNotifier(
    { barkServerURL: "http://bark.local:8080", barkDeviceKey: "abc123", barkMinimalPrivacy: true },
    async (url, opts) => {
      captured = { url, body: JSON.parse(opts.body) };
      return new Response("{}", { status: 200 });
    }
  );
  const res = await notifier.notify({
    id: "m-42",
    title: "Nivo",
    text: "Sensitive email content",
    context: { connector_name: "Gmail" },
  });
  assert.equal(res[0].ok, true);
  assert.equal(captured.url, "http://bark.local:8080/push");
  assert.equal(captured.body.url, "nivo://chat?session=main&msg=m-42");
  assert.ok(!captured.body.body.includes("Sensitive"));
});

test("completeLLM extracts prose-wrapped JSON, reports reasoning truncation, and retries without response_format", async () => {
  const cfg = { llmBaseURL: "https://llm.invalid/v1", llmAPIKey: "k-test", llmModel: "reasoning-model" };

  // JSON wrapped in prose
  const proseParsed = await completeLLM(
    cfg,
    { system: "sys", prompt: "hi" },
    async () => new Response(JSON.stringify({
      choices: [{ finish_reason: "stop", message: { content: 'Here is the JSON result:\n{"stories":[{"ref":"E1"}]}\nHope that helps.' } }],
    }), { status: 200 })
  );
  assert.deepEqual(proseParsed, { stories: [{ ref: "E1" }] });

  // Truncated empty reasoning output
  await assert.rejects(
    () => completeLLM(
      cfg,
      { system: "sys", prompt: "hi" },
      async () => new Response(JSON.stringify({
        choices: [{ finish_reason: "length", message: { content: "", reasoning_content: "thinking..." } }],
      }), { status: 200 })
    ),
    /truncated by max_tokens/
  );

  // Fallback retry when model rejects response_format
  let calls = 0;
  const fallbackParsed = await completeLLM(
    cfg,
    { system: "sys", prompt: "hi" },
    async (_url, opts) => {
      calls += 1;
      const body = JSON.parse(opts.body);
      if (calls === 1) {
        assert.ok(body.response_format);
        return new Response("response_format is not supported", { status: 400 });
      }
      assert.equal(body.response_format, undefined);
      return new Response(JSON.stringify({
        choices: [{ finish_reason: "stop", message: { content: '{"ok":true}' } }],
      }), { status: 200 });
    }
  );
  assert.equal(calls, 2);
  assert.deepEqual(fallbackParsed, { ok: true });
});

test("searchSearXNG forwards pageno and feed worker exposes redacted last_error and gentle empty-candidate wait", async () => {
  let seenURL = null;
  await searchSearXNG(
    "http://searxng.invalid",
    "AI agents",
    "zh-Hans",
    async (u) => {
      seenURL = new URL(String(u));
      return new Response(JSON.stringify({ results: [] }), { status: 200 });
    },
    3
  );
  assert.equal(seenURL.searchParams.get("pageno"), "3");

  // Secret redaction helper
  const safe = redactErrorMessage("LLM HTTP 401: Bearer eyJhbGciOiJIUzI1NiJ9 sk-1234567890abcdef api_key=topsecret https://x.test?token=abc");
  assert.ok(!safe.includes("eyJhbGciOiJIUzI1NiJ9"));
  assert.ok(!safe.includes("sk-1234567890abcdef"));
  assert.ok(!safe.includes("topsecret"));
  assert.ok(!safe.includes("=abc"));

  const t = await startTestApp({ highWater: 10, refillChunk: 5 });
  try {
    // 1. Failing LLM surfaces redacted last_error
    const failWorker = createFeedWorker({
      store: t.app.store,
      config: { highWater: 10, refillChunk: 5, maxDailyItems: 100 },
      generateBatchFn: async () => {
        throw new Error("Upstream failed with sk-secretkey12345678");
      },
    });
    const res = await failWorker.refillIfNeeded();
    assert.ok(res.error.includes("sk-[redacted]"));
    assert.ok(!failWorker.state().last_error.includes("sk-secretkey12345678"));
    assert.equal(failWorker.state().consecutive_failures, 1);

    // 2. Empty search pool pauses gently without escalating consecutive_failures
    const emptyWorker = createFeedWorker({
      store: t.app.store,
      config: {
        searxngURL: "http://searxng.invalid",
        llmBaseURL: "https://llm.invalid/v1",
        llmAPIKey: "k",
        highWater: 10,
        refillChunk: 5,
        maxDailyItems: 100,
      },
      fetchImpl: async () => new Response(JSON.stringify({ results: [] }), { status: 200 }),
    });
    await emptyWorker.refillIfNeeded();
    assert.equal(emptyWorker.state().consecutive_failures, 0);
    assert.equal(emptyWorker.state().last_error, "no_unseen_candidates");
    assert.ok(emptyWorker.state().backoff_until);
  } finally {
    await t.close();
  }
});

test("defaultGenerateBatch splits authoring into <=5-page sub-batches and preserves succeeded stories", async () => {
  const longBody = "Engineers shipped a practical developer tooling release with faster local builds and improved diagnostics. ".repeat(3);
  const llmCalls = [];
  const urls = Array.from({ length: 7 }, (_, i) => `https://news.example.com/item-${i + 1}`);
  const mockFetch = async (url, opts) => {
    const u = String(url);
    if (u.startsWith("http://searxng.invalid/search")) {
      return new Response(JSON.stringify({
        results: urls.map((link, idx) => ({ url: link, title: `Item ${idx + 1}`, content: "Snippet" })),
      }), { status: 200 });
    }
    if (urls.includes(u)) {
      return new Response(`<html><head><title>Page</title></head><body><p>${longBody}</p></body></html>`, { status: 200 });
    }
    if (u === "https://llm.invalid/v1/chat/completions") {
      const payload = JSON.parse(opts.body);
      const user = JSON.parse(payload.messages[1].content);
      llmCalls.push({ max_tokens: payload.max_tokens, count: user.evidence.length });
      if (llmCalls.length === 2) {
        return new Response(JSON.stringify({
          choices: [{ finish_reason: "length", message: { content: "" } }],
        }), { status: 200 });
      }
      return new Response(JSON.stringify({
        choices: [{
          finish_reason: "stop",
          message: {
            content: JSON.stringify({
              stories: user.evidence.map((e) => ({
                ref: e.ref,
                headline: `中文标题 ${e.ref}`,
                lead: "中文导语",
                summary: "中文摘要",
                body: ["中文正文"],
              })),
            }),
          },
        }],
      }), { status: 200 });
    }
    throw new Error(`Unexpected URL: ${u}`);
  };

  const t = await startTestApp({ highWater: 7, refillChunk: 7 });
  try {
    const worker = createFeedWorker({
      store: t.app.store,
      config: {
        searxngURL: "http://searxng.invalid",
        llmBaseURL: "https://llm.invalid/v1",
        llmAPIKey: "k",
        highWater: 7,
        refillChunk: 7,
        maxDailyItems: 20,
        dedupDays: 7,
        feedLanguage: "zh-Hans",
      },
      fetchImpl: mockFetch,
    });
    const out = await worker.refillIfNeeded();
    assert.equal(llmCalls.length, 3);
    assert.equal(llmCalls[0].count, 5);
    assert.equal(llmCalls[1].count, 2);
    assert.equal(llmCalls[2].count, 2);
    assert.ok(llmCalls[0].max_tokens >= 6000);
    assert.equal(out.added, 7);
    assert.equal(worker.state().consecutive_failures, 0);
  } finally {
    await t.close();
  }
});
