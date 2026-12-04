// One Qwen realtime conversation: the Nivo app's WebSocket on one side, Alibaba Cloud's
// Qwen3.8-Omni-Flash-Realtime on the other.
//
// The app speaks the OpenAI Realtime event names over its socket (protocol.mjs). DashScope's realtime
// API names the events this bridge needs the same way, so each event is translated one to one:
// microphone audio is resampled from the app's 24 kHz to the model's 16 kHz and appended, the model's
// answer audio is sent back as 20 ms binary frames, and tool calls still run on the iPhone — the
// bridge only carries them between the two sockets. Speech, thinking and speech synthesis happen at
// Alibaba Cloud.

import WebSocket from 'ws';
import { TOOL_SPECS, instructions } from './backends.mjs';
import { chunks, resampleMono, sessionCreated, transcriptDone, textOf, userAdded,
         outputStarted, outputStopped, outputCleared, errorEvent } from './protocol.mjs';

/** The app's audio, and the rate Qwen3.8 takes for input and gives for output (24 kHz is fixed). */
const PHONE_RATE = 24_000;
const QWEN_INPUT_RATE = 16_000;
const QWEN_OUTPUT_RATE = 24_000;
/** Qwen's examples append 100 ms of audio per message; the phone sends 20 ms frames. */
const APPEND_BYTES = (QWEN_INPUT_RATE * 2 * 100) / 1000;

/**
 * Qwen3.8 is served only from the business-space-bound host, not the legacy dashscope.aliyuncs.com
 * one: wss://{workspace}.{region}.maas.aliyuncs.com/api-ws/v1/realtime?model=… . LOCAL_VOICE_QWEN_URL
 * overrides it for tests and for accounts whose console shows a different host.
 */
export const qwenEndpoint = (model, { url, workspace, region = 'cn-beijing' } = {}) =>
  url ?? `wss://${workspace}.${region}.maas.aliyuncs.com/api-ws/v1/realtime?model=${encodeURIComponent(model)}`;

/** The session.update that starts a conversation: language, voice, audio formats, server VAD and
 * the phone's tools. Qwen3.8 takes the nested audio fields; `voice` alone is the legacy form. */
export function qwenSessionUpdate({ languageName, voice, customInstructions }) {
  return {
    type: 'session.update',
    session: {
      // The docs' supported-combinations error lists ['text'] and ['audio', 'text']; match it exactly.
      modalities: ['audio', 'text'],
      instructions: customInstructions ?? instructions(languageName),
      audio: {
        input: {
          format: {
            type: 'pcm', sample_rate: QWEN_INPUT_RATE, sample_format: 's16le',
            channels: 1, packing: 'interleaved', channel_layout: 'mono',
          },
        },
        output: { format: { type: 'pcm', sample_rate: QWEN_OUTPUT_RATE }, voice: voice || 'Tina' },
      },
      // Semantic VAD is what Alibaba recommends for Qwen3.8; 500 ms of quiet still ends a turn
      // quickly for short commands. The service auto-commits audio and auto-creates the response.
      // Input transcription is on by default (model qwen3-asr-flash-realtime), so it is not sent.
      turn_detection: { type: 'semantic_vad', threshold: 0.5, silence_duration_ms: 500 },
      tools: TOOL_SPECS,
    },
  };
}

export class QwenSession {
  constructor({ ws, key, model = 'qwen3.8-omni-flash-realtime', url, workspace, region, language, languageName, voice, log = () => {} }) {
    this.ws = ws;
    this.key = key;
    this.model = model;
    this.url = url;
    this.workspace = workspace;
    this.region = region;
    this.language = language;
    this.languageName = languageName ?? language;
    this.voice = voice;
    this.log = log;
    this.id = `qwen-${Math.random().toString(36).slice(2, 10)}`;
    this.closed = false;
    this.upOpen = false;
    this.configSent = false;
    this.configured = false;       // session.updated arrived; audio and events wait for it
    this.configureTimer = null;
    this.openTimer = null;
    this.queued = [];              // phone frames and events that arrived before the model answered
    this.queuedBytes = 0;
    this.pendingAudio = null;      // 16 kHz PCM on its way to the next 100 ms append
    this.appendTimer = null;
    this.response = null;          // { active, audio, transcript, transcriptSent }
    this.callsSent = new Set();    // function calls the app already has, by call_id
    this.audioTurn = false;        // recorded speech is in the buffer; server VAD answers that turn
    this.pendingCreate = false;    // a response.create is out and response.created has not arrived
    this.busyCreate = false;       // that response.create hit "another response is in progress"
    this.createRetried = false;
    this.carry = Buffer.alloc(0);  // an output delta that ended mid-sample
    this.baseInstructions = instructions(this.languageName);
    this.notes = [];               // VoiceModel's system notes: Qwen takes them as instructions
    this.bytesIn = 0;
    this.bytesOut = 0;
    this.up = null;

    ws.on('message', (data, isBinary) => {
      if (isBinary) return this.audio(data);
      let incoming;
      try { incoming = JSON.parse(data.toString('utf8')); } catch { return this.send(errorEvent('the event is not JSON')); }
      this.fromPhone(incoming);
    });
    ws.on('close', () => this.close());
    ws.on('error', error => this.log({ event: 'session-error', id: this.id, message: error.message }));

    this.send(sessionCreated(this.id, this.model));
    this.connect();
    this.log({ event: 'session-open', id: this.id, model: this.model, provider: 'qwen' });
  }

  // MARK: the model's socket

  connect() {
    const endpoint = qwenEndpoint(this.model, { url: this.url, workspace: this.workspace, region: this.region });
    let socket;
    try {
      // The handshake timeout covers DNS, TCP, TLS and the HTTP upgrade; without it a blackholed
      // host leaves the phone hearing nothing with no error at all.
      socket = new WebSocket(endpoint, { headers: this.headers(), handshakeTimeout: 15_000 });
    } catch (error) {
      return this.fail(`cannot open the Qwen connection: ${error.message}`);
    }
    this.up = socket;
    socket.on('open', () => {
      this.upOpen = true;
      this.log({ event: 'qwen-open', id: this.id, model: this.model });
      // Qwen sends session.created first; the configuration goes out from that event. If it never
      // arrives, end the conversation instead of leaving the microphone open with no model.
      this.openTimer = setTimeout(() => this.fail('the Qwen connection opened but never started a session'), 15_000);
    });
    socket.on('message', data => {
      let incoming;
      try { incoming = JSON.parse(data.toString('utf8')); } catch { return; }
      this.fromUpstream(incoming);
    });
    socket.on('error', error => {
      this.log({ event: 'qwen-error', id: this.id, message: error.message });
      this.fail(`the Qwen connection failed: ${error.message}`);
    });
    socket.on('close', code => {
      if (this.closed) return;
      this.log({ event: 'qwen-close', id: this.id, code });
      this.fail('the Qwen connection closed');
    });
  }

  headers() {
    return { authorization: `Bearer ${this.key}` };
  }

  /** The first session.created: send the configuration, then wait for its acknowledgement. */
  configureSession() {
    if (this.configSent || this.closed) return;
    this.configSent = true;
    if (this.openTimer) clearTimeout(this.openTimer);
    this.openTimer = null;
    this.toUpstream(qwenSessionUpdate({ languageName: this.languageName, voice: this.voice, customInstructions: this.instructions() }));
    // Audio waits for session.updated: a short fallback timer could feed audio into a session whose
    // update the service rejected. If the acknowledgement never comes, end instead.
    this.configureTimer = setTimeout(() => this.fail('Qwen did not confirm the session configuration'), 15_000);
  }

  /** The session is configured: send what the phone said meanwhile, in the order it came. */
  configure() {
    if (this.configured) return;
    this.configured = true;
    if (this.configureTimer) clearTimeout(this.configureTimer);
    this.configureTimer = null;
    this.log({ event: 'qwen-configured', id: this.id });
    const queued = this.queued;
    this.queued = [];
    this.queuedBytes = 0;
    for (const item of queued) this.toUpstream(item);
  }

  /** The instructions: the voice rules plus the app's notes, which Qwen cannot take as messages. */
  instructions() {
    return this.baseInstructions + (this.notes.length ? '\n\n# Notes from the app\n' + this.notes.join('\n\n') : '');
  }

  /** A system note from VoiceModel: folded into the instructions, capped so the session keeps fitting. */
  note(text) {
    this.notes.push(text);
    while (this.notes.join('\n\n').length > 4000 && this.notes.length > 1) this.notes.shift();
    this.pushUpstream({ type: 'session.update', session: { instructions: this.instructions() } });
    this.log({ event: 'note', id: this.id, characters: text.length });
  }

  toUpstream(payload) {
    if (this.closed || !this.upOpen || !this.configSent || this.up?.readyState !== WebSocket.OPEN) return false;
    try {
      this.up.send(JSON.stringify(payload));
      return true;
    } catch (error) {
      this.log({ event: 'qwen-send-error', id: this.id, message: error.message });
      return false;
    }
  }

  // MARK: the phone's side

  send(payload) {
    if (this.closed || this.ws.readyState !== WebSocket.OPEN) return false;
    this.ws.send(JSON.stringify(payload));
    return true;
  }

  sendAudio(pcm) {
    if (this.closed || this.ws.readyState !== WebSocket.OPEN) return false;
    this.ws.send(pcm);
    return true;
  }

  audio(buffer) {
    this.bytesIn += buffer.length;
    this.appendAudio(resampleMono(buffer, PHONE_RATE, QWEN_INPUT_RATE));
    if (!this.appendTimer) {
      // A tail shorter than 100 ms still goes out promptly: server VAD needs it to end the turn.
      this.appendTimer = setTimeout(() => { this.appendTimer = null; this.flushAudio(); }, 120);
    }
  }

  /** Adds 16 kHz PCM to the next append; 100 ms (Qwen's example chunk) goes out in one message. */
  appendAudio(pcm) {
    this.pendingAudio = this.pendingAudio?.length ? Buffer.concat([this.pendingAudio, pcm]) : pcm;
    if (this.pendingAudio.length >= APPEND_BYTES) this.flushAudio();
  }

  flushAudio() {
    if (this.appendTimer) { clearTimeout(this.appendTimer); this.appendTimer = null; }
    const pcm = this.pendingAudio;
    this.pendingAudio = null;
    if (!pcm?.length) return;
    const appended = { type: 'input_audio_buffer.append', audio: pcm.toString('base64') };
    // Audio waits for session.updated: before the acknowledgement even the update might be refused.
    if (this.configured) return void this.toUpstream(appended);
    // The model's socket takes a moment to open. Keep a few seconds of speech, not an unbounded tape.
    this.queued.push(appended);
    this.queuedBytes += pcm.length;
    // Drop the oldest audio, never a tool result or a note: the cap is about the audio tape. The
    // oldest append may sit behind a queued note, so look through the whole queue.
    while (this.queuedBytes > QWEN_INPUT_RATE * 2 * 4) {
      const index = this.queued.findIndex(item => item.type === 'input_audio_buffer.append');
      if (index < 0) break;
      const [dropped] = this.queued.splice(index, 1);
      this.queuedBytes -= Buffer.from(dropped.audio, 'base64').length;
    }
  }

  fromPhone(incoming) {
    switch (incoming.type) {
      case 'conversation.item.create': {
        const item = incoming.item ?? {};
        if (item.role === 'system') {
          // Qwen's client events carry tool results and approvals, not system messages.
          const text = textOf(item);
          if (text) this.note(text);
          return;
        }
        const parts = Array.isArray(item.content) ? item.content : [];
        if (parts.some(part => part?.type === 'input_image')) {
          // Qwen takes images through a separate, size-capped buffer; the screen's element text is
          // already in the tool result, so the screenshot is dropped rather than sent wrongly.
          this.log({ event: 'image-dropped', id: this.id });
          return;
        }
        const audio = QwenSession.inputAudio(item);
        if (audio) {
          // Recorded speech from a test run (DEBUG say): appended like microphone audio. The server's
          // VAD ends that turn and answers it, so a following response.create must not be forwarded.
          this.audioTurn = true;
          this.appendAudio(resampleMono(audio, PHONE_RATE, QWEN_INPUT_RATE));
          this.flushAudio();
          return;
        }
        if (item.type === 'function_call_output') this.audioTurn = false;
        this.pushUpstream(incoming);
        return;
      }
      case 'response.create':
        // Ordinary spoken turns are answered by VAD itself. response.create arrives after a tool
        // result or a reconnect note; after recorded speech it would double-trigger, so it is dropped.
        if (this.audioTurn) { this.audioTurn = false; return; }
        this.pendingCreate = true;
        this.createRetried = false;
        this.pushUpstream(incoming);
        return;
      case 'response.cancel':
      case 'output_audio_buffer.clear':
        // VoiceModel.stopTalking sends both; one guarded cancel per active response is enough.
        this.cancelResponse();
        return;
      case 'conversation.item.delete':
        return; // screenshot housekeeping; the model never saw the image
      default:
        return; // unknown events are ignored, as the Realtime API ignores extras
    }
  }

  /** The 24 kHz PCM inside a `conversation.item.create` with `input_audio`, if there is any. */
  static inputAudio(item) {
    const parts = Array.isArray(item.content) ? item.content : [];
    const pieces = parts.filter(part => part?.type === 'input_audio' && typeof part.audio === 'string')
      .map(part => Buffer.from(part.audio, 'base64'));
    return pieces.length ? Buffer.concat(pieces) : null;
  }

  /** Everything upstream before session.updated waits in `queued`, in order. */
  pushUpstream(payload) {
    if (this.configured) return void this.toUpstream(payload);
    this.queued.push(payload);
  }

  // MARK: the model's events

  fromUpstream(incoming) {
    switch (incoming.type) {
      case 'session.created':
        this.configureSession();
        return;
      case 'session.updated':
        this.configure();
        return;
      case 'rate_limits.updated':
        return;
      case 'input_audio_buffer.speech_started':
        // The person spoke over the answer. Qwen may interrupt by itself, but do not rely on it:
        // cancel the response once, tell the app to drop its audio, then let it start hearing.
        if (this.response?.active) this.cancelResponse();
        this.send({ type: 'input_audio_buffer.speech_started' });
        return;
      case 'input_audio_buffer.speech_stopped':
        this.send({ type: 'input_audio_buffer.speech_stopped' });
        return;
      case 'conversation.item.input_audio_transcription.completed':
        if (typeof incoming.transcript === 'string' && incoming.transcript) {
          this.send(userAdded());
          this.send({ type: 'conversation.item.input_audio_transcription.completed', transcript: incoming.transcript });
        }
        return;
      case 'conversation.item.input_audio_transcription.delta':
        return; // the app shows whole transcripts
      case 'response.created':
        this.response = { id: incoming.response?.id, active: true, audio: false, transcript: '', transcriptSent: false };
        // While a retry is armed, this response may be the one that blocked our response.create (or
        // a VAD answer to the person); keep the retry for response.done. Otherwise this is our answer.
        if (!this.busyCreate) {
          this.pendingCreate = false;
          this.createRetried = false;
        }
        this.send(incoming);
        this.log({ event: 'response', id: this.id, response: incoming.response?.id, status: 'started' });
        return;
      case 'response.audio.delta': {
        if (typeof incoming.delta !== 'string' || !incoming.delta) return;
        // Late audio from a response that was already cleared (the person spoke over it) is dropped.
        const state = this.response;
        if (!state?.active) return;
        if (!state.audio) {
          state.audio = true;
          this.send(outputStarted());
        }
        let pcm = Buffer.concat([this.carry, Buffer.from(incoming.delta, 'base64')]);
        this.carry = Buffer.alloc(0);
        if (pcm.length % 2) {
          // Keep a trailing half sample for the next delta instead of dropping it mid-stream.
          this.carry = Buffer.from(pcm.subarray(pcm.length - 1));
          pcm = pcm.subarray(0, pcm.length - 1);
        }
        this.bytesOut += pcm.length;
        pcm = resampleMono(pcm, QWEN_OUTPUT_RATE, PHONE_RATE);
        for (const frame of chunks(pcm)) this.sendAudio(frame);
        return;
      }
      case 'response.audio.done':
        return;
      case 'response.audio_transcript.delta':
        if (this.response && typeof incoming.delta === 'string') this.response.transcript += incoming.delta;
        return;
      case 'response.audio_transcript.done': {
        const text = typeof incoming.transcript === 'string' ? incoming.transcript : this.response?.transcript ?? '';
        this.finishTranscript(text);
        return;
      }
      case 'response.output_item.done':
        this.outputItem(incoming.item);
        return;
      case 'response.function_call_arguments.done':
        this.functionArguments(incoming);
        return;
      case 'response.done': {
        this.finishOutput(incoming.response?.status);
        this.send(incoming);
        this.log({ event: 'response', id: this.id, response: incoming.response?.id, status: incoming.response?.status ?? 'completed' });
        if (this.busyCreate) {
          // The earlier response that blocked the tool continuation is over: ask again, once.
          this.busyCreate = false;
          this.pendingCreate = true;
          this.createRetried = true;
          this.toUpstream({ type: 'response.create' });
          this.log({ event: 'response-retry', id: this.id });
        }
        return;
      }
      case 'error': {
        const message = this.clean(incoming.error?.message ?? incoming.message ?? 'unknown error from Qwen');
        this.log({ event: 'qwen-error-event', id: this.id, message });
        // A rejected session.update means no audio can flow: end rather than talk into nothing.
        if (!this.configured) return void this.fail(message);
        // The cancel is guarded, but Qwen may already have ended the response itself; its refusal
        // then is expected and must not become an error in the phone's conversation.
        if (/no active response|nothing to cancel|not active/i.test(message)) {
          this.log({ event: 'cancel-ignored', id: this.id });
          return;
        }
        if (this.pendingCreate && /pending response|response is in progress|user is speaking/i.test(message)) {
          // One response at a time: the tool result itself was accepted; retry only response.create
          // when response.done says the blocking response has ended.
          this.log({ event: 'response-busy', id: this.id });
          if (!this.createRetried) this.busyCreate = true;
          else {
            // The one retry was refused too: tell the app so its wait for an answer can end.
            this.pendingCreate = false;
            this.send(errorEvent(message));
          }
          return;
        }
        this.send(errorEvent(message));
        return;
      }
      default:
        return;
    }
  }

  /** A finished item: a tool call goes to the app; a message's transcript may arrive only here. */
  outputItem(item) {
    if (!item) return;
    if (item.type === 'function_call') {
      const callId = item.call_id ?? item.id;
      const name = item.name;
      if (!callId || !name || this.callsSent.has(callId)) return;
      this.callsSent.add(callId);
      const args = item.arguments;
      const payload = typeof args === 'string' ? args.trim() : JSON.stringify(args ?? {});
      this.send({ type: 'response.output_item.done', item: { type: 'function_call', call_id: callId, name, arguments: payload } });
      this.log({ event: 'tool-call', id: this.id, name });
      return;
    }
    if (item.type === 'message' && this.response && !this.response.transcriptSent) {
      const text = messageText(item);
      if (text) this.finishTranscript(text);
    }
  }

  /** Some servers name a finished tool call here and not in output_item.done; the app needs one event. */
  functionArguments(incoming) {
    const callId = incoming.call_id;
    const name = incoming.name ?? incoming.item?.name;
    if (!callId || !name || this.callsSent.has(callId)) return;
    this.callsSent.add(callId);
    const args = typeof incoming.arguments === 'string' ? incoming.arguments.trim() : JSON.stringify(incoming.arguments ?? {});
    this.send({ type: 'response.output_item.done', item: { type: 'function_call', call_id: callId, name, arguments: args } });
    this.log({ event: 'tool-call', id: this.id, name });
  }

  finishTranscript(text) {
    // Drop text from a response that was already cleared: a cut-off answer should not be shown.
    if (!text || !this.response || this.response.transcriptSent) return;
    this.response.transcriptSent = true;
    this.send(transcriptDone(text));
  }

  finishOutput(status = 'completed') {
    const state = this.response;
    this.response = null;
    if (!state) return;
    if (state.audio) {
      // Qwen's status enum is completed/failed/in_progress/incomplete (no OpenAI-style 'cancelled').
      // Only a completed response ended on its own; anything else stops playback like a clear.
      this.send(status === 'completed' ? outputStopped() : outputCleared());
    }
  }

  /** Stops the active response on both sides, once: the app drops its audio and Qwen cancels. */
  cancelResponse() {
    if (!this.response?.active) return; // nothing to cancel: an upstream cancel would only error
    this.response = null;
    this.pushUpstream({ type: 'response.cancel' });
    this.send(outputCleared());
  }

  /** Error text for the app and the log, with the API key removed if the service echoes it. */
  clean(text) {
    const message = String(text);
    return this.key ? message.split(this.key).join('[redacted]') : message;
  }

  // MARK: endings

  fail(message) {
    if (this.closed) return;
    const text = this.clean(message);
    this.send(errorEvent(text));
    this.log({ event: 'backend-error', id: this.id, message: text });
    this.close();
    this.ws.close();
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    if (this.appendTimer) clearTimeout(this.appendTimer);
    if (this.configureTimer) clearTimeout(this.configureTimer);
    if (this.openTimer) clearTimeout(this.openTimer);
    this.appendTimer = null;
    this.configureTimer = null;
    this.openTimer = null;
    try { this.up?.close(); } catch { /* already closed */ }
  }
}

/** The spoken text inside a Realtime message item, if it carries any. */
function messageText(item) {
  const parts = Array.isArray(item.content) ? item.content : [];
  return parts.map(part => part?.transcript ?? part?.text ?? '').filter(Boolean).join('');
}
