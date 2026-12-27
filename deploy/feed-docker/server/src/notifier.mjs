/**
 * Pluggable lock-screen notification dispatcher (no Apple Developer certificate required).
 * Supports self-hosted Bark server (primary), ntfy, and Telegram Bot.
 */
export function createNotifier(config = {}, fetchImpl = globalThis.fetch) {
  return {
    async notify(message) {
      const target = message.scheduled_task_id
        ? `nivo://chat?session=${encodeURIComponent(message.scheduled_task_id)}&msg=${encodeURIComponent(message.id)}`
        : `nivo://chat?session=main&msg=${encodeURIComponent(message.id)}`;
      const title = message.title || "Nivo";
      const body = config.barkMinimalPrivacy
        ? "Nivo has a new important update. Tap to open Main Chat."
        : String(message.text || "").slice(0, 220);

      const results = [];

      if (config.barkServerURL && config.barkDeviceKey) {
        const endpoint = `${config.barkServerURL.replace(/\/+$/, "")}/push`;
        const payload = {
          device_key: config.barkDeviceKey,
          title,
          body,
          url: target,
          group: message.context?.connector_name || "Nivo",
          isArchive: 1,
        };
        try {
          const res = await fetchImpl(endpoint, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(payload),
            signal: AbortSignal.timeout(10_000),
          });
          results.push({ channel: "bark", ok: res.ok, status: res.status, url: target });
        } catch (err) {
          results.push({ channel: "bark", ok: false, error: err.message });
        }
      }

      if (config.ntfyURL) {
        try {
          const res = await fetchImpl(config.ntfyURL, {
            method: "POST",
            headers: {
              Title: title,
              Click: target,
              "Content-Type": "text/plain; charset=utf-8",
            },
            body,
            signal: AbortSignal.timeout(10_000),
          });
          results.push({ channel: "ntfy", ok: res.ok, status: res.status });
        } catch (err) {
          results.push({ channel: "ntfy", ok: false, error: err.message });
        }
      }

      if (config.telegramBotToken && config.telegramChatID) {
        try {
          const res = await fetchImpl(`https://api.telegram.org/bot${config.telegramBotToken}/sendMessage`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
              chat_id: config.telegramChatID,
              text: `${title}\n${body}`,
              disable_web_page_preview: true,
            }),
            signal: AbortSignal.timeout(10_000),
          });
          results.push({ channel: "telegram", ok: res.ok, status: res.status });
        } catch (err) {
          results.push({ channel: "telegram", ok: false, error: err.message });
        }
      }

      return results;
    },
  };
}
