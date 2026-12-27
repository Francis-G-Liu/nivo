import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";

export function openStore(dataDir) {
  fs.mkdirSync(dataDir, { recursive: true });
  const dbPath = path.join(dataDir, "nivo.sqlite");
  const db = new DatabaseSync(dbPath);
  db.exec(`
    PRAGMA journal_mode = WAL;
    PRAGMA foreign_keys = ON;

    CREATE TABLE IF NOT EXISTS meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS feed_items (
      id TEXT PRIMARY KEY,
      url TEXT NOT NULL,
      canonical_url TEXT NOT NULL,
      title TEXT NOT NULL,
      headline TEXT NOT NULL,
      lead TEXT NOT NULL,
      summary TEXT NOT NULL,
      site_name TEXT NOT NULL,
      source_kind TEXT NOT NULL DEFAULT 'article',
      source_type TEXT NOT NULL DEFAULT 'web',
      connector_id TEXT,
      published_at TEXT,
      hero_url TEXT,
      topics_json TEXT NOT NULL DEFAULT '[]',
      body_json TEXT NOT NULL DEFAULT '[]',
      emoji TEXT NOT NULL DEFAULT '📰',
      status TEXT NOT NULL DEFAULT 'queued',
      batch_id TEXT,
      created_at INTEGER NOT NULL,
      delivered_at INTEGER
    );
    CREATE INDEX IF NOT EXISTS idx_feed_status_created ON feed_items(status, created_at);

    CREATE TABLE IF NOT EXISTS seen_urls (
      canonical_url TEXT PRIMARY KEY,
      seen_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS interest_topics (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      keywords_json TEXT NOT NULL DEFAULT '[]',
      weight REAL NOT NULL DEFAULT 0.5,
      feedback REAL NOT NULL DEFAULT 0,
      origin TEXT NOT NULL DEFAULT 'senses',
      evidence_count INTEGER NOT NULL DEFAULT 1,
      dampened_until INTEGER,
      suppressed INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS senses_events (
      id TEXT PRIMARY KEY,
      summary TEXT NOT NULL,
      app_category TEXT,
      weight REAL NOT NULL DEFAULT 1.0,
      occurred_at INTEGER NOT NULL,
      digest TEXT UNIQUE NOT NULL
    );

    CREATE TABLE IF NOT EXISTS style_signals (
      id TEXT PRIMARY KEY,
      source TEXT NOT NULL CHECK (source IN ('chat', 'senses')),
      text TEXT NOT NULL,
      occurred_at INTEGER NOT NULL,
      digest TEXT UNIQUE NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_style_signals_occurred ON style_signals(occurred_at DESC);

    CREATE TABLE IF NOT EXISTS connectors (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      url TEXT NOT NULL,
      sign_type TEXT NOT NULL DEFAULT 'token',
      secrets_enc TEXT,
      enabled INTEGER NOT NULL DEFAULT 1,
      automatic INTEGER NOT NULL DEFAULT 1,
      mode TEXT NOT NULL DEFAULT 'read_only',
      symbol TEXT NOT NULL DEFAULT 'puzzlepiece.extension',
      icon_asset TEXT,
      playbook_json TEXT,
      cursor_json TEXT,
      tools_cache_json TEXT,
      status TEXT NOT NULL DEFAULT 'unknown',
      last_error TEXT,
      last_checked_at INTEGER,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS pending_approvals (
      approval_id TEXT PRIMARY KEY,
      connector_id TEXT NOT NULL,
      tool_name TEXT NOT NULL,
      arguments_json TEXT NOT NULL,
      summary TEXT NOT NULL,
      expires_at INTEGER NOT NULL,
      used_at INTEGER,
      created_at INTEGER NOT NULL,
      FOREIGN KEY (connector_id) REFERENCES connectors(id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS proactive_messages (
      id TEXT PRIMARY KEY,
      target_role TEXT NOT NULL DEFAULT 'main',
      scheduled_task_id TEXT,
      title TEXT NOT NULL,
      text TEXT NOT NULL,
      context_json TEXT NOT NULL DEFAULT '{}',
      status TEXT NOT NULL DEFAULT 'pending',
      dedup_key TEXT UNIQUE,
      created_at INTEGER NOT NULL,
      delivered_at INTEGER,
      acked_at INTEGER
    );
    CREATE INDEX IF NOT EXISTS idx_msg_status ON proactive_messages(status, created_at);
  `);

  return {
    db,
    getMeta(key, fallback = null) {
      const row = db.prepare("SELECT value FROM meta WHERE key = ?").get(key);
      return row ? row.value : fallback;
    },
    setMeta(key, value) {
      db.prepare("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value")
        .run(key, String(value));
    },

    // --- Daily generation counter ---
    dailyCount(nowMs = Date.now()) {
      const day = new Date(nowMs).toISOString().slice(0, 10);
      if (this.getMeta("daily_count_date") !== day) return 0;
      return Number(this.getMeta("daily_count_value", "0")) || 0;
    },
    incrementDailyCount(delta, nowMs = Date.now()) {
      const day = new Date(nowMs).toISOString().slice(0, 10);
      const current = this.dailyCount(nowMs);
      this.setMeta("daily_count_date", day);
      this.setMeta("daily_count_value", String(current + delta));
    },

    // --- Feed items ---
    countQueued() {
      return db.prepare("SELECT COUNT(*) AS c FROM feed_items WHERE status = 'queued'").get().c;
    },
    hasSeenURL(canonicalURL, dedupDays = 7, nowMs = Date.now()) {
      const cutoff = nowMs - dedupDays * 86_400_000;
      const row = db.prepare("SELECT seen_at FROM seen_urls WHERE canonical_url = ?").get(canonicalURL);
      return Boolean(row && row.seen_at >= cutoff);
    },
    insertFeedItem(item, nowMs = Date.now()) {
      const id = item.id || crypto.createHash("sha256").update(item.canonical_url).digest("hex").slice(0, 16);
      const exists = db.prepare("SELECT 1 FROM feed_items WHERE id = ?").get(id);
      if (exists) return false;
      db.prepare(`
        INSERT INTO feed_items(
          id, url, canonical_url, title, headline, lead, summary, site_name,
          source_kind, source_type, connector_id, published_at, hero_url,
          topics_json, body_json, emoji, status, created_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'queued', ?)
      `).run(
        id,
        item.url,
        item.canonical_url,
        item.title,
        item.headline,
        item.lead,
        item.summary,
        item.site_name,
        item.source_kind || "article",
        item.source_type || "web",
        item.connector_id || null,
        item.published_at || null,
        item.hero_url || null,
        JSON.stringify(item.topics || []),
        JSON.stringify(item.body || []),
        item.emoji || (item.source_type === "connector" ? "🔌" : "📰"),
        nowMs
      );
      db.prepare("INSERT INTO seen_urls(canonical_url, seen_at) VALUES(?, ?) ON CONFLICT(canonical_url) DO UPDATE SET seen_at = excluded.seen_at")
        .run(item.canonical_url, nowMs);
      return true;
    },
    /** Pulls up to `limit` queued items without deleting them; ACK transitions them to `delivered`. */
    pullFeed(limit = 25, batchId = crypto.randomUUID()) {
      const rows = db.prepare(`
        SELECT * FROM feed_items
        WHERE status = 'queued'
        ORDER BY (CASE WHEN source_type = 'connector' THEN 0 ELSE 1 END), created_at ASC
        LIMIT ?
      `).all(limit);
      const markBatch = db.prepare("UPDATE feed_items SET batch_id = ? WHERE id = ?");
      for (const row of rows) markBatch.run(batchId, row.id);
      return {
        batch_id: batchId,
        items: rows.map(rowToFeedItem),
        queued_remaining: Math.max(0, this.countQueued() - rows.length),
      };
    },
    ackFeed(ids, nowMs = Date.now()) {
      if (!Array.isArray(ids) || ids.length === 0) return 0;
      const stmt = db.prepare("UPDATE feed_items SET status = 'delivered', delivered_at = ? WHERE id = ? AND status = 'queued'");
      let changed = 0;
      for (const id of ids) {
        const res = stmt.run(nowMs, String(id));
        changed += res.changes;
      }
      return changed;
    },
    expireOldFeed(expireHours = 72, dedupDays = 7, nowMs = Date.now()) {
      const expireCutoff = nowMs - expireHours * 3_600_000;
      const seenCutoff = nowMs - dedupDays * 86_400_000;
      const expired = db.prepare("UPDATE feed_items SET status = 'expired' WHERE status = 'queued' AND created_at < ?").run(expireCutoff).changes;
      db.prepare("DELETE FROM seen_urls WHERE seen_at < ?").run(seenCutoff);
      return expired;
    },

    // --- Interests & Senses ---
    listTopics({ includeSuppressed = false } = {}) {
      const rows = includeSuppressed
        ? db.prepare("SELECT * FROM interest_topics ORDER BY (weight + feedback) DESC, updated_at DESC").all()
        : db.prepare("SELECT * FROM interest_topics WHERE suppressed = 0 ORDER BY (weight + feedback) DESC, updated_at DESC").all();
      return rows.map((r) => ({
        id: r.id,
        name: r.name,
        keywords: JSON.parse(r.keywords_json || "[]"),
        weight: r.weight,
        feedback: r.feedback,
        origin: r.origin,
        evidence_count: r.evidence_count,
        dampened_until: r.dampened_until,
        suppressed: Boolean(r.suppressed),
        updated_at: r.updated_at,
      }));
    },
    upsertTopic(topic, nowMs = Date.now()) {
      const id = topic.id || "t-" + crypto.createHash("sha256").update(topic.name.toLowerCase()).digest("hex").slice(0, 12);
      const existing = db.prepare("SELECT * FROM interest_topics WHERE id = ?").get(id);
      if (existing) {
        const mergedKeywords = [...new Set([...JSON.parse(existing.keywords_json || "[]"), ...(topic.keywords || [])])].slice(0, 10);
        const nextWeight = Math.min(1, Math.max(0.05, topic.weight ?? (existing.weight + 0.08)));
        db.prepare(`
          UPDATE interest_topics
          SET name = ?, keywords_json = ?, weight = ?, evidence_count = evidence_count + 1, updated_at = ?
          WHERE id = ?
        `).run(topic.name || existing.name, JSON.stringify(mergedKeywords), nextWeight, nowMs, id);
      } else {
        db.prepare(`
          INSERT INTO interest_topics(id, name, keywords_json, weight, feedback, origin, evidence_count, suppressed, updated_at)
          VALUES (?, ?, ?, ?, 0, ?, 1, 0, ?)
        `).run(id, topic.name, JSON.stringify((topic.keywords || []).slice(0, 10)), Math.min(1, Math.max(0.05, topic.weight ?? 0.55)), topic.origin || "senses", nowMs);
      }
      return id;
    },
    applyFeedback({ topic_id, kind, url }, nowMs = Date.now()) {
      if (url && kind === "hide") {
        db.prepare("INSERT INTO seen_urls(canonical_url, seen_at) VALUES(?, ?) ON CONFLICT(canonical_url) DO UPDATE SET seen_at = excluded.seen_at").run(url, nowMs);
        db.prepare("UPDATE feed_items SET status = 'expired' WHERE canonical_url = ? AND status = 'queued'").run(url);
      }
      if (!topic_id) return;
      if (kind === "like") {
        db.prepare("UPDATE interest_topics SET feedback = MIN(0.25, feedback + 0.08), updated_at = ? WHERE id = ?").run(nowMs, topic_id);
      } else if (kind === "not_interested") {
        const until = nowMs + 14 * 86_400_000;
        db.prepare("UPDATE interest_topics SET feedback = MAX(-0.25, feedback - 0.15), dampened_until = ?, updated_at = ? WHERE id = ?").run(until, nowMs, topic_id);
      } else if (kind === "suppress") {
        db.prepare("UPDATE interest_topics SET suppressed = 1, updated_at = ? WHERE id = ?").run(nowMs, topic_id);
      }
    },
    insertSensesEvent(event, nowMs = Date.now()) {
      const digest = crypto.createHash("sha256").update(`${event.summary.toLowerCase()}|${event.app_category || ""}`).digest("hex").slice(0, 24);
      const id = "se-" + digest.slice(0, 12);
      const res = db.prepare(`
        INSERT OR IGNORE INTO senses_events(id, summary, app_category, weight, occurred_at, digest)
        VALUES (?, ?, ?, ?, ?, ?)
      `).run(id, event.summary, event.app_category || null, event.weight ?? 1.0, event.occurred_at || nowMs, digest);
      return res.changes > 0;
    },
    recentSensesEvents(limit = 20) {
      return db.prepare("SELECT * FROM senses_events ORDER BY occurred_at DESC LIMIT ?").all(limit);
    },
    clearSensesLearning() {
      const ev = db.prepare("DELETE FROM senses_events").run().changes;
      const topics = db.prepare("DELETE FROM interest_topics WHERE origin = 'senses'").run().changes;
      const styleSignals = db.prepare("DELETE FROM style_signals WHERE source = 'senses'").run().changes;
      return { events_deleted: ev, topics_deleted: topics, style_signals_deleted: styleSignals };
    },

    // --- Language style learning ---
    insertStyleSignal(signal, nowMs = Date.now()) {
      const source = signal?.source;
      if (source !== "chat" && source !== "senses") return false;
      const text = String(signal?.text || "").trim();
      if (!text) return false;
      const digest = crypto.createHash("sha256").update(`${source}|${text.toLowerCase()}`).digest("hex").slice(0, 24);
      const id = "st-" + digest.slice(0, 12);
      const res = db.prepare(`
        INSERT OR IGNORE INTO style_signals(id, source, text, occurred_at, digest)
        VALUES (?, ?, ?, ?, ?)
      `).run(id, source, text, signal.occurred_at || nowMs, digest);
      return res.changes > 0;
    },
    countStyleSignals() {
      return db.prepare("SELECT COUNT(*) AS c FROM style_signals").get().c;
    },
    recentStyleSignals(limit = 30) {
      return db.prepare("SELECT * FROM style_signals ORDER BY occurred_at DESC LIMIT ?").all(limit);
    },
    getStyleProfile() {
      const raw = this.getMeta("style_profile_json");
      if (!raw) return null;
      try {
        return JSON.parse(raw);
      } catch {
        return null;
      }
    },
    setStyleProfile(profile) {
      this.setMeta("style_profile_json", JSON.stringify(profile));
    },
    clearStyleLearning() {
      const signalsDeleted = db.prepare("DELETE FROM style_signals").run().changes;
      const profileCleared = db.prepare("DELETE FROM meta WHERE key = 'style_profile_json'").run().changes > 0;
      db.prepare("DELETE FROM meta WHERE key = 'style_signals_pending'").run();
      return { signals_deleted: signalsDeleted, profile_cleared: profileCleared };
    },

    // --- Connectors ---
    listConnectorsRaw() {
      return db.prepare("SELECT * FROM connectors ORDER BY created_at ASC").all();
    },
    getConnectorRaw(id) {
      return db.prepare("SELECT * FROM connectors WHERE id = ?").get(id) || null;
    },
    upsertConnector(conn, nowMs = Date.now()) {
      const existing = this.getConnectorRaw(conn.id);
      if (existing) {
        db.prepare(`
          UPDATE connectors
          SET name = ?, url = ?, sign_type = ?, secrets_enc = COALESCE(?, secrets_enc),
              enabled = ?, automatic = ?, mode = ?, symbol = ?, icon_asset = ?, updated_at = ?
          WHERE id = ?
        `).run(
          conn.name ?? existing.name,
          conn.url ?? existing.url,
          conn.sign_type ?? existing.sign_type,
          conn.secrets_enc ?? null,
          conn.enabled === undefined ? existing.enabled : (conn.enabled ? 1 : 0),
          conn.automatic === undefined ? existing.automatic : (conn.automatic ? 1 : 0),
          conn.mode ?? existing.mode,
          conn.symbol ?? existing.symbol,
          conn.icon_asset ?? existing.icon_asset,
          nowMs,
          conn.id
        );
      } else {
        db.prepare(`
          INSERT INTO connectors(id, name, url, sign_type, secrets_enc, enabled, automatic, mode, symbol, icon_asset, status, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'unknown', ?, ?)
        `).run(
          conn.id,
          conn.name,
          conn.url,
          conn.sign_type || "token",
          conn.secrets_enc || null,
          conn.enabled === false ? 0 : 1,
          conn.automatic === false ? 0 : 1,
          conn.mode || "read_only",
          conn.symbol || "puzzlepiece.extension",
          conn.icon_asset || null,
          nowMs,
          nowMs
        );
      }
      return this.getConnectorRaw(conn.id);
    },
    deleteConnector(id) {
      return db.prepare("DELETE FROM connectors WHERE id = ?").run(id).changes > 0;
    },
    updateConnectorState(id, patch, nowMs = Date.now()) {
      const existing = this.getConnectorRaw(id);
      if (!existing) return;
      db.prepare(`
        UPDATE connectors
        SET secrets_enc = COALESCE(?, secrets_enc),
            playbook_json = COALESCE(?, playbook_json),
            cursor_json = COALESCE(?, cursor_json),
            tools_cache_json = COALESCE(?, tools_cache_json),
            status = COALESCE(?, status),
            last_error = ?,
            last_checked_at = COALESCE(?, last_checked_at),
            updated_at = ?
        WHERE id = ?
      `).run(
        patch.secrets_enc ?? null,
        patch.playbook ? JSON.stringify(patch.playbook) : null,
        patch.cursor ? JSON.stringify(patch.cursor) : null,
        patch.tools ? JSON.stringify(patch.tools) : null,
        patch.status ?? null,
        patch.last_error === undefined ? existing.last_error : patch.last_error,
        patch.last_checked_at ?? null,
        nowMs,
        id
      );
    },

    // --- One-time write approvals ---
    createApproval({ connector_id, tool_name, args, summary, ttlSec = 600 }, nowMs = Date.now()) {
      const approval_id = crypto.randomUUID();
      const expires_at = nowMs + ttlSec * 1000;
      db.prepare(`
        INSERT INTO pending_approvals(approval_id, connector_id, tool_name, arguments_json, summary, expires_at, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
      `).run(approval_id, connector_id, tool_name, JSON.stringify(args || {}), summary, expires_at, nowMs);
      return { approval_id, expires_at, summary };
    },
    consumeApproval(approval_id, nowMs = Date.now()) {
      const row = db.prepare("SELECT * FROM pending_approvals WHERE approval_id = ?").get(approval_id);
      if (!row) return { error: "Approval not found" };
      if (row.used_at) return { error: "Approval already used" };
      if (row.expires_at < nowMs) return { error: "Approval expired" };
      const res = db.prepare("UPDATE pending_approvals SET used_at = ? WHERE approval_id = ? AND used_at IS NULL").run(nowMs, approval_id);
      if (res.changes !== 1) return { error: "Approval already consumed" };
      return {
        connector_id: row.connector_id,
        tool_name: row.tool_name,
        args: JSON.parse(row.arguments_json || "{}"),
        summary: row.summary,
      };
    },

    // --- Proactive messages (Main Chat / task routing queue) ---
    enqueueMessage(msg, nowMs = Date.now()) {
      const id = msg.id || crypto.randomUUID();
      const dedupKey = msg.dedup_key || null;
      if (dedupKey) {
        const exists = db.prepare("SELECT id FROM proactive_messages WHERE dedup_key = ?").get(dedupKey);
        if (exists) return null;
      }
      db.prepare(`
        INSERT INTO proactive_messages(id, target_role, scheduled_task_id, title, text, context_json, status, dedup_key, created_at)
        VALUES (?, ?, ?, ?, ?, ?, 'pending', ?, ?)
      `).run(
        id,
        msg.target_role || "main",
        msg.scheduled_task_id || null,
        msg.title || "Nivo",
        msg.text,
        JSON.stringify(msg.context || {}),
        dedupKey,
        nowMs
      );
      return this.getMessage(id);
    },
    getMessage(id) {
      const row = db.prepare("SELECT * FROM proactive_messages WHERE id = ?").get(id);
      return row ? rowToMessage(row) : null;
    },
    pullMessages(limit = 50, nowMs = Date.now()) {
      const rows = db.prepare(`
        SELECT * FROM proactive_messages
        WHERE status IN ('pending', 'delivered')
        ORDER BY created_at ASC
        LIMIT ?
      `).all(limit);
      const markDelivered = db.prepare("UPDATE proactive_messages SET status = 'delivered', delivered_at = COALESCE(delivered_at, ?) WHERE id = ?");
      for (const row of rows) markDelivered.run(nowMs, row.id);
      return rows.map(rowToMessage);
    },
    ackMessages(ids, nowMs = Date.now()) {
      if (!Array.isArray(ids) || ids.length === 0) return 0;
      const stmt = db.prepare("UPDATE proactive_messages SET status = 'acked', acked_at = ? WHERE id = ?");
      let changed = 0;
      for (const id of ids) changed += stmt.run(nowMs, String(id)).changes;
      return changed;
    },
  };
}

function rowToFeedItem(row) {
  return {
    id: row.id,
    url: row.url,
    canonical_url: row.canonical_url,
    title: row.title,
    headline: row.headline,
    lead: row.lead,
    summary: row.summary,
    site_name: row.site_name,
    source_kind: row.source_kind,
    source_type: row.source_type,
    connector_id: row.connector_id,
    published_at: row.published_at,
    hero_url: row.hero_url,
    topics: JSON.parse(row.topics_json || "[]"),
    body: JSON.parse(row.body_json || "[]"),
    emoji: row.emoji,
    created_at: new Date(row.created_at).toISOString(),
  };
}

function rowToMessage(row) {
  return {
    id: row.id,
    target_role: row.target_role,
    scheduled_task_id: row.scheduled_task_id,
    title: row.title,
    text: row.text,
    context: JSON.parse(row.context_json || "{}"),
    status: row.status,
    created_at: new Date(row.created_at).toISOString(),
  };
}
