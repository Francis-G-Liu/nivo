import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { mkdtemp, readFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { root } from '../src/config.mjs';
import { silencePcm, tonePcm } from '../src/local-voice/protocol.mjs';

// The local voice server in mock mode, as the Poki app reaches it.
async function server(t) {
  const state = await mkdtemp(join(tmpdir(), 'local-voice-'));
  const child = spawn(process.execPath, [join(root, 'bin/local-voice.mjs'), '--port', '0', '--host', '127.0.0.1', '--mock'], { env: { ...process.env, POKI_MCP_STATE_DIR: state }, stdio: ['ignore', 'pipe', 'inherit'] });
  const exited = once(child, 'exit');
  t.after(async () => { child.kill(); await exited; });
  const lines = createInterface({ input: child.stdout });
  const [line] = await once(lines, 'line');
  const ready = JSON.parse(line);
  assert.equal(ready.event, 'ready', line);
  assert.equal(ready.mock, true);
  const { secret } = JSON.parse(await readFile(join(state, 'local-voice.json'), 'utf8'));
  const base = `http://127.0.0.1:${ready.port}/voice/${secret}`;
  const api = path => fetch(`${base}${path}`).then(async response => ({ status: response.status, body: await response.json().catch(() => null) }));
  return { ready, secret, base, api };
}

// A connection that keeps every frame, so a test can walk the events in the order the app sees them.
async function connect(t, s) {
  const { body: token } = await s.api('/token?language=zh-Hans');
  const ws = new WebSocket(`ws://127.0.0.1:${s.ready.port}/voice/${s.secret}/ws?session=${token.value}`);
  ws.binaryType = 'arraybuffer';
  const frames = [];
  let wake = () => {};
  ws.addEventListener('message', message => {
    if (typeof message.data === 'string') frames.push({ event: JSON.parse(message.data) });
    else frames.push({ audio: message.data.byteLength });
    wake();
  });
  await once(ws, 'open');
  t.after(() => ws.close());

  let at = 0;
  const next = (timeout = 5000) => new Promise((resolve, reject) => {
    const check = () => { if (at < frames.length) { wake = () => {}; resolve(frames[at++]); } };
    const timer = setTimeout(() => { wake = () => {}; reject(new Error(`no frame in ${timeout} ms; events so far: ${frames.map(f => f.event?.type ?? `audio ${f.audio}`).join(', ')}`)); }, timeout);
    wake = () => { clearTimeout(timer); check(); };
    check();
  });
  const until = async (type, timeout) => {
    while (true) {
      const frame = await next(timeout);
      if (frame.event?.type === type) return frame.event;
    }
  };
  return { ws, next, until, frames, send: event => ws.send(JSON.stringify(event)) };
}

const frame = pcm => new Uint8Array(pcm.buffer, pcm.byteOffset, pcm.byteLength);

test('the local voice server hides everything behind an unknown secret', async t => {
  const s = await server(t);
  assert.equal((await fetch(`http://127.0.0.1:${s.ready.port}/voice/not-the-secret/token`)).status, 404);
  assert.equal((await s.api('/health')).status, 200);
});

test('a local session offers the phone one token and the four tools it runs itself', async t => {
  const s = await server(t);
  const { status, body } = await s.api('/token?language=zh-Hans&voice=test');
  assert.equal(status, 200);
  assert.match(body.value, /^[\w-]{32,}$/);
  assert.equal(body.model, 'mock-realtime');
  assert.deepEqual(body.local_tools, ['get_ios_version', 'look', 'open_app', 'do']);
});

test('a spoken turn runs a tool on the phone and answers with speech', async t => {
  const s = await server(t);
  const c = await connect(t, s);
  assert.equal((await c.next()).event.type, 'session.created');

  c.ws.send(frame(tonePcm(0.8)));
  c.ws.send(frame(silencePcm(0.8)));

  assert.equal((await c.until('input_audio_buffer.speech_started')).type, 'input_audio_buffer.speech_started');
  assert.equal((await c.until('input_audio_buffer.speech_stopped')).type, 'input_audio_buffer.speech_stopped');
  const heard = await c.until('conversation.item.input_audio_transcription.completed');
  assert.equal(heard.transcript, '打开设置');
  await c.until('response.created');
  const call = await c.until('response.output_item.done');
  assert.equal(call.item.type, 'function_call');
  assert.equal(call.item.name, 'open_app');
  assert.equal(JSON.parse(call.item.arguments).app, '设置');
  assert.equal((await c.until('response.done')).response.status, 'completed');

  // The phone ran open_app and sends its answer, then asks for the reply.
  c.send({ type: 'conversation.item.create', item: { type: 'function_call_output', call_id: call.item.call_id, output: '{"ok":true,"screen":"设置"}' } });
  c.send({ type: 'response.create' });

  await c.until('response.created');
  assert.equal((await c.until('response.output_audio_transcript.done')).transcript, '设置已经打开了。');
  await c.until('output_audio_buffer.started');
  const before = c.frames.length;
  let audio = 0;
  while (true) {
    const f = await c.next();
    if (f.event?.type === 'output_audio_buffer.stopped') break;
    if (f.audio) audio += f.audio;
  }
  assert.ok(audio > 0, 'the mock answer is played');
  assert.equal((await c.until('response.done')).response.status, 'completed');
  assert.ok(c.frames.length > before);
});

test('text audio sent by the app is a whole turn, for testing without a microphone', async t => {
  const s = await server(t);
  const c = await connect(t, s);
  await c.next(); // session.created

  c.send({ type: 'conversation.item.create', item: { type: 'message', role: 'user', content: [{ type: 'input_audio', audio: tonePcm(0.2).toString('base64') }] } });
  c.send({ type: 'response.create' });

  assert.equal((await c.until('conversation.item.input_audio_transcription.completed')).transcript, '打开设置');
  assert.equal((await c.until('response.output_item.done')).item.name, 'open_app');
});

test('speaking over an answer stops it', async t => {
  const s = await server(t);
  const c = await connect(t, s);
  await c.next(); // session.created

  // Straight to an answer: a turn with no tool call, so audio starts at once.
  c.send({ type: 'conversation.item.create', item: { type: 'message', role: 'user', content: [{ type: 'input_audio', audio: tonePcm(0.2).toString('base64') }] } });
  c.send({ type: 'response.create' });
  await c.until('conversation.item.input_audio_transcription.completed');
  // The mock asks for open_app first; answer it so the next turn speaks.
  const call = await c.until('response.output_item.done');
  c.send({ type: 'conversation.item.create', item: { type: 'function_call_output', call_id: call.item.call_id, output: '{"ok":true}' } });
  c.send({ type: 'response.create' });
  await c.until('output_audio_buffer.started');

  c.send({ type: 'response.cancel' });
  assert.equal((await c.until('output_audio_buffer.cleared')).type, 'output_audio_buffer.cleared');
  assert.equal((await c.until('response.done')).response.status, 'cancelled');

  const heard = c.frames.filter(f => f.audio).length;
  await new Promise(resolve => setTimeout(resolve, 300));
  assert.equal(c.frames.filter(f => f.audio).length, heard, 'no audio after the clear');
  assert.ok(!c.frames.some(f => f.event?.type === 'output_audio_buffer.stopped'), 'a cancelled answer never says it stopped');
});

test('a WebSocket with a token that was not minted is refused', async t => {
  const s = await server(t);
  const ws = new WebSocket(`ws://127.0.0.1:${s.ready.port}/voice/${s.secret}/ws?session=made-up`);
  ws.addEventListener('error', () => {}); // the refusal itself is the point
  const ended = new Promise(resolve => { ws.addEventListener('close', resolve); ws.addEventListener('error', resolve); });
  await Promise.race([ended, new Promise((_, reject) => setTimeout(() => reject(new Error('the socket stayed open')), 3000))]);
  assert.notEqual(ws.readyState, WebSocket.OPEN);
});
