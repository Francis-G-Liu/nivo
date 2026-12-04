// The wire format between the Nivo app and a self-hosted voice server.
//
// Text frames are JSON events named exactly as the OpenAI Realtime API names them, so the app's
// VoiceModel handles a local session with no changes. Binary frames are mono 16-bit PCM at 24 kHz,
// little-endian, in both directions.

export const SAMPLE_RATE = 24_000;
export const CHANNELS = 1;
export const FRAME_MS = 20;
export const FRAME_SAMPLES = (SAMPLE_RATE * FRAME_MS) / 1000;
export const FRAME_BYTES = FRAME_SAMPLES * 2;

export const LOCAL_TOOLS = ['get_ios_version', 'look', 'open_app', 'do'];

export const event = (type, fields = {}) => ({ type, ...fields });

export const sessionCreated = (id, model) => event('session.created', { session: { id, model, object: 'realtime.session' } });
export const speechStarted = () => event('input_audio_buffer.speech_started');
export const speechStopped = () => event('input_audio_buffer.speech_stopped');
export const userAdded = () => event('conversation.item.added', { item: { type: 'message', role: 'user' } });
export const transcription = text => event('conversation.item.input_audio_transcription.completed', { transcript: text });
export const responseCreated = (id, model) => event('response.created', { response: { id, object: 'realtime.response', status: 'in_progress', model } });
export const transcriptDone = text => event('response.output_audio_transcript.done', { transcript: text });
export const outputStarted = () => event('output_audio_buffer.started');
export const outputStopped = () => event('output_audio_buffer.stopped');
export const outputCleared = () => event('output_audio_buffer.cleared');
export const responseDone = (id, status = 'completed') => event('response.done', { response: { id, object: 'realtime.response', status } });
export const errorEvent = message => event('error', { error: { type: 'server_error', message } });

export const functionCall = (callId, name, args) => event('response.output_item.done', {
  item: { type: 'function_call', call_id: callId, name, arguments: JSON.stringify(args ?? {}) },
});

/** The text of a Realtime item's content, for system notes and messages. */
export function textOf(item) {
  const parts = Array.isArray(item?.content) ? item.content : [];
  return parts.map(part => (typeof part?.text === 'string' ? part.text : '')).filter(Boolean).join('\n');
}

/** PCM bytes in 20 ms pieces; a short last piece is fine. */
export function* chunks(pcm, bytes = FRAME_BYTES) {
  for (let at = 0; at < pcm.length; at += bytes) yield pcm.subarray(at, Math.min(at + bytes, pcm.length));
}

/** A soft sine tone, so a mock session has something to play. Fades in and out to avoid clicks. */
export function tonePcm(seconds = 0.35, hz = 440, amplitude = 0.08) {
  const frames = Math.round(SAMPLE_RATE * seconds);
  const fade = Math.min(Math.round(SAMPLE_RATE * 0.01), Math.floor(frames / 4));
  const pcm = Buffer.alloc(frames * 2);
  for (let i = 0; i < frames; i++) {
    const envelope = Math.min(1, i / Math.max(1, fade), (frames - i) / Math.max(1, fade));
    const value = Math.sin((2 * Math.PI * hz * i) / SAMPLE_RATE) * amplitude * envelope;
    pcm.writeInt16LE(Math.max(-32768, Math.min(32767, Math.round(value * 32767))), i * 2);
  }
  return pcm;
}

export const silencePcm = seconds => Buffer.alloc(Math.round(SAMPLE_RATE * seconds) * 2);

/** A 16-bit PCM WAV around `pcm`, for speech-to-text services that take a file. */
export function wavFromPcm(pcm, { sampleRate = SAMPLE_RATE, channels = CHANNELS, bits = 16 } = {}) {
  const header = Buffer.alloc(44);
  const byteRate = (sampleRate * channels * bits) / 8;
  const blockAlign = (channels * bits) / 8;
  header.write('RIFF', 0);
  header.writeUInt32LE(36 + pcm.length, 4);
  header.write('WAVE', 8);
  header.write('fmt ', 12);
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(channels, 22);
  header.writeUInt32LE(sampleRate, 24);
  header.writeUInt32LE(byteRate, 28);
  header.writeUInt16LE(blockAlign, 32);
  header.writeUInt16LE(bits, 34);
  header.write('data', 36);
  header.writeUInt32LE(pcm.length, 40);
  return Buffer.concat([header, pcm]);
}

/** Reads a 16-bit PCM WAV; throws a readable error for anything else. */
export function parseWav(buffer) {
  if (buffer.length < 44 || buffer.toString('ascii', 0, 4) !== 'RIFF' || buffer.toString('ascii', 8, 12) !== 'WAVE') {
    throw new Error('not a WAV file');
  }
  let at = 12;
  let format = null;
  let data = null;
  while (at + 8 <= buffer.length) {
    const id = buffer.toString('ascii', at, at + 4);
    const size = buffer.readUInt32LE(at + 4);
    const body = buffer.subarray(at + 8, Math.min(at + 8 + size, buffer.length));
    if (id === 'fmt ') {
      format = {
        audioFormat: body.readUInt16LE(0),
        channels: body.readUInt16LE(2),
        sampleRate: body.readUInt32LE(4),
        bits: body.readUInt16LE(14),
      };
    } else if (id === 'data') {
      data = body;
    }
    at += 8 + size + (size % 2);
  }
  if (!format || !data) throw new Error('WAV without fmt or data');
  if (format.audioFormat !== 1 || format.bits !== 16) throw new Error(`WAV must be 16-bit PCM (got format ${format.audioFormat}, ${format.bits} bits)`);
  return { pcm: data, ...format };
}

/** Mono 16-bit PCM resampled linearly between two rates. */
export function resampleMono(pcm, fromRate, toRate) {
  if (fromRate === toRate) return pcm;
  const frames = Math.floor(pcm.length / 2);
  const target = Math.max(1, Math.round((frames * toRate) / fromRate));
  const out = Buffer.alloc(target * 2);
  for (let i = 0; i < target; i++) {
    const position = (i * fromRate) / toRate;
    const left = Math.min(frames - 1, Math.floor(position));
    const right = Math.min(frames - 1, left + 1);
    const weight = position - left;
    const value = pcm.readInt16LE(left * 2) * (1 - weight) + pcm.readInt16LE(right * 2) * weight;
    out.writeInt16LE(Math.max(-32768, Math.min(32767, Math.round(value))), i * 2);
  }
  return out;
}

/** Down-mixes to mono and linearly resamples to 24 kHz. */
export function to24kMono(pcm, { channels = 1, sampleRate = SAMPLE_RATE } = {}) {
  let mono = pcm;
  if (channels === 2) {
    const frames = Math.floor(pcm.length / 4);
    const out = Buffer.alloc(frames * 2);
    for (let i = 0; i < frames; i++) {
      const value = (pcm.readInt16LE(i * 4) + pcm.readInt16LE(i * 4 + 2)) / 2;
      out.writeInt16LE(Math.max(-32768, Math.min(32767, Math.round(value))), i * 2);
    }
    mono = out;
  } else if (channels !== 1) {
    throw new Error(`expected mono or stereo audio, got ${channels} channels`);
  }
  return resampleMono(mono, sampleRate, SAMPLE_RATE);
}

/** Whatever a text-to-speech service returned, as 24 kHz mono PCM16. */
export function audioToPcm(body, contentType = '') {
  const type = String(contentType).toLowerCase();
  if (type.includes('wav')) {
    const wav = parseWav(body);
    return to24kMono(wav.pcm, wav);
  }
  if (type.includes('json')) {
    const json = JSON.parse(body.toString('utf8'));
    const pcm = Buffer.from(json.audio ?? json.pcm ?? '', 'base64');
    return to24kMono(pcm, { sampleRate: json.sample_rate ?? SAMPLE_RATE, channels: json.channels ?? 1 });
  }
  return body; // already 24 kHz mono PCM16
}
