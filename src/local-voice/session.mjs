// One local voice conversation over one WebSocket.
//
// The app sends microphone audio as binary frames and Realtime-shaped JSON events as text frames.
// This class runs the same shape back: it turns speech into a transcript, asks a backend for a
// function call or an answer, streams the answer's audio, and narrates it with the events
// VoiceModel already understands.

import { randomUUID } from 'node:crypto';
import { EnergyVad } from './vad.mjs';
import { chunks, speechStarted, speechStopped, transcription, userAdded, responseCreated, transcriptDone,
         outputStarted, outputStopped, outputCleared, responseDone, functionCall, errorEvent, sessionCreated,
         textOf } from './protocol.mjs';

const OPEN = 1;
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

export class Session {
  constructor({ ws, backend, language, languageName, voice, log = () => {} }) {
    this.ws = ws;
    this.backend = backend;
    this.language = language;         // the interface's language code, for speech-to-text
    this.languageName = languageName ?? language;  // its name, for the model's instructions
    this.voice = voice;
    this.log = log;
    this.id = `local-${randomUUID().slice(0, 8)}`;
    this.vad = new EnergyVad({
      threshold: backend.vadThreshold ?? 700,
      silenceMs: backend.silenceMs ?? 450,
      prefixMs: backend.prefixMs ?? 300,
    });
    this.history = [];
    this.response = null;
    this.outputActive = false;
    this.seq = 0;
    this.closed = false;
    this.pending = [];
    this.pendingUtterance = false;
    this.image = null;

    ws.on('message', (data, isBinary) => {
      if (isBinary) return this.audio(data);
      let event;
      try { event = JSON.parse(data.toString('utf8')); } catch { return this.send(errorEvent('the event is not JSON')); }
      this.event(event);
    });
    ws.on('close', () => { this.closed = true; this.cancel(); });
    ws.on('error', error => this.log({ event: 'session-error', message: error.message }));
    this.send(sessionCreated(this.id, backend.model));
    this.log({ event: 'session-open', id: this.id, model: backend.model });
  }

  send(event) {
    if (this.closed || this.ws.readyState !== OPEN) return false;
    this.ws.send(JSON.stringify(event));
    return true;
  }

  sendAudio(pcm) {
    if (this.closed || this.ws.readyState !== OPEN) return false;
    this.ws.send(pcm);
    return true;
  }

  // MARK: microphone

  audio(buffer) {
    for (const event of this.vad.push(buffer)) {
      if (event.kind === 'start') {
        // Speaking over an answer: the server drops what it was saying, as OpenAI's VAD does.
        this.cancel();
        this.send(speechStarted());
      } else {
        this.send(speechStopped());
        this.utterance(event.pcm).catch(error => this.fail(error));
      }
    }
  }

  async utterance(pcm) {
    const { text } = await this.backend.transcribe({ pcm, language: this.language });
    if (!text) return;
    this.send(userAdded());
    this.send(transcription(text));
    this.history.push({ role: 'user', content: text });
    this.log({ event: 'transcript', session: this.id, characters: text.length });
    if (this.backend.autoRespond) await this.respond();
  }

  // MARK: answer

  async respond() {
    if (this.response || this.closed) return;
    const id = `resp_${++this.seq}`;
    this.response = { id, cancelled: false };
    this.send(responseCreated(id, this.backend.model));
    try {
      const step = await this.backend.next({ history: this.history, language: this.languageName, image: this.image });
      if (this.response.cancelled) return this.finish('cancelled');
      if (step.toolCall) {
        const { callId, name, arguments: args } = step.toolCall;
        this.history.push({ role: 'assistant', content: null, tool_calls: [{ id: callId, type: 'function', function: { name, arguments: JSON.stringify(args ?? {}) } }] });
        this.send(functionCall(callId, name, args));
        return this.finish('completed');
      }
      this.send(transcriptDone(step.text));
      this.send(outputStarted());
      this.outputActive = true;
      for (const chunk of chunks(step.pcm ?? Buffer.alloc(0))) {
        if (this.response.cancelled || this.closed) break;
        this.sendAudio(chunk);
        await sleep(20);
      }
      this.outputActive = false;
      if (this.response?.cancelled || this.closed) return this.finish('cancelled');
      this.send(outputStopped());
      this.history.push({ role: 'assistant', content: step.text });
      this.finish('completed');
    } catch (error) {
      if (this.response?.cancelled) return this.finish('cancelled');
      this.fail(error);
    }
  }

  finish(status) {
    const response = this.response;
    this.response = null;
    if (response) this.send(responseDone(response.id, status));
    this.log({ event: 'response', session: this.id, id: response?.id, status });
  }

  cancel() {
    const speaking = Boolean(this.response) || this.outputActive;
    if (this.response) this.response.cancelled = true;
    this.outputActive = false;
    if (speaking) this.send(outputCleared());
  }

  fail(error) {
    this.send(errorEvent(error.message));
    this.finish('failed');
    this.log({ event: 'backend-error', session: this.id, message: error.message });
  }

  // MARK: app events

  event(event) {
    switch (event.type) {
      case 'response.create':
        if (this.pendingUtterance) {
          this.pendingUtterance = false;
          const pcm = Buffer.concat(this.pending);
          this.pending = [];
          this.utterance(pcm).catch(error => this.fail(error));
        } else {
          this.respond().catch(error => this.fail(error));
        }
        return;
      case 'response.cancel':
      case 'output_audio_buffer.clear':
        this.cancel();
        return;
      case 'conversation.item.create': {
        const item = event.item ?? {};
        if (item.type === 'function_call_output') {
          this.history.push({ role: 'tool', tool_call_id: item.call_id, content: String(item.output ?? '') });
          return;
        }
        if (item.role === 'system') {
          const text = textOf(item);
          if (text) this.history.push({ role: 'system', content: text });
          return;
        }
        for (const part of Array.isArray(item.content) ? item.content : []) {
          if (part.type === 'input_audio' && typeof part.audio === 'string') {
            this.pending.push(Buffer.from(part.audio, 'base64'));
            this.pendingUtterance = true;
          } else if (part.type === 'input_image' && typeof part.image_url === 'string') {
            this.image = part.image_url; // kept for a vision model; the mock ignores it
          }
        }
        return;
      }
      case 'conversation.item.delete':
        return; // the screenshot housekeeping VoiceModel does
      default:
        return; // unknown events are ignored, as the Realtime API ignores extras
    }
  }
}
