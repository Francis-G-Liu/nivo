import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { createApp } from "../src/server.mjs";
import { assertPublicHttpsURL, decryptSecret, encryptSecret, normalizeEncryptionKey, sanitizeSummaryLine } from "../src/security.mjs";
import { createNotifier } from "../src/notifier.mjs";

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
    highWater: 50,
    pullBatch: 25,
    refillChunk: 10,
    maxDailyItems: opts.maxDailyItems ?? 300,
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
    mcpCallFn: opts.mcpCallFn,
    triageFn: opts.triageFn,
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

    const noAuth = await t.req("GET", "/feed/pull", undefined, null);
    assert.equal(noAuth.status, 401);

    const badAuth = await t.req("GET", "/feed/pull", undefined, "wrong");
    assert.equal(badAuth.status, 401);
  } finally {
    await t.close();
  }
});

test("50/25 watermark pool refills to 50, delivers fresh 25 per open, and refills after ACK", async () => {
  const t = await startTestApp();
  try {
    const trig = await t.req("POST", "/admin/trigger", { action: "refill" });
    assert.equal(trig.status, 200);
    assert.equal(trig.json.refill.queued, 50);

    // Pull first 25
    const p1 = await t.req("POST", "/feed/pull", { limit: 25, reason: "open" });
    assert.equal(p1.status, 200);
    assert.equal(p1.json.items.length, 25);
    assert.equal(p1.json.queued_remaining, 25);

    // ACK first 25 -> marks delivered and asynchronously refills back to 50
    const ack1 = await t.req("POST", "/feed/ack", { item_ids: p1.json.items.map((x) => x.id) });
    assert.equal(ack1.status, 200);
    assert.equal(ack1.json.acked, 25);

    // Wait briefly for microtask refill loop to top back up to 50
    await new Promise((r) => setTimeout(r, 80));
    await t.app.worker.refillIfNeeded();
    assert.equal(t.app.store.countQueued(), 50);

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
