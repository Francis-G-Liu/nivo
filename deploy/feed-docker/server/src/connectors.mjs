import crypto from "node:crypto";
import { assertPublicHttpsURL, decryptSecret, encryptSecret, resolveSafeImageURL } from "./security.mjs";
import { completeLLM, formatStyleGuideForPrompt } from "./feed-worker.mjs";

/**
 * Minimal Streamable HTTP MCP JSON-RPC client.
 * Lives exclusively on the Windows Docker server so OAuth refresh tokens never collide across devices.
 */
export async function mcpCall(connectorRow, keyBuf, method, params = {}, fetchImpl = globalThis.fetch) {
  assertPublicHttpsURL(connectorRow.url);
  const secrets = decryptSecret(connectorRow.secrets_enc, keyBuf) || {};
  const headers = {
    "Content-Type": "application/json",
    Accept: "application/json, text/event-stream",
    ...(secrets.headers || {}),
  };
  if (secrets.access_token || secrets.token) {
    headers.Authorization = `Bearer ${secrets.access_token || secrets.token}`;
  }
  const res = await fetchImpl(connectorRow.url, {
    method: "POST",
    headers,
    body: JSON.stringify({
      jsonrpc: "2.0",
      id: crypto.randomUUID(),
      method,
      params,
    }),
    signal: AbortSignal.timeout(25_000),
  });
  if (res.status === 401 || res.status === 403) {
    const err = new Error("Connector authorization expired or rejected");
    err.authFailed = true;
    throw err;
  }
  if (!res.ok) throw new Error(`MCP HTTP ${res.status}`);
  const text = await res.text();
  // Support both plain JSON and SSE-framed MCP responses.
  const payload = parseMaybeSSE(text);
  if (payload.error) {
    const err = new Error(payload.error.message || "MCP RPC error");
    err.rpcCode = payload.error.code;
    throw err;
  }
  return payload.result;
}

function parseMaybeSSE(raw) {
  const trimmed = raw.trim();
  if (trimmed.startsWith("{")) return JSON.parse(trimmed);
  const dataLines = trimmed.split(/\r?\n/).filter((l) => l.startsWith("data:")).map((l) => l.slice(5).trim());
  for (let i = dataLines.length - 1; i >= 0; i -= 1) {
    try { return JSON.parse(dataLines[i]); } catch { /* continue */ }
  }
  throw new Error("Unparseable MCP response");
}

/** Public view of a connector (never exposes secrets_enc / tokens). */
export function sanitizeConnector(row) {
  return {
    id: row.id,
    name: row.name,
    url: row.url,
    sign_type: row.sign_type,
    enabled: Boolean(row.enabled),
    automatic: Boolean(row.automatic),
    mode: row.mode,
    symbol: row.symbol,
    icon_asset: row.icon_asset,
    status: row.status,
    last_error: row.last_error,
    last_checked_at: row.last_checked_at ? new Date(row.last_checked_at).toISOString() : null,
    tools: row.tools_cache_json ? JSON.parse(row.tools_cache_json) : [],
    playbook: row.playbook_json ? JSON.parse(row.playbook_json) : null,
  };
}

/** Creates the server-side Connector Proxy + Autonomous Read-Only Patrol Agent. */
export function createConnectorManager({ store, keyBuf, config, notifier, onMessage = () => {}, fetchImpl = globalThis.fetch, mcpCallFn = null, triageFn = null, nowFn = Date.now }) {
  const callMCP = mcpCallFn || ((row, method, params) => mcpCall(row, keyBuf, method, params, fetchImpl));

  async function refreshTools(id) {
    const row = store.getConnectorRaw(id);
    if (!row) throw new Error("Connector not found");
    try {
      const result = await callMCP(row, "tools/list", {});
      const tools = Array.isArray(result?.tools) ? result.tools : [];
      store.updateConnectorState(id, { tools, status: "connected", last_error: null, last_checked_at: nowFn() }, nowFn());
      return tools;
    } catch (err) {
      store.updateConnectorState(id, { status: err.authFailed ? "auth_expired" : "error", last_error: err.message, last_checked_at: nowFn() }, nowFn());
      if (err.authFailed) {
        const msg = store.enqueueMessage({
          target_role: "main",
          title: `${row.name} 需要重新授权`,
          text: `服务器上的连接器「${row.name}」授权已过期，请在 Windows Docker 服务端重新更新凭据以恢复自动巡检。`,
          context: { connector_id: row.id, connector_name: row.name, event_kind: "auth_expired" },
          dedup_key: `auth_expired:${row.id}:${new Date(nowFn()).toISOString().slice(0, 10)}`,
        }, nowFn());
        if (msg) {
          onMessage(msg);
          await notifier.notify(msg);
        }
      }
      throw err;
    }
  }

  /** Finds a tool definition in cached tools for readOnlyHint verification. */
  function findTool(row, toolName) {
    const tools = row.tools_cache_json ? JSON.parse(row.tools_cache_json) : [];
    return tools.find((t) => t.name === toolName) || null;
  }

  function isReadOnlyTool(tool) {
    return tool?.annotations?.readOnlyHint === true;
  }

  /**
   * iPhone proxy tool execution:
   * - Read-only tools execute directly.
   * - Write/mutating tools issue a one-time `approval_id` (10m expiry) and require explicit phone approval.
   */
  async function proxyCall({ connector_id, tool_name, arguments: args = {} }) {
    const row = store.getConnectorRaw(connector_id);
    if (!row || !row.enabled) throw new Error("Connector not found or disabled");
    let tool = findTool(row, tool_name);
    if (!tool) {
      const refreshed = await refreshTools(connector_id);
      tool = refreshed.find((t) => t.name === tool_name) || null;
    }
    if (!isReadOnlyTool(tool)) {
      const label = tool?.annotations?.title || tool?.title || tool_name;
      const approval = store.createApproval({
        connector_id,
        tool_name,
        args,
        summary: `Use ${label} in ${row.name}`,
        ttlSec: config.approvalTTLSec ?? 600,
      }, nowFn());
      return { status: "approval_required", ...approval };
    }
    const result = await callMCP(row, "tools/call", { name: tool_name, arguments: args });
    return { status: "ok", result };
  }

  async function proxyApprove(approval_id) {
    const consumed = store.consumeApproval(approval_id, nowFn());
    if (consumed.error) return { status: "rejected", error: consumed.error };
    const row = store.getConnectorRaw(consumed.connector_id);
    if (!row || !row.enabled) return { status: "rejected", error: "Connector unavailable" };
    const result = await callMCP(row, "tools/call", { name: consumed.tool_name, arguments: consumed.args });
    return { status: "ok", result };
  }

  /** Default autonomous LLM triage: picks read-only tools, summarizes, routes to Feed or Main Chat. */
  async function defaultTriage(row, tools, cursor) {
    const readOnlyTools = tools.filter(isReadOnlyTool);
    if (readOnlyTools.length === 0) return { feed_items: [], alerts: [], next_cursor: cursor };

    const plan = await completeLLM(config, {
      system: "You are an autonomous read-only inspector for a user's MCP connector. Pick up to 2 read-only tools to check for new important items. Return JSON: {\"calls\":[{\"name\":\"...\",\"arguments\":{}}]}",
      prompt: JSON.stringify({
        connector: row.name,
        cursor,
        read_only_tools: readOnlyTools.map((t) => ({ name: t.name, description: t.description, schema: t.inputSchema })),
      }),
    }, fetchImpl);

    const observations = [];
    for (const c of (plan.calls || []).slice(0, 2)) {
      if (!readOnlyTools.some((t) => t.name === c.name)) continue; // Enforce read-only strictly
      try {
        const res = await callMCP(row, "tools/call", { name: c.name, arguments: c.arguments || {} });
        observations.push({ tool: c.name, output: JSON.stringify(res).slice(0, 3500) });
      } catch (err) {
        observations.push({ tool: c.name, error: err.message });
      }
    }
    if (observations.length === 0) return { feed_items: [], alerts: [], next_cursor: cursor };

    const styleProfile = store.getStyleProfile();
    return completeLLM(config, {
      system: [
        "Triage new connector updates into: feed_items (nice-to-know summaries) and alerts (important/urgent items to proactively send into the user's Main Chat without asking).",
        "MANDATORY LANGUAGE: ALL `headline`, `lead`, `summary`, `title`, and `text` fields MUST be written in natural Simplified Chinese (简体中文), even when tool outputs are in English or another language.",
        "Never invent links or image URLs; only set `hero_url` if a public HTTPS image URL appears in the tool output.",
        formatStyleGuideForPrompt(styleProfile),
        'Return JSON: {"feed_items":[{"id":"...","headline":"简体中文标题","lead":"简体中文导语","summary":"简体中文摘要","url":"https://...","hero_url":"https://...","emoji":"🔌"}],"alerts":[{"dedup_key":"...","title":"简体中文标题","text":"简体中文正文","scheduled_task_id":null,"summary":"简体中文摘要"}],"next_cursor":{}}',
      ].join("\n\n"),
      prompt: JSON.stringify({
        connector: row.name,
        language: "zh-Hans",
        style_profile: styleProfile || null,
        observations,
        previous_cursor: cursor,
      }),
    }, fetchImpl);
  }

  const runTriage = triageFn || defaultTriage;

  async function inspectAll() {
    const rows = store.listConnectorsRaw().filter((r) => r.enabled);
    const summary = [];
    for (const row of rows) {
      try {
        const tools = row.tools_cache_json ? JSON.parse(row.tools_cache_json) : await refreshTools(row.id);
        const cursor = row.cursor_json ? JSON.parse(row.cursor_json) : {};
        const decision = await runTriage(row, tools, cursor);
        let feedAdded = 0;
        let alertsSent = 0;

        for (const item of decision.feed_items || []) {
          const fallbackURL = `https://nivo.local/connector/${encodeURIComponent(row.id)}/${encodeURIComponent(item.id || crypto.randomUUID())}`;
          const rawURL = item.url && item.url.startsWith("https://") ? item.url : fallbackURL;
          const heroURL =
            resolveSafeImageURL(item.hero_url, rawURL, { skipNoiseTokens: false }) ||
            resolveSafeImageURL(item.image_url, rawURL, { skipNoiseTokens: false }) ||
            null;
          const ok = store.insertFeedItem({
            id: item.id ? `conn-${row.id}-${item.id}` : undefined,
            url: rawURL,
            canonical_url: rawURL,
            title: item.headline || `${row.name} update`,
            headline: String(item.headline || `${row.name} 动态`).slice(0, 120),
            lead: String(item.lead || item.summary || "").slice(0, 240),
            summary: String(item.summary || item.lead || "").slice(0, 600),
            site_name: row.name,
            source_kind: "news",
            source_type: "connector",
            connector_id: row.id,
            published_at: new Date(nowFn()).toISOString(),
            hero_url: heroURL,
            topics: [row.name],
            body: [{ id: "b1", kind: "paragraph", text: String(item.summary || item.lead || "") }],
            emoji: item.emoji || "🔌",
          }, nowFn());
          if (ok) feedAdded += 1;
        }

        for (const alert of decision.alerts || []) {
          const msg = store.enqueueMessage({
            target_role: alert.scheduled_task_id ? "task" : "main",
            scheduled_task_id: alert.scheduled_task_id || null,
            title: alert.title || row.name,
            text: alert.text,
            context: {
              connector_id: row.id,
              connector_name: row.name,
              summary: alert.summary || alert.text.slice(0, 180),
              event_kind: "connector_alert",
            },
            dedup_key: alert.dedup_key ? `${row.id}:${alert.dedup_key}` : null,
          }, nowFn());
          if (msg) {
            alertsSent += 1;
            onMessage(msg);
            await notifier.notify(msg);
          }
        }

        store.updateConnectorState(row.id, {
          status: "connected",
          last_error: null,
          last_checked_at: nowFn(),
          cursor: decision.next_cursor ?? cursor,
          playbook: decision.playbook ?? null,
        }, nowFn());
        summary.push({ id: row.id, feed_added: feedAdded, alerts_sent: alertsSent });
      } catch (err) {
        store.updateConnectorState(row.id, { status: err.authFailed ? "auth_expired" : "error", last_error: err.message, last_checked_at: nowFn() }, nowFn());
        summary.push({ id: row.id, error: err.message });
      }
    }
    return summary;
  }

  return {
    addConnector(payload) {
      assertPublicHttpsURL(payload.url);
      const id = payload.id || crypto.createHash("sha256").update(`${payload.name}:${payload.url}`).digest("hex").slice(0, 12);
      const secretsEnc = payload.secrets ? encryptSecret(payload.secrets, keyBuf) : null;
      const row = store.upsertConnector({ ...payload, id, secrets_enc: secretsEnc }, nowFn());
      return sanitizeConnector(row);
    },
    listConnectors: () => store.listConnectorsRaw().map(sanitizeConnector),
    deleteConnector: (id) => store.deleteConnector(id),
    refreshTools,
    proxyCall,
    proxyApprove,
    inspectAll,
  };
}
