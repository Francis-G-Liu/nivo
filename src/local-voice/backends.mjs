// The models behind a local voice session.
//
// `MockBackend` runs with no model at all: it transcribes a script, asks for one function call, then
// speaks a scripted sentence as a tone. It is the default, so the app, the protocol and the audio path
// can be tested before any model is installed.
//
// `HttpBackend` talks to three ordinary HTTP services: speech-to-text, an OpenAI-compatible chat
// endpoint (Ollama, llama.cpp, vLLM) and text-to-speech. None of them has to know about Realtime.

import { audioToPcm, silencePcm, tonePcm, wavFromPcm } from './protocol.mjs';

const TOOL_SPECS = [
  {
    type: 'function',
    function: {
      name: 'get_ios_version',
      description: 'Read the iPhone model and its iOS version. Changes nothing on the phone. No preamble: call it without saying anything first.',
      parameters: { type: 'object', properties: {}, additionalProperties: false },
    },
  },
  {
    type: 'function',
    function: {
      name: 'look',
      description: 'Read the iPhone screen now: the app in front and its numbered elements. No preamble: call it without saying anything first.',
      parameters: { type: 'object', properties: {}, additionalProperties: false },
    },
  },
  {
    type: 'function',
    function: {
      name: 'open_app',
      description: 'Open an app on this iPhone by the name the user says, then read the screen. No preamble: call it without saying anything first.',
      parameters: {
        type: 'object',
        properties: { app: { type: 'string' }, page: { type: 'string' } },
        required: ['app'],
        additionalProperties: false,
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'do',
      description: 'Run actions on the iPhone in order, then read the screen once. Actions include launch, tap, type, scroll_to, swipe, button home, wait_until, back. No preamble: call it without saying anything first.',
      parameters: {
        type: 'object',
        properties: { actions: { type: 'array', items: { type: 'object' } } },
        required: ['actions'],
        additionalProperties: false,
      },
    },
  },
];

const instructions = language => `# Role
You are Nivo, a voice assistant that operates the user's iPhone with tools.

# Language
- Speak ${language || 'the language of the user'}, the language of Nivo's interface, from your first sentence on.
- Speak another language only when the user's latest turn is clearly in it.

# Brevity
- Act first, then talk. Say nothing before a tool call and nothing between steps.
- When the request is done, give the result in one short sentence.
- Do not repeat the user's words, describe what you did, or add greetings or offers of more help.

# Tools
- Call a tool when it can answer or do what the user asks. Never guess facts about the phone.
- A request can take several steps: call one tool after another until it is done.
- Never repeat an action that already ran.

# Approvals
- Tapping something that sends, pays, deletes or calls waits for the user to allow it on the phone. If the result says they did not, tell them in one sentence and do not try another way.`;

/** A deterministic, model-free session for testing the whole path. */
export class MockBackend {
  constructor({ model = 'mock-realtime', audio = 'tone', voice } = {}) {
    this.model = model;
    this.audio = audio;
    this.voice = voice;
    this.autoRespond = true;
    this.turn = 0;
    this.calls = 0;
    this.sentTool = false;
  }

  health() {
    return { ok: true, model: this.model, mock: true, adapters: { stt: 'mock', llm: 'mock', tts: 'mock' } };
  }

  async transcribe() {
    this.turn += 1;
    const lines = ['打开设置', '今天天气怎么样', '帮我打开微信'];
    return { text: lines[(this.turn - 1) % lines.length] };
  }

  async next({ history }) {
    const last = history[history.length - 1];
    if (last?.role === 'tool') return { text: '设置已经打开了。', pcm: this.sound() };
    if (!this.sentTool) {
      this.sentTool = true;
      this.calls += 1;
      return { toolCall: { callId: `call_${this.calls}`, name: 'open_app', arguments: { app: '设置' } } };
    }
    return { text: '这是一个本地语音服务的模拟回答。', pcm: this.sound() };
  }

  sound() {
    if (this.audio === 'silence') return silencePcm(0.35);
    return tonePcm(0.35);
  }
}

/** Speech-to-text, an OpenAI-compatible chat endpoint and text-to-speech over plain HTTP. */
export class HttpBackend {
  constructor({ sttUrl, sttModel, llmUrl, llmKey, model, ttsUrl, voice }) {
    this.sttUrl = sttUrl;
    this.sttModel = sttModel ?? 'whisper-1';
    this.llmUrl = llmUrl?.replace(/\/$/, '');
    this.llmKey = llmKey;
    this.model = model ?? 'local-model';
    this.ttsUrl = ttsUrl;
    this.voice = voice;
    this.autoRespond = true;
  }

  health() {
    return {
      ok: Boolean(this.llmUrl),
      model: this.model,
      mock: false,
      adapters: { stt: Boolean(this.sttUrl), llm: Boolean(this.llmUrl), tts: Boolean(this.ttsUrl) },
    };
  }

  async transcribe({ pcm, language }) {
    if (!this.sttUrl) throw new Error('speech-to-text is not configured (LOCAL_VOICE_STT_URL)');
    const form = new FormData();
    form.set('file', new Blob([wavFromPcm(pcm)], { type: 'audio/wav' }), 'speech.wav');
    form.set('model', this.sttModel);
    if (language) form.set('language', language);
    const response = await fetch(this.sttUrl, { method: 'POST', body: form, signal: AbortSignal.timeout(30_000) });
    if (!response.ok) throw new Error(`speech-to-text answered ${response.status}`);
    const type = response.headers.get('content-type') ?? '';
    if (type.includes('json')) {
      const json = await response.json();
      return { text: String(json.text ?? json.result ?? '').trim() };
    }
    return { text: (await response.text()).trim() };
  }

  async next({ history, language }) {
    if (!this.llmUrl) throw new Error('the chat model is not configured (LOCAL_VOICE_LLM_URL)');
    const messages = [{ role: 'system', content: instructions(language) }, ...history];
    const headers = { 'content-type': 'application/json' };
    if (this.llmKey) headers.authorization = `Bearer ${this.llmKey}`;
    const response = await fetch(`${this.llmUrl}/chat/completions`, {
      method: 'POST',
      headers,
      body: JSON.stringify({
        model: this.model,
        messages,
        tools: TOOL_SPECS,
        tool_choice: 'auto',
        parallel_tool_calls: false,
        stream: true,
      }),
      signal: AbortSignal.timeout(50_000),
    });
    if (!response.ok) throw new Error(`the chat model answered ${response.status}`);
    const type = response.headers.get('content-type') ?? '';
    const step = type.includes('event-stream') || type.includes('stream') ? await this.readStream(response) : await this.readJSON(response);
    if (step.toolCall) return step;
    const text = step.text.trim();
    if (!text) throw new Error('the chat model said nothing');
    return { text, pcm: await this.speak(text) };
  }

  async readJSON(response) {
    const json = await response.json();
    const message = json.choices?.[0]?.message ?? {};
    const call = message.tool_calls?.[0];
    if (call) {
      return {
        toolCall: {
          callId: call.id ?? `call_${Date.now().toString(36)}`,
          name: call.function?.name,
          arguments: safeJSON(call.function?.arguments),
        },
      };
    }
    return { text: String(message.content ?? '') };
  }

  async readStream(response) {
    const reader = response.body.getReader();
    const decoder = new TextDecoder();
    let buffer = '';
    let text = '';
    const calls = new Map();
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      const lines = buffer.split('\n');
      buffer = lines.pop() ?? '';
      for (const line of lines) {
        const trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        const payload = trimmed.slice(5).trim();
        if (!payload || payload === '[DONE]') continue;
        let json;
        try { json = JSON.parse(payload); } catch { continue; }
        const delta = json.choices?.[0]?.delta ?? {};
        if (typeof delta.content === 'string') text += delta.content;
        for (const part of delta.tool_calls ?? []) {
          const index = part.index ?? 0;
          const call = calls.get(index) ?? { id: '', name: '', arguments: '' };
          if (part.id) call.id = part.id;
          if (part.function?.name) call.name = part.function.name;
          if (part.function?.arguments) call.arguments += part.function.arguments;
          calls.set(index, call);
        }
      }
    }
    if (calls.size) {
      const [call] = [...calls.values()];
      return {
        toolCall: {
          callId: call.id || `call_${Date.now().toString(36)}`,
          name: call.name,
          arguments: safeJSON(call.arguments),
        },
      };
    }
    return { text };
  }

  async speak(text) {
    if (!this.ttsUrl) return silencePcm(0.3);
    const response = await fetch(this.ttsUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ text, voice: this.voice }),
      signal: AbortSignal.timeout(30_000),
    });
    if (!response.ok) throw new Error(`text-to-speech answered ${response.status}`);
    const body = Buffer.from(await response.arrayBuffer());
    return audioToPcm(body, response.headers.get('content-type') ?? '');
  }
}

function safeJSON(text) {
  try { return JSON.parse(text || '{}'); } catch { return {}; }
}

export { TOOL_SPECS, instructions };
