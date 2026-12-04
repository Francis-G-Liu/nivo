#!/usr/bin/env node
// A self-hosted realtime voice server for the Nivo app.
//
//   node bin/local-voice.mjs --mock [--port 47840] [--host 0.0.0.0]
//   LOCAL_VOICE_LLM_URL=http://127.0.0.1:11434/v1 LOCAL_VOICE_MODEL=qwen3 \
//   LOCAL_VOICE_STT_URL=http://127.0.0.1:8080/v1/audio/transcriptions \
//   LOCAL_VOICE_TTS_URL=http://127.0.0.1:8081/tts \
//     node bin/local-voice.mjs
//   DASHSCOPE_API_KEY=… node bin/local-voice.mjs --qwen
//
// The phone opens http://<this Mac>:<port>/voice/<secret>/ and asks for a session token there. Under
// that prefix: GET token, GET health, and a WebSocket at ws. The secret is in local-voice.json in the
// state directory, readable only by this user. Audio never leaves this Mac unless the STT, LLM or TTS
// URL you configure points somewhere else.
//
// --mock needs no model: a scripted transcript, one open_app call and a soft tone as the answer, so the
// app and the protocol can be tried first. --voice picks the text-to-speech voice name the app shows.
//
// --qwen bridges each conversation to Alibaba Cloud's Qwen3.8-Omni-Flash-Realtime over its OpenAI-style
// realtime WebSocket, with the API key in DASHSCOPE_API_KEY (or LOCAL_VOICE_QWEN_KEY). Speech, thinking
// and the spoken answer all happen at Alibaba Cloud; tool calls still run on the iPhone.
import http from 'node:http';
import { randomBytes, timingSafeEqual } from 'node:crypto';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { networkInterfaces } from 'node:os';
import { WebSocketServer } from 'ws';
import { stateDir } from '../src/config.mjs';
import { HttpBackend, MockBackend } from '../src/local-voice/backends.mjs';
import { LOCAL_TOOLS } from '../src/local-voice/protocol.mjs';
import { QwenSession } from '../src/local-voice/qwen.mjs';
import { Session } from '../src/local-voice/session.mjs';

const arg = (name, fallback) => { const i = process.argv.indexOf(`--${name}`); return i < 0 ? fallback : process.argv[i + 1]; };
const port = Number(arg('port', '47840'));
const host = arg('host', '0.0.0.0');
const mock = process.argv.includes('--mock');
const qwen = process.argv.includes('--qwen') || process.env.LOCAL_VOICE_BACKEND === 'qwen';
// --voice wins. Qwen has its own variable so the adapter modes keep LOCAL_VOICE_VOICE separate.
const voice = arg('voice', qwen ? process.env.LOCAL_VOICE_QWEN_VOICE ?? process.env.LOCAL_VOICE_VOICE : process.env.LOCAL_VOICE_VOICE);
const qwenKey = process.env.LOCAL_VOICE_QWEN_KEY ?? process.env.DASHSCOPE_API_KEY;
const qwenModel = process.env.LOCAL_VOICE_QWEN_MODEL ?? 'qwen3.8-omni-flash-realtime';
const qwenUrl = process.env.LOCAL_VOICE_QWEN_URL; // an override for tests and unusual hosts
const qwenWorkspace = process.env.LOCAL_VOICE_QWEN_WORKSPACE ?? process.env.DASHSCOPE_WORKSPACE_ID;
const qwenRegion = process.env.LOCAL_VOICE_QWEN_REGION ?? 'cn-beijing';
if (mock && qwen) {
  console.error('Choose one of --mock and --qwen: a mock conversation cannot also be Qwen.');
  process.exit(1);
}
if (qwen && !qwenKey) {
  console.error('Set DASHSCOPE_API_KEY (or LOCAL_VOICE_QWEN_KEY) to use --qwen. Create a key in Alibaba Cloud Model Studio (百炼) first.');
  process.exit(1);
}
if (qwen && !qwenUrl && !qwenWorkspace) {
  console.error('Set DASHSCOPE_WORKSPACE_ID (the Model Studio business-space ID shown with the realtime URL), or LOCAL_VOICE_QWEN_URL, to use --qwen.');
  process.exit(1);
}

const log = fields => console.log(JSON.stringify({ at: new Date().toISOString(), ...fields }));

const stt = {
  url: process.env.LOCAL_VOICE_STT_URL,
  model: process.env.LOCAL_VOICE_STT_MODEL,
};
const llm = {
  url: process.env.LOCAL_VOICE_LLM_URL,
  key: process.env.LOCAL_VOICE_LLM_KEY,
  model: process.env.LOCAL_VOICE_MODEL,
};
const tts = { url: process.env.LOCAL_VOICE_TTS_URL };
if (!mock && !qwen && !llm.url) {
  console.error('Set LOCAL_VOICE_LLM_URL (an OpenAI-compatible /chat/completions endpoint), pass --qwen, or pass --mock to run without a model.');
  process.exit(1);
}
if (!mock && !qwen && !stt.url) console.error('No LOCAL_VOICE_STT_URL: hearing the user will fail. Set it before a real conversation.');
if (!mock && !qwen && !tts.url) console.error('No LOCAL_VOICE_TTS_URL: answers will be silent. Set it before a real conversation.');

// The phone says Nivo's interface language (?language=zh-Hans): the one the session speaks from its first sentence.
const languageName = code => { try { return /^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$/.test(code ?? '') ? new Intl.DisplayNames(['en'], { type: 'language' }).of(code) : 'English'; } catch { return 'English'; } };

// One backend per conversation: the mock keeps its turn count, and a real backend keeps nothing.
const makeBackend = () => mock
  ? new MockBackend({ voice })
  : new HttpBackend({ sttUrl: stt.url, sttModel: stt.model, llmUrl: llm.url, llmKey: llm.key, model: llm.model, ttsUrl: tts.url, voice });
const model = qwen ? qwenModel : mock ? 'mock-realtime' : (llm.model ?? 'local-model');

async function serverSecret() {
  const file = join(stateDir, 'local-voice.json');
  const saved = await readFile(file, 'utf8').then(JSON.parse).catch(() => null);
  if (saved?.secret) return { secret: saved.secret, file };
  const secret = randomBytes(24).toString('base64url');
  await mkdir(stateDir, { recursive: true, mode: 0o700 });
  await writeFile(file, JSON.stringify({ secret }) + '\n', { mode: 0o600 });
  return { secret, file };
}

const { secret, file } = await serverSecret();

// Session tokens are asked for over plain HTTP, then put in the WebSocket URL because a WebSocket
// client cannot set headers. Each is good for one connection and ten minutes.
const tokens = new Map(); // token → { language, voice, expires }
const TOKEN_MS = 10 * 60_000;
const sweep = setInterval(() => {
  const now = Date.now();
  for (const [token, entry] of tokens) if (entry.expires <= now) tokens.delete(token);
}, 60_000);
sweep.unref();

const reply = (res, status, body) => {
  res.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store' });
  res.end(JSON.stringify(body));
};

const server = http.createServer((req, res) => {
  const url = new URL(req.url ?? '/', 'http://local-voice');
  const [, scope, given, action] = url.pathname.split('/');
  const ok = scope === 'voice' && typeof given === 'string' && given.length === secret.length && timingSafeEqual(Buffer.from(given), Buffer.from(secret));
  if (!ok) return reply(res, 404, { error: 'not found' });
  if (req.method === 'GET' && action === 'token') {
    const token = randomBytes(24).toString('base64url');
    const language = url.searchParams.get('language') || undefined;
    const asked = url.searchParams.get('voice') || voice;
    tokens.set(token, { language, voice: asked, expires: Date.now() + TOKEN_MS });
    log({ event: 'token', language: language ?? null, voice: asked ?? null });
    return reply(res, 200, { value: token, model, local_tools: LOCAL_TOOLS });
  }
  if (req.method === 'GET' && action === 'health') {
    if (qwen) return reply(res, 200, { ok: Boolean(qwenKey), model: qwenModel, mock: false, qwen: true, version: 'local-voice' });
    const backend = makeBackend();
    return reply(res, 200, { ...backend.health(), version: 'local-voice' });
  }
  return reply(res, 404, { error: 'not found' });
});

const sockets = new WebSocketServer({ noServer: true, maxPayload: 8 << 20 });

server.on('upgrade', (req, socket, head) => {
  const url = new URL(req.url ?? '/', 'http://local-voice');
  const parts = url.pathname.split('/');
  const [, scope, given, action] = parts;
  const ok = scope === 'voice' && typeof given === 'string' && given.length === secret.length && timingSafeEqual(Buffer.from(given), Buffer.from(secret));
  if (!ok || action !== 'ws' || parts.length !== 4) {
    socket.write('HTTP/1.1 404 Not Found\r\nconnection: close\r\n\r\n');
    return socket.destroy();
  }
  const token = url.searchParams.get('session') ?? '';
  const entry = tokens.get(token);
  if (!entry || entry.expires <= Date.now()) {
    socket.write('HTTP/1.1 401 Unauthorized\r\nconnection: close\r\n\r\n');
    return socket.destroy();
  }
  tokens.delete(token); // one connection per token
  sockets.handleUpgrade(req, socket, head, ws => {
    const session = qwen
      ? new QwenSession({
          ws,
          key: qwenKey,
          model: qwenModel,
          url: qwenUrl,
          workspace: qwenWorkspace,
          region: qwenRegion,
          language: entry.language,
          languageName: languageName(entry.language),
          voice: entry.voice ?? voice,
          log: fields => log(fields),
        })
      : new Session({
          ws,
          backend: makeBackend(),
          language: entry.language,
          languageName: languageName(entry.language),
          voice: entry.voice,
          log: fields => log(fields),
        });
    ws.on('close', () => log({ event: 'session-close', id: session.id }));
  });
});

server.listen(port, host, () => {
  const addresses = Object.values(networkInterfaces()).flat().filter(a => a?.family === 'IPv4' && !a.internal).map(a => a.address);
  const address = `ws://${addresses[0] ?? '127.0.0.1'}:${server.address().port}/voice/${secret}`;
  log({ event: 'ready', port: server.address().port, addresses, address, secretFile: file, model, mock, ...(qwen ? { qwen: true } : {}) });
  if (!mock && !qwen) log({ event: 'adapters', stt: Boolean(stt.url), llm: Boolean(llm.url), tts: Boolean(tts.url) });
  if (qwen) log({ event: 'qwen', model: qwenModel, region: qwenRegion, endpoint: qwenUrl ? 'override' : 'workspace' });
});

const stop = () => {
  clearInterval(sweep);
  for (const client of sockets.clients) client.close();
  sockets.close();
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 2000).unref();
};
process.on('SIGINT', stop);
process.on('SIGTERM', stop);
