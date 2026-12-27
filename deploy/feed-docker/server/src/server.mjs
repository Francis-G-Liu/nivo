import crypto from "node:crypto";
import http from "node:http";
import { openStore } from "./db.mjs";
import { createConnectorManager } from "./connectors.mjs";
import { analyzeStyleProfile, createFeedWorker } from "./feed-worker.mjs";
import { createNotifier } from "./notifier.mjs";
import { isAuthorized, normalizeEncryptionKey, sanitizeSummaryLine } from "./security.mjs";

export function loadConfig(env = process.env) {
  return {
    port: Number(env.PORT || 8787),
    dataDir: env.DATA_DIR || "./data",
    apiToken: env.NIVO_API_TOKEN || "",
    encryptionKey: env.NIVO_ENCRYPTION_KEY || "",
    searxngURL: env.SEARXNG_URL || "http://searxng:8080",
    llmBaseURL: env.LLM_BASE_URL || "",
    llmAPIKey: env.LLM_API_KEY || "",
    llmModel: env.LLM_MODEL || "gpt-4o-mini",
    llmTimeoutMs: Number(env.LLM_TIMEOUT_MS || 90_000),
    highWater: Number(env.FEED_HIGH_WATER || 500),
    pullBatch: Number(env.FEED_PULL_BATCH || 25),
    refillChunk: Number(env.FEED_REFILL_CHUNK || 10),
    maxDailyItems: Number(env.FEED_MAX_DAILY_ITEMS || 1000),
    dedupDays: Number(env.FEED_DEDUP_DAYS || 7),
    expireHours: Number(env.FEED_EXPIRE_HOURS || 72),
    refillIntervalSec: Number(env.FEED_REFILL_INTERVAL_SEC || 900),
    feedLanguage: env.FEED_LANGUAGE || "zh-Hans",
    patrolIntervalSec: Number(env.CONNECTOR_PATROL_INTERVAL_SEC || 600),
    approvalTTLSec: Number(env.CONNECTOR_APPROVAL_TTL_SEC || 600),
    barkServerURL: env.BARK_SERVER_URL || "",
    barkDeviceKey: env.BARK_DEVICE_KEY || "",
    barkMinimalPrivacy: env.BARK_MINIMAL_PRIVACY === "true",
    ntfyURL: env.NTFY_URL || "",
    telegramBotToken: env.TELEGRAM_BOT_TOKEN || "",
    telegramChatID: env.TELEGRAM_CHAT_ID || "",
  };
}

export function createApp(config, deps = {}) {
  const store = deps.store || openStore(config.dataDir);
  const keyBuf = normalizeEncryptionKey(config.encryptionKey);
  const notifier = deps.notifier || createNotifier(config, deps.fetchImpl);
  const sseClients = new Set();
  const runAnalyzeStyle = deps.analyzeStyleFn || (() => analyzeStyleProfile(store, config, deps.fetchImpl || globalThis.fetch, deps.nowFn || Date.now));
  let styleRefreshPromise = null;

  function scheduleStyleRefresh() {
    if (styleRefreshPromise) return;
    queueMicrotask(() => {
      if (styleRefreshPromise) return;
      styleRefreshPromise = Promise.resolve()
        .then(() => runAnalyzeStyle())
        .catch(() => {})
        .finally(() => { styleRefreshPromise = null; });
    });
  }

  function recordPendingStyleSignals(delta) {
    if (delta <= 0) return false;
    const prev = Number(store.getMeta("style_signals_pending", "0")) || 0;
    const pending = prev + delta;
    if (pending >= 3 || !store.getStyleProfile()) {
      store.setMeta("style_signals_pending", "0");
      scheduleStyleRefresh();
      return true;
    }
    store.setMeta("style_signals_pending", String(pending));
    return false;
  }

  function broadcastMessage(msg) {
    const data = `event: message\ndata: ${JSON.stringify(msg)}\n\n`;
    for (const res of sseClients) {
      try { res.write(data); } catch { sseClients.delete(res); }
    }
  }

  const worker = deps.worker || createFeedWorker({
    store,
    config,
    fetchImpl: deps.fetchImpl,
    generateBatchFn: deps.generateBatchFn,
    nowFn: deps.nowFn,
  });

  const connectors = deps.connectors || createConnectorManager({
    store,
    keyBuf,
    config,
    notifier,
    onMessage: broadcastMessage,
    fetchImpl: deps.fetchImpl,
    mcpCallFn: deps.mcpCallFn,
    triageFn: deps.triageFn,
    nowFn: deps.nowFn,
  });

  async function readJSON(req) {
    let raw = "";
    for await (const chunk of req) {
      raw += chunk;
      if (raw.length > 2 * 1024 * 1024) throw new Error("Request body too large");
    }
    return raw.trim() ? JSON.parse(raw) : {};
  }

  function sendJSON(res, status, obj) {
    const body = JSON.stringify(obj);
    res.writeHead(status, {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    });
    res.end(body);
  }

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url || "/", "http://localhost");
    const method = req.method || "GET";
    const pathname = url.pathname;

    if (method === "GET" && pathname === "/health") {
      return sendJSON(res, 200, {
        ok: true,
        service: "nivo-feed-server",
        high_water: config.highWater ?? 500,
        style_ready: Boolean(store.getStyleProfile()),
        feed: worker.state(),
      });
    }

    if (!isAuthorized(req, config.apiToken)) {
      return sendJSON(res, 401, { error: "Unauthorized" });
    }

    try {
      // --- Feed 500/25 watermark API ---
      if (pathname === "/feed/pull" && (method === "GET" || method === "POST")) {
        const body = method === "POST" ? await readJSON(req) : {};
        const limit = Math.min(50, Math.max(1, Number(body.limit || url.searchParams.get("limit") || config.pullBatch || 25)));
        const reason = String(body.reason || url.searchParams.get("reason") || "open");
        const pulled = store.pullFeed(limit);
        return sendJSON(res, 200, { ...pulled, reason, high_water: config.highWater });
      }

      if (pathname === "/feed/ack" && method === "POST") {
        const body = await readJSON(req);
        const acked = store.ackFeed(body.item_ids || []);
        // Trigger background watermark refill immediately when unpulled drops below highWater.
        if (store.countQueued() < config.highWater) {
          queueMicrotask(() => { worker.refillIfNeeded().catch(() => {}); });
        }
        return sendJSON(res, 200, { acked, feed: worker.state() });
      }

      if (pathname === "/feed/feedback" && method === "POST") {
        const body = await readJSON(req);
        store.applyFeedback(body);
        return sendJSON(res, 200, { ok: true });
      }

      // --- Interests & Senses incremental learning ---
      if (pathname === "/interests" && method === "GET") {
        return sendJSON(res, 200, { topics: store.listTopics() });
      }

      if (pathname === "/interests" && method === "POST") {
        const body = await readJSON(req);
        const items = Array.isArray(body.topics) ? body.topics : [body];
        const ids = items.filter((t) => t?.name).map((t) => store.upsertTopic({ ...t, origin: t.origin || "owner" }));
        return sendJSON(res, 200, { ids, topics: store.listTopics() });
      }

      if (pathname === "/interests/senses" && method === "DELETE") {
        return sendJSON(res, 200, store.clearSensesLearning());
      }

      if (pathname === "/senses/events" && method === "POST") {
        const body = await readJSON(req);
        const events = Array.isArray(body.events) ? body.events : [];
        let accepted = 0;
        let styleAccepted = 0;
        for (const ev of events.slice(0, 40)) {
          const clean = sanitizeSummaryLine(ev.summary);
          if (!clean) continue;
          const occurredAt = ev.occurred_at ? Date.parse(ev.occurred_at) || Date.now() : Date.now();
          const inserted = store.insertSensesEvent({
            summary: clean,
            app_category: ev.app_category ? String(ev.app_category).slice(0, 64) : null,
            weight: Number(ev.weight || 1.0),
            occurred_at: occurredAt,
          });
          if (inserted) {
            accepted += 1;
            const keywords = clean.split(/[\s,，、；;。.!！?？:：]+/).filter((w) => w.length >= 2).slice(0, 6);
            store.upsertTopic({
              name: clean.slice(0, 40),
              keywords,
              weight: 0.55,
              origin: "senses",
            });
          }
          if (store.insertStyleSignal({ source: "senses", text: clean, occurred_at: occurredAt })) {
            styleAccepted += 1;
          }
        }
        recordPendingStyleSignals(styleAccepted);
        return sendJSON(res, 200, { accepted, topics_count: store.listTopics().length });
      }

      // --- Owner language style learning ---
      if (pathname === "/style/signals" && method === "POST") {
        const body = await readJSON(req);
        const signals = Array.isArray(body.signals) ? body.signals : [];
        let accepted = 0;
        for (const sig of signals.slice(0, 60)) {
          const source = sig?.source === "chat" || sig?.source === "senses" ? sig.source : null;
          if (!source) continue;
          const clean = sanitizeSummaryLine(sig.text);
          if (!clean) continue;
          const occurredAt = sig.occurred_at ? Date.parse(sig.occurred_at) || Date.now() : Date.now();
          if (store.insertStyleSignal({ source, text: clean, occurred_at: occurredAt })) {
            accepted += 1;
          }
        }
        const refreshScheduled = recordPendingStyleSignals(accepted);
        return sendJSON(res, 200, {
          accepted,
          signal_count: store.countStyleSignals(),
          refresh_scheduled: refreshScheduled,
        });
      }

      if (pathname === "/style/profile" && method === "GET") {
        return sendJSON(res, 200, {
          profile: store.getStyleProfile(),
          signal_count: store.countStyleSignals(),
        });
      }

      if (pathname === "/style/profile" && method === "DELETE") {
        return sendJSON(res, 200, store.clearStyleLearning());
      }

      // --- Server-hosted connectors & iPhone proxy ---
      if (pathname === "/connectors" && method === "GET") {
        return sendJSON(res, 200, { connectors: connectors.listConnectors() });
      }

      if (pathname === "/connectors" && method === "POST") {
        const body = await readJSON(req);
        const saved = connectors.addConnector(body);
        return sendJSON(res, 201, saved);
      }

      const connDelete = /^\/connectors\/([^/]+)$/.exec(pathname);
      if (connDelete && method === "DELETE") {
        const deleted = connectors.deleteConnector(decodeURIComponent(connDelete[1]));
        return sendJSON(res, deleted ? 200 : 404, { deleted });
      }

      const connRefresh = /^\/connectors\/([^/]+)\/refresh$/.exec(pathname);
      if (connRefresh && method === "POST") {
        const tools = await connectors.refreshTools(decodeURIComponent(connRefresh[1]));
        return sendJSON(res, 200, { tools });
      }

      if (pathname === "/connectors/proxy/tools" && method === "GET") {
        return sendJSON(res, 200, { connectors: connectors.listConnectors().filter((c) => c.enabled) });
      }

      if (pathname === "/connectors/proxy/call" && method === "POST") {
        const body = await readJSON(req);
        const out = await connectors.proxyCall(body);
        return sendJSON(res, 200, out);
      }

      if (pathname === "/connectors/proxy/approve" && method === "POST") {
        const body = await readJSON(req);
        const out = await connectors.proxyApprove(body.approval_id);
        return sendJSON(res, out.status === "ok" ? 200 : 400, out);
      }

      // --- Proactive messages queue & SSE ---
      if (pathname === "/messages/pull" && method === "GET") {
        const limit = Math.min(100, Math.max(1, Number(url.searchParams.get("limit") || 50)));
        return sendJSON(res, 200, { messages: store.pullMessages(limit) });
      }

      if (pathname === "/messages/ack" && method === "POST") {
        const body = await readJSON(req);
        const acked = store.ackMessages(body.message_ids || []);
        return sendJSON(res, 200, { acked });
      }

      if (pathname === "/messages/stream" && method === "GET") {
        res.writeHead(200, {
          "Content-Type": "text/event-stream; charset=utf-8",
          "Cache-Control": "no-cache",
          Connection: "keep-alive",
        });
        res.write(`event: ready\ndata: ${JSON.stringify({ id: crypto.randomUUID() })}\n\n`);
        sseClients.add(res);
        const heartbeat = setInterval(() => {
          try { res.write(": ping\n\n"); } catch { clearInterval(heartbeat); sseClients.delete(res); }
        }, 25_000);
        req.on("close", () => { clearInterval(heartbeat); sseClients.delete(res); });
        return;
      }

      // --- Manual admin triggers ---
      if (pathname === "/admin/trigger" && method === "POST") {
        const body = await readJSON(req);
        const action = body.action || "refill";
        if (action === "patrol") {
          const result = await connectors.inspectAll();
          return sendJSON(res, 200, { ok: true, patrol: result });
        }
        const expired = store.expireOldFeed(config.expireHours, config.dedupDays);
        const refill = await worker.refillIfNeeded();
        return sendJSON(res, 200, { ok: true, expired, refill });
      }

      return sendJSON(res, 404, { error: "Not found" });
    } catch (err) {
      return sendJSON(res, 400, { error: err.message || "Bad request" });
    }
  });

  return { server, store, worker, connectors, notifier };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const config = loadConfig();
  if (!config.apiToken) {
    console.warn("[nivo-feed-server] WARNING: NIVO_API_TOKEN is empty; all authenticated endpoints will return 401.");
  }
  const { server, store, worker, connectors } = createApp(config);
  server.listen(config.port, "0.0.0.0", () => {
    console.log(`[nivo-feed-server] listening on :${config.port} (high_water=${config.highWater}, batch=${config.pullBatch})`);
  });

  // Periodic watermark refill + expiry sweep.
  setInterval(() => {
    store.expireOldFeed(config.expireHours, config.dedupDays);
    worker.refillIfNeeded().catch((e) => console.error("[refill]", e.message));
  }, Math.max(60, config.refillIntervalSec) * 1000).unref();

  // Periodic autonomous connector inspection.
  setInterval(() => {
    connectors.inspectAll().catch((e) => console.error("[patrol]", e.message));
  }, Math.max(60, config.patrolIntervalSec) * 1000).unref();

  // Initial warm-up shortly after boot.
  setTimeout(() => {
    worker.refillIfNeeded().catch(() => {});
  }, 5_000).unref();
}
