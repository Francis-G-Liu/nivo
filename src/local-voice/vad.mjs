// A small energy voice-activity detector: enough to start and stop a turn from 24 kHz mono PCM16.
// It keeps 300 ms before speech begins, waits for 450 ms of quiet to end a turn, and ignores blips
// shorter than 90 ms. All of it is configurable from the command line.

import { FRAME_MS, FRAME_BYTES, SAMPLE_RATE } from './protocol.mjs';

export class EnergyVad {
  constructor({ threshold = 700, silenceMs = 450, prefixMs = 300, minSpeechMs = 90, maxTurnMs = 60_000 } = {}) {
    this.threshold = threshold;
    this.silenceMs = silenceMs;
    this.prefixMs = prefixMs;
    this.minSpeechMs = minSpeechMs;
    this.maxTurnMs = maxTurnMs;
    this.frameMs = FRAME_MS;
    this.frameBytes = FRAME_BYTES;
    this.reset();
  }

  reset() {
    this.carry = Buffer.alloc(0);
    this.ring = [];
    this.capture = [];
    this.speaking = false;
    this.voiced = 0;
    this.quiet = 0;
    this.prefixFrames = Math.max(1, Math.round(this.prefixMs / this.frameMs));
    this.minFrames = Math.max(1, Math.round(this.minSpeechMs / this.frameMs));
    this.silenceFrames = Math.max(1, Math.round(this.silenceMs / this.frameMs));
    this.maxFrames = Math.max(1, Math.round(this.maxTurnMs / this.frameMs));
  }

  /** Feeds bytes; returns `{kind:'start'}` once, then `{kind:'stop', pcm, ms}` when the turn ends. */
  push(buffer) {
    const events = [];
    this.carry = Buffer.concat([this.carry, buffer]);
    while (this.carry.length >= this.frameBytes) {
      const frame = this.carry.subarray(0, this.frameBytes);
      this.carry = this.carry.subarray(this.frameBytes);
      const voiced = EnergyVad.rms(frame) >= this.threshold;
      if (!this.speaking) {
        this.ring.push(frame);
        if (this.ring.length > this.prefixFrames) this.ring.shift();
        if (voiced) {
          this.voiced += 1;
          if (this.voiced >= this.minFrames) {
            this.speaking = true;
            this.quiet = 0;
            this.capture = this.ring.slice();
            this.ring = [];
            events.push({ kind: 'start' });
          }
        } else {
          this.voiced = 0;
        }
        continue;
      }
      this.capture.push(frame);
      if (voiced) {
        this.quiet = 0;
      } else if (++this.quiet >= this.silenceFrames) {
        events.push(this.stop());
        break;
      }
      if (this.capture.length >= this.maxFrames) {
        events.push(this.stop());
        break;
      }
    }
    return events;
  }

  stop() {
    const pcm = Buffer.concat(this.capture);
    const ms = this.capture.length * this.frameMs;
    const rest = this.carry;
    this.reset();
    this.carry = rest;
    return { kind: 'stop', pcm, ms };
  }

  /** The signal's loudness in the same units the threshold is given in. */
  static rms(frame) {
    const samples = frame.length / 2;
    let sum = 0;
    for (let i = 0; i < samples; i++) {
      const value = frame.readInt16LE(i * 2);
      sum += value * value;
    }
    return Math.sqrt(sum / Math.max(1, samples));
  }
}

export const FRAME_HZ = SAMPLE_RATE / FRAME_MS;
