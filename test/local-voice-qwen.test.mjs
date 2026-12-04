import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { mkdtemp, readFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { WebSocketServer } from 'ws';
import { root } from '../src/config.mjs';
import { resampleMono, silencePcm, tonePcm } from '../src/local-voice/protocol.mjs';
import { qwenEndpoint, qwenSessionUpdate } from '../src/local-voice/qwen.mjs';

// A stand-in for Alibaba Cloud's realtime endpoint: it records what the bridge sends and answers with
// the events the bridge translates back to the app.
async function fakeQwen(t, { rejectUpdate = false, ackDelay = 0 } = {}) {
  const wss = new WebSocketServer({ port: 0, host: '127.0.0.1' });
  await once(wss, 'listening');
  const sessions = [];
  wss.on('connection', (ws, req) => {
    const session = { ws, headers: req.headers, events: [], audio: [], waiters: [], timeline: [] };
    sessions.push(session);
    session.send = event => ws.send(JSON.stringify(event));
    ws.on('message', data => {
      const event = JSON.parse(data.toString());
      session.timeline.push(event.type);
      if (event.type === 'input_audio_buffer.append') session.audio.push(Buffer.from(event.audio, 'base64'));
      session.events.push(event);
      // The configuration update is acknowledged, as the real service does before audio flows, or
      // refused the way a validation failure is: with an error event and no session.updated.
      if (event.type === 'session.update') {
        const answer = () => {
          if (ws.readyState !== ws.OPEN) return;
          session.timeline.push(rejectUpdate ? 'reject' : 'ack');
          session.send(rejectUpdate
            ? { type: 'error', error: { type: 'invalid_request_error', message: 'session.update refused', param: 'session' } }
            : { type: 'session.updated', session: { id: 'sess_1' } });
        };
        if (ackDelay) setTimeout(answer, ackDelay); else answer();
      }
      for (const wake of session.waiters.splice(0)) wake();
    });
    // Qwen starts every connection with session.created; the bridge configures from it.
    session.send({ type: 'session.created', session: { id: 'sess_1' } });
  });
  t.after(async () => {
    for (const client of wss.clients) client.terminate();
    await new Promise(resolve => wss.close(resolve));
  });
  return { sessions, url: `ws://127.0.0.1:${wss.address().port}/api-ws/v1/realtime?model=test-model` };
}

/** The bridge opens its upstream socket right after the app connects; wait for it. */
async function sessionOf(upstream, timeout = 5000) {
  const deadline = Date.now() + timeout;
  while (!upstream.sessions.length) {
    if (Date.now() > deadline) throw new Error('the bridge never opened the Qwen connection');
    await new Promise(resolve => setTimeout(resolve, 20));
  }
  return upstream.sessions[0];
}

// The Qwen bridge, as the Nivo app reaches it.
async function server(t, upstream) {
  const state = await mkdtemp(join(tmpdir(), 'local-voice-qwen-'));
  const child = spawn(process.execPath, [join(root, 'bin/local-voice.mjs'), '--qwen', '--port', '0', '--host', '127.0.0.1'], {
    env: {
      ...process.env,
      NIVO_MCP_STATE_DIR: state,
      DASHSCOPE_API_KEY: 'test-key',
      LOCAL_VOICE_QWEN_URL: upstream.url,
      LOCAL_VOICE_QWEN_MODEL: 'test-model',
    },
    stdio: ['ignore', 'pipe', 'inherit'],
  });
  const exited = once(child, 'exit');
  const lines = createInterface({ input: child.stdout });
  t.after(async () => {
    if (child.exitCode === null) child.kill('SIGKILL');
    lines.close();
    await exited;
  });
  const [line] = await once(lines, 'line');
  const ready = JSON.parse(line);
  assert.equal(ready.event, 'ready', line);
  assert.equal(ready.qwen, true);
  const { secret } = JSON.parse(await readFile(join(state, 'local-voice.json'), 'utf8'));
  const base = `http://127.0.0.1:${ready.port}/voice/${secret}`;
  const api = path => fetch(`${base}${path}`).then(async response => ({ status: response.status, body: await response.json().catch(() => null) }));
  return { ready, secret, api };
}

// The app's end of the connection, keeping every frame in order.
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
    const timer = setTimeout(() => { wake = () => {}; reject(new Error(`no frame in ${timeout} ms; frames so far: ${frames.map(f => f.event?.type ?? `audio ${f.audio}`).join(', ')}`)); }, timeout);
    wake = () => { clearTimeout(timer); check(); };
    check();
  });
  const until = async (type, timeout) => {
    while (true) {
      const frame = await next(timeout);
      if (frame.event?.type === type) return frame.event;
    }
  };
  return { ws, next, until, frames, send: event => ws.send(JSON.stringify(event)), audio: bytes => ws.send(bytes) };
}

const frame = pcm => new Uint8Array(pcm.buffer, pcm.byteOffset, pcm.byteLength);

/** Waits until `check()` is true, waking on any upstream event. */
async function waitFor(session, check, timeout = 5000) {
  const deadline = Date.now() + timeout;
  while (!check()) {
    if (Date.now() > deadline) throw new Error('the bridge sent nothing upstream in time');
    await new Promise(resolve => {
      session.waiters.push(resolve);
      setTimeout(resolve, 50);
    });
  }
}

test('the handshake carries the language, the voice, server VAD and the phone tools', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  assert.equal((await c.next()).event.type, 'session.created');
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));
  const update = session.events.find(e => e.type === 'session.update' && e.session.tools);
  assert.ok(!session.events.some(e => e.type === 'session.update' && e.session.input_audio_transcription), 'transcription is already on by default');
  assert.match(session.headers.authorization, /^Bearer test-key$/);
  assert.equal(update.session.audio.output.voice, 'Tina');
  assert.equal(update.session.audio.input.format.sample_rate, 16_000);
  assert.equal(update.session.audio.input.format.channels, 1);
  assert.equal(update.session.audio.output.format.sample_rate, 24_000);
  assert.deepEqual(update.session.modalities, ['audio', 'text']);
  assert.equal(update.session.turn_detection.type, 'semantic_vad');
  assert.deepEqual(update.session.tools.map(tool => tool.function.name), ['get_ios_version', 'look', 'open_app', 'do']);
  assert.match(update.session.instructions, /Chinese/);
});

test('audio waits for session.updated before it goes upstream', async t => {
  const upstream = await fakeQwen(t, { ackDelay: 300 });
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  // The phone streams microphone frames as soon as the bridge's first frame arrives.
  c.audio(frame(tonePcm(0.3)));
  await waitFor(session, () => session.timeline.includes('ack'));
  await waitFor(session, () => session.audio.length >= 1);
  const ackAt = session.timeline.indexOf('ack');
  assert.deepEqual(session.timeline.slice(0, ackAt).filter(type => type !== 'session.update'), [],
    'nothing but the configuration goes out before its acknowledgement');
});

test('speech is resampled to 16 kHz, a tool call runs on the phone, and the answer plays', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  // 1.3 s of microphone audio at the app's 24 kHz: the model receives 16 kHz.
  c.audio(frame(tonePcm(0.8)));
  c.audio(frame(silencePcm(0.5)));
  await waitFor(session, () => session.audio.length >= 2);
  const heard = Buffer.concat(session.audio);
  assert.ok(Math.abs(heard.length - Math.round((0.8 + 0.5) * 16_000) * 2) <= 8, `model heard ${heard.length} bytes`);

  // 2. The model hears a turn, asks for a tool and finishes the response.
  session.send({ type: 'input_audio_buffer.speech_started' });
  session.send({ type: 'input_audio_buffer.speech_stopped' });
  session.send({ type: 'conversation.item.input_audio_transcription.completed', transcript: '打开设置' });
  session.send({ type: 'response.created', response: { id: 'resp_1', status: 'in_progress' } });
  session.send({ type: 'response.output_item.done', item: { type: 'function_call', call_id: 'call_1', name: 'open_app', arguments: '{"app":"设置"}' } });
  session.send({ type: 'response.done', response: { id: 'resp_1', status: 'completed' } });

  assert.equal((await c.until('input_audio_buffer.speech_started')).type, 'input_audio_buffer.speech_started');
  assert.equal((await c.until('input_audio_buffer.speech_stopped')).type, 'input_audio_buffer.speech_stopped');
  assert.equal((await c.until('conversation.item.input_audio_transcription.completed')).transcript, '打开设置');
  await c.until('response.created');
  const call = await c.until('response.output_item.done');
  assert.equal(call.item.name, 'open_app');
  assert.equal(call.item.arguments, '{"app":"设置"}');
  assert.equal((await c.until('response.done')).response.status, 'completed');

  // 3. The phone ran open_app and sends the result, then asks for the reply.
  c.send({ type: 'conversation.item.create', item: { type: 'function_call_output', call_id: 'call_1', output: '{"ok":true,"screen":"设置"}' } });
  c.send({ type: 'response.create', event_id: 'ask-1' });
  await waitFor(session, () => session.events.some(e => e.type === 'conversation.item.create' && e.item?.type === 'function_call_output'));
  await waitFor(session, () => session.events.some(e => e.type === 'response.create'));
  assert.equal(session.events.find(e => e.type === 'conversation.item.create').item.output, '{"ok":true,"screen":"设置"}');

  // 4. The answer streams as 24 kHz audio the app plays as binary frames.
  session.send({ type: 'response.created', response: { id: 'resp_2', status: 'in_progress' } });
  const answer = tonePcm(0.4);
  session.send({ type: 'response.audio.delta', delta: answer.toString('base64') });
  session.send({ type: 'response.audio_transcript.done', transcript: '设置已经打开了。' });
  session.send({ type: 'response.done', response: { id: 'resp_2', status: 'completed' } });

  await c.until('response.created');
  await c.until('output_audio_buffer.started');
  let audio = 0;
  let stopped = false;
  let spoken = null;
  let done = null;
  while (!done) {
    const f = await c.next();
    if (f.event?.type === 'output_audio_buffer.stopped') stopped = true;
    else if (f.event?.type === 'response.output_audio_transcript.done') spoken = f.event.transcript;
    else if (f.audio) audio += f.audio;
    else if (f.event?.type === 'response.done') done = f.event;
  }
  assert.ok(Math.abs(audio - answer.length) <= 4, `the app played ${audio} bytes of ${answer.length}`);
  assert.equal(spoken, '设置已经打开了。');
  assert.equal(done.response.status, 'completed');
  assert.ok(stopped, 'the end of the audio is announced');
});

test('speaking over the answer clears what the app is playing', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  session.send({ type: 'response.created', response: { id: 'resp_1', status: 'in_progress' } });
  session.send({ type: 'response.audio.delta', delta: tonePcm(0.4).toString('base64') });
  await c.until('output_audio_buffer.started');
  await c.next(); // some audio

  // The model's own VAD hears the person and interrupts the answer.
  session.send({ type: 'input_audio_buffer.speech_started' });
  assert.equal((await c.until('output_audio_buffer.cleared')).type, 'output_audio_buffer.cleared');
  assert.equal((await c.until('input_audio_buffer.speech_started')).type, 'input_audio_buffer.speech_started');
  await waitFor(session, () => session.events.some(e => e.type === 'response.cancel'));
  session.send({ type: 'response.done', response: { id: 'resp_1', status: 'cancelled' } });
  assert.equal((await c.until('response.done')).response.status, 'cancelled');
  const heard = c.frames.filter(f => f.audio).length;
  await new Promise(resolve => setTimeout(resolve, 200));
  assert.equal(c.frames.filter(f => f.audio).length, heard, 'no audio after the clear');
});

test('the app stopping the answer cancels the model’s response', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  session.send({ type: 'response.created', response: { id: 'resp_1', status: 'in_progress' } });
  session.send({ type: 'response.audio.delta', delta: tonePcm(0.2).toString('base64') });
  await c.until('output_audio_buffer.started');

  // VoiceModel.stopTalking sends both events; they become one upstream cancel.
  c.send({ type: 'response.cancel' });
  c.send({ type: 'output_audio_buffer.clear' });
  await waitFor(session, () => session.events.some(e => e.type === 'response.cancel'));
  assert.equal(session.events.filter(e => e.type === 'response.cancel').length, 1, 'one cancel for both stop signals');
  session.send({ type: 'response.done', response: { id: 'resp_1', status: 'incomplete' } });
  assert.equal((await c.until('output_audio_buffer.cleared')).type, 'output_audio_buffer.cleared');
  assert.equal((await c.until('response.done')).response.status, 'incomplete');
});

test('a model error reaches the app as an error event', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  session.send({ type: 'error', error: { type: 'invalid_request_error', message: 'audio too long' } });
  const error = await c.until('error');
  assert.equal(error.error.message, 'audio too long');
});

test('resampling keeps duration and a steady signal', () => {
  const second = Buffer.alloc(24_000 * 2);
  for (let i = 0; i < 24_000; i++) second.writeInt16LE(1000, i * 2);
  const down = resampleMono(second, 24_000, 16_000);
  assert.equal(down.length, 16_000 * 2);
  const up = resampleMono(second, 24_000, 48_000);
  assert.equal(up.length, 48_000 * 2);
  assert.equal(down.readInt16LE(100), 1000);
});

test('the session configuration leaves transcription at the service default', () => {
  const plain = qwenSessionUpdate({ languageName: 'Chinese', voice: '' });
  assert.equal(plain.session.input_audio_transcription, undefined);
  assert.equal(plain.session.audio.output.voice, 'Tina');
});

test('the realtime address is the workspace-bound host; an override wins', () => {
  assert.equal(qwenEndpoint('test-model', { workspace: 'ws-123', region: 'cn-beijing' }),
    'wss://ws-123.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime?model=test-model');
  assert.equal(qwenEndpoint('test-model', { workspace: 'ws-123', region: 'ap-southeast-1' }),
    'wss://ws-123.ap-southeast-1.maas.aliyuncs.com/api-ws/v1/realtime?model=test-model');
  assert.equal(qwenEndpoint('test-model', { url: 'ws://127.0.0.1:9/api-ws/v1/realtime' }), 'ws://127.0.0.1:9/api-ws/v1/realtime');
});

test('a system note becomes part of the instructions, not a conversation item', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  c.send({ type: 'conversation.item.create', item: { type: 'message', role: 'system', content: [{ type: 'input_text', text: 'This continues a conversation from a few minutes ago.' }] } });
  await waitFor(session, () => session.events.some(e => e.type === 'session.update' && /This continues a conversation/.test(e.session.instructions ?? '')));
  assert.ok(!session.events.some(e => e.type === 'conversation.item.create' && e.item?.role === 'system'));
});

test('a screenshot is dropped instead of being sent in the wrong shape', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  const before = session.events.length;
  c.send({ type: 'conversation.item.create', item: { type: 'message', role: 'user', content: [{ type: 'input_image', image_url: 'data:image/jpeg;base64,AAAA' }] } });
  await new Promise(resolve => setTimeout(resolve, 150));
  assert.equal(session.events.length, before, 'nothing about the image goes upstream');
});

test('recorded speech goes up as 16 kHz audio and VAD, not response.create, answers it', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  c.send({ type: 'conversation.item.create', item: { type: 'message', role: 'user', content: [{ type: 'input_audio', audio: tonePcm(0.2).toString('base64') }] } });
  c.send({ type: 'response.create' });
  await waitFor(session, () => session.audio.length >= 1);
  await new Promise(resolve => setTimeout(resolve, 150));
  assert.equal(session.events.filter(e => e.type === 'response.create').length, 0, 'the server VAD answers recorded speech');
  const heard = Buffer.concat(session.audio);
  assert.ok(Math.abs(heard.length - Math.round(0.2 * 16_000) * 2) <= 8, `model heard ${heard.length} bytes`);
});

test('a reconnect note and its response.create still reach the model', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  c.send({ type: 'conversation.item.create', item: { type: 'message', role: 'system', content: [{ type: 'input_text', text: 'While the connection was down, open_app finished.' }] } });
  c.send({ type: 'response.create' });
  await waitFor(session, () => session.events.some(e => e.type === 'response.create'));
  assert.ok(session.events.some(e => e.type === 'session.update' && /While the connection was down/.test(e.session.instructions ?? '')));
});

test('a rejected session configuration ends the conversation instead of sending audio', async t => {
  const upstream = await fakeQwen(t, { rejectUpdate: true, ackDelay: 250 });
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  c.audio(frame(tonePcm(0.3))); // microphone frames arrive during the handshake window
  const error = await c.until('error');
  assert.match(error.error.message, /session\.update refused/);
  const session = await sessionOf(upstream);
  await new Promise(resolve => setTimeout(resolve, 200));
  assert.equal(session.audio.length, 0, 'no audio is fed into a session the service refused');
  assert.ok(!session.timeline.includes('input_audio_buffer.append'));
});

test('a busy response slot retries only response.create after the blocking response ends', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  c.send({ type: 'conversation.item.create', item: { type: 'function_call_output', call_id: 'call_1', output: '{"ok":true}' } });
  c.send({ type: 'response.create' });
  await waitFor(session, () => session.events.some(e => e.type === 'response.create'));
  session.send({ type: 'error', error: { type: 'invalid_request_error', message: 'Conversation already has a pending response request' } });
  await new Promise(resolve => setTimeout(resolve, 150));
  assert.equal(c.frames.filter(f => f.event?.type === 'error').length, 0, 'the busy retry is silent');

  session.send({ type: 'response.done', response: { id: 'resp_blocking', status: 'completed' } });
  await waitFor(session, () => session.events.filter(e => e.type === 'response.create').length === 2);
  assert.equal(session.events.filter(e => e.type === 'conversation.item.create').length, 1, 'the tool result is not resent');
});

test('a cancel refused with "no active response" is not an error in the conversation', async t => {
  const upstream = await fakeQwen(t);
  const s = await server(t, upstream);
  const c = await connect(t, s);
  await c.next(); // session.created
  const session = await sessionOf(upstream);
  await waitFor(session, () => session.events.some(e => e.type === 'session.update'));

  session.send({ type: 'response.created', response: { id: 'resp_1', status: 'in_progress' } });
  session.send({ type: 'response.audio.delta', delta: tonePcm(0.2).toString('base64') });
  await c.until('output_audio_buffer.started');
  c.send({ type: 'response.cancel' });
  await waitFor(session, () => session.events.some(e => e.type === 'response.cancel'));
  // The service had already ended the response itself and refuses the cancel.
  session.send({ type: 'error', error: { type: 'invalid_request_error', message: 'no active response' } });
  await new Promise(resolve => setTimeout(resolve, 150));
  assert.equal(c.frames.filter(f => f.event?.type === 'error').length, 0);
});
