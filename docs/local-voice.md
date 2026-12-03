# Local realtime voice

Poki's Voice has three engines. **OpenAI Realtime** is the original path (WebRTC to
`api.openai.com`, an OpenAI key on the iPhone or the Mac's voice bridge). **Local Server** can run
inside the app on this iPhone, or use a voice server on your own computer in **Remote Mac** mode.
**Qwen Realtime** connects this iPhone itself to Qwen3.8-Omni-Flash-Realtime at Alibaba Cloud with an
account from Settings › Models, or runs through the Mac's `--qwen` bridge in Remote Mac mode.
Neither local mode needs an OpenAI account.

All paths share the app's voice events, phone tools, approvals, Live Activity, stall limits and
8-second follow-up. The built-in service has no listener or socket. Remote Mac names its WebSocket
events exactly as OpenAI's Realtime API names them. Switching engines takes effect at the next
conversation, not mid-conversation.

## Built-in on-device voice

Choose **Local Server → On This iPhone** in Settings › Dictation & Mute. The default **Apple
On-Device** backend uses `SFSpeechRecognizer` with on-device recognition required, Foundation Models
for conversation and tool decisions, and `AVSpeechSynthesizer` for spoken answers. It does not need a
Mac, server address, OpenAI key, or network connection. Audio, transcripts and generated responses
stay on the phone. The existing phone tools and approval flow still run through PokiCore. The Apple
backend's built-in tool list is `get_ios_version`, `look` and `open_app`; the remote and OpenAI paths
retain their existing tool sets.

Apple's voice needs iOS 26 or later, a supported iPhone with Apple Intelligence available, supported
language assets for on-device speech recognition, and a system voice installed for the chosen
language. Poki shows each capability in settings and fails with an explanation rather than silently
switching to another backend. **Mock** is an explicit scripted option for simulator tests and demos;
it does not require Apple Intelligence and is not the Apple voice.

### Configured Model

The **Configured Model** backend keeps Apple's on-device speech recognition and system voice but
thinks with the provider and model already chosen in Settings › Models (for example DeepSeek
`deepseek-flash`), so live voice uses the same model as the text chat. It needs no iOS 26 or Apple
Intelligence, only a usable model key and the language's speech assets. Its tool list is
`get_ios_version`, `look`, `open_app` and `do`, so it can complete multi-step tasks with the same
PokiCore approvals as the chat.

Audio still stays on the iPhone and is transcribed on-device. The text of what you say, the voice
instructions, and the screen text that `look` and `do` read are sent to that model's provider, and
the answer is spoken by the system voice. Settings shows the model's name (or why it cannot run,
such as a missing key) before the conversation starts, and Poki reports a model failure instead of
falling back silently to Apple's model. The default remains Apple On-Device until the person picks
Configured Model.

Choose **Remote Mac** to use `bin/local-voice.mjs` as described below. An existing remote server
address is preserved as Remote Mac when the app is upgraded.

## Qwen Realtime from the iPhone

Poki can talk to Qwen3.8-Omni-Flash-Realtime at Alibaba Cloud without a Mac. Add the account in
Settings › Models › Add Account: under **Realtime Voice**, choose **Qwen Realtime**, then fill in the
API key, Workspace ID, region, model and voice. Once the account exists, the same form is reachable
from Accounts, and Settings › Dictation & Mute › Qwen Account shows its state and Test Connection.

- **API key** — created in Alibaba Cloud Model Studio (百炼). It is kept in this iPhone's Keychain and
  sent only to Alibaba Cloud as the WebSocket's Bearer credential. It never enters a log, an error
  message or a transcript.
- **Workspace ID** — the first part of the host in the realtime WebSocket URL Model Studio shows:
  `wss://{workspace}.{region}.maas.aliyuncs.com/api-ws/v1/realtime?model=…`.
- **Region** — Beijing (`cn-beijing`, the default) or Singapore (`ap-southeast-1`). It must be the
  region the key was created in.
- **Model and voice** — default `qwen3.8-omni-flash-realtime` and `Tina`; Qwen3.8's list also has Serena,
  Sunny and Dylan. **Advanced** takes a whole Realtime address for an unusual host or a local test
  server.

The engine picker in Settings › Dictation & Mute gains **Qwen Realtime**. Choosing it makes the
chat's waveform button talk to Alibaba Cloud directly: audio, transcripts and tool results go from
this iPhone to the chosen region, and nothing passes through a Mac. Screenshots are not sent; `look`
and `do` already return the screen's element text. A conversation lasts at most 120 minutes. The four
phone tools (`look`, `do`, `open_app`, `get_ios_version`) run on the iPhone with the same approvals
as every other engine. Dictation in the message field needs no Qwen account.

Test Connection opens one realtime session with the values on the form and closes it, so a wrong key,
workspace or region is reported before a conversation starts. Removing the account deletes the key
and settings and, if Qwen was the live voice, returns live voice to OpenAI; dictation is unchanged.
The Mac bridge below remains available for Remote Mac mode and for testing the same protocol from a
computer; the iPhone-direct engine does not use it.

## Remote Mac server

```sh
node bin/local-voice.mjs --mock
```

- `--mock` needs no model. The transcript is scripted (打开设置, 今天天气怎么样, 帮我打开微信), the
  first turn calls `open_app`, and the answer is a soft tone. It is the way to test the app and the
  audio path before installing a model.
- `--port` (default 47840), `--host` (default `0.0.0.0`), `--voice` (a name passed to text-to-speech
  and remembered by the app).

It prints one line of JSON when it is ready:

```json
{"event":"ready","port":47840,"addresses":["192.168.1.10"],"address":"ws://192.168.1.10:47840/voice/<secret>","secretFile":"…/local-voice.json","model":"mock-realtime","mock":true}
```

Paste `address` into Poki: Settings › Dictation & Mute, switch the engine picker at the top to
**Local Server**, then tap Test Connection. The address can also be `wss://`, `http://` or
`https://`, with or without the trailing `/ws`; the app normalizes it. The secret is also in
`local-voice.json` in the Poki state directory (created `0600`); `POKI_MCP_STATE_DIR` selects that
directory.

Without `--mock` three adapters are used, each a plain HTTP service:

```sh
LOCAL_VOICE_LLM_URL=http://127.0.0.1:11434/v1   # OpenAI-compatible; /chat/completions is appended
LOCAL_VOICE_MODEL=qwen3                          # default: local-model
LOCAL_VOICE_LLM_KEY=…                            # optional Bearer key
LOCAL_VOICE_STT_URL=http://127.0.0.1:8080/v1/audio/transcriptions
LOCAL_VOICE_STT_MODEL=whisper-1                  # optional
LOCAL_VOICE_TTS_URL=http://127.0.0.1:8081/tts
LOCAL_VOICE_VOICE=…                              # optional voice name
node bin/local-voice.mjs
```

`LOCAL_VOICE_LLM_URL` is required in this mode. Without STT the phone cannot be heard; without TTS the
answers are silent; both are reported at startup.

### Qwen Realtime (through the Mac bridge)

```sh
DASHSCOPE_API_KEY=… DASHSCOPE_WORKSPACE_ID=… node bin/local-voice.mjs --qwen
```

`--qwen` bridges each conversation to Alibaba Cloud's Qwen3.8-Omni-Flash-Realtime over its
OpenAI-style realtime WebSocket. The key is read from `DASHSCOPE_API_KEY` (or
`LOCAL_VOICE_QWEN_KEY`); create it in Model Studio (百炼) and keep it in your own terminal
environment. Speech recognition, the model and the spoken answer all happen at Alibaba Cloud, so
the phone's microphone audio leaves this Mac for Alibaba Cloud's region — unlike the mock and the
three-adapter mode, where audio stays here unless an adapter URL points elsewhere.

Qwen3.8 is served only from a business-space-bound host, so the realtime address carries your
workspace ID: `wss://{workspace}.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime?model=…`. Copy the
workspace ID from the realtime URL in the Model Studio console into `DASHSCOPE_WORKSPACE_ID` (or
`LOCAL_VOICE_QWEN_WORKSPACE`). `LOCAL_VOICE_QWEN_REGION` picks `cn-beijing` (default) or
`ap-southeast-1` and must match the region the key was created in; `LOCAL_VOICE_QWEN_URL` replaces
the whole address for tests or unusual hosts.

- `LOCAL_VOICE_QWEN_MODEL` (default `qwen3.8-omni-flash-realtime`) and `LOCAL_VOICE_QWEN_VOICE` or
  `--voice` (default `Tina`; Qwen3.8's 56-voice list includes Mandarin and dialect voices such as
  Serena, Sunny and Dylan) choose the model and voice.
- Tool calls still run on the iPhone: `look`, `do`, `open_app` and `get_ios_version` arrive as
  `function_call` items, the phone runs them with the same PokiCore approvals as every other
  engine, and the bridge returns the result to Alibaba Cloud. The phone's 24 kHz audio is
  resampled to the model's 16 kHz, and the answer's audio is sent back as 20 ms binary frames.
- The app's system notes (a conversation carried over from a few minutes ago, or what ran while
  the connection was down) are folded into the session instructions, because Qwen's realtime
  socket accepts tool results but not new message items. Screenshots are not sent in this version:
  `look` and `do` already put the screen's element text in the tool result. The bridge logs
  `image-dropped` when the phone sends one.
- Server-side VAD does the turn taking. Speaking over an answer sends
  `output_audio_buffer.cleared`, and Stop talking sends `response.cancel`, exactly as with the
  mock. A Qwen conversation lasts at most 120 minutes; the service closes the socket after that and
  the phone shows the connection lost.
- The account is billed per audio token; a new Model Studio account's free quota (about one
  million tokens, 90 days) applies. The realtime endpoint allows 60 requests and two million tokens
  per minute, far above one phone.
- Without a key, `--qwen` exits at startup with a message. It never falls back to the mock or the
  three adapters.

## Protocol

One WebSocket per conversation at `ws://<host>:<port>/voice/<secret>/ws?session=<token>`.

- **Text frames** are JSON events, named as the OpenAI Realtime API names them.
- **Binary frames** are 24 kHz, mono, 16-bit little-endian PCM; the server sends 20 ms frames.
- `GET /voice/<secret>/token?language=zh-Hans&voice=…` returns the same shape as the voice bridge:
  `{"value":"<session token>","model":"…","local_tools":["get_ios_version","look","open_app","do"]}`.
  A token opens one WebSocket and lasts ten minutes.
- `GET /voice/<secret>/health` returns `{"ok":true,"model":"…","mock":true|false,"adapters":{…}}`.

The phone sends, as it already does to OpenAI: `conversation.item.create` (a system note,
`function_call_output`, `input_image`, `input_audio`), `conversation.item.delete`, `response.create`,
`response.cancel`, `output_audio_buffer.clear`. The server sends `session.created`,
`input_audio_buffer.speech_started` / `speech_stopped`,
`conversation.item.input_audio_transcription.completed`, `response.created`,
`response.output_item.done` (a `function_call`), `response.output_audio_transcript.done`,
`output_audio_buffer.started` / `stopped` / `cleared`, `response.done`, `error`.

A mock turn:

```
session.created
input_audio_buffer.speech_started            ← energy VAD: speech began
input_audio_buffer.speech_stopped            ← 450 ms of quiet
conversation.item.input_audio_transcription.completed {transcript:"打开设置"}
conversation.item.added {role:"user"}
response.created {response:{id:"resp_1"}}
response.output_item.done {item:{type:"function_call", call_id:"call_1", name:"open_app", arguments:"{\"app\":\"设置\"}"}}
response.done {response:{id:"resp_1", status:"completed"}}
   … the phone runs open_app, sends function_call_output, then response.create …
response.created {response:{id:"resp_2"}}
response.output_audio_transcript.done {transcript:"设置已经打开了。"}
output_audio_buffer.started
<binary 20 ms PCM frames>
output_audio_buffer.stopped
response.done {response:{id:"resp_2", status:"completed"}}
```

Speaking over an answer cancels it: the server sends `output_audio_buffer.cleared`, stops the audio,
and ends the response with status `cancelled`. The phone's own `response.cancel` does the same.

### The adapters

- **Speech-to-text** receives a multipart form: `file` = a 16-bit PCM WAV, `model`, and `language`
  when Poki has one. It answers JSON with `text` (or plain text).
- **Chat** receives the conversation as OpenAI chat messages, the four phone tools, and
  `stream: true`. It may answer with a tool call, or with text. Tool results come back as a `tool`
  message, and the phone asks for the next step.
- **Text-to-speech** receives `{"text":…,"voice":…}` and answers audio: a WAV (any rate, mono or
  stereo; resampled here), JSON with base64 `audio` and `sample_rate`, or raw 24 kHz mono PCM16.

Poki's instructions (language, brevity, one tool at a time, approvals) are in
`src/local-voice/backends.mjs`. Vision is not wired yet: `input_image` is accepted and ignored.

## Security

- The secret in the URL is the only credential. Treat the address like the Mac bridge's: run the
  server only on a network you trust, and pass `--host <this Mac's LAN address>` so other interfaces,
  such as a VPN, cannot reach it.
- The token is single-use; the secret file is `0600`. Logs contain event names, byte counts and
  transcript lengths, never audio or API keys.
- Tool calls still execute on the iPhone through PokiCore, with the same approval rules. A local
  server can ask for a tap, but only the person on the phone can allow a sensitive one.
- Audio stays on this computer unless `LOCAL_VOICE_STT_URL`, `LOCAL_VOICE_LLM_URL` or
  `LOCAL_VOICE_TTS_URL` points at another machine.

## Troubleshooting

- **"The local voice server did not answer."** Check the address and Wi-Fi, then iPhone Settings ›
  Privacy & Security › Local Network for Poki. The server must bind an interface the phone can reach
  (`--host 127.0.0.1` is only for the simulator).
- **Voice but no sound, or a chipmunk voice.** The server sends 24 kHz mono PCM16; a TTS device must
  be resampled to that. WAV input is resampled automatically.
- **Poki interrupts itself.** Echo cancellation is on (`setVoiceProcessingEnabled`); use the speaker
  rather than a laptop's far-field microphone, and keep the phone at arm's length.
- **No transcript.** With no STT URL the server answers an error event; the talk bar shows it. Raise
  the VAD threshold for a noisy room (`EnergyVad` in `src/local-voice/vad.mjs`).
- **Background talk stops.** The app keeps `.playAndRecord` / `.voiceChat` for the background, as on
  the OpenAI path; the local engine inherits the same eight-second follow-up and stall limits.

## Tests

```sh
npm test                                   # the server: auth, event order, VAD, tools, cancel
node bin/local-voice.mjs --mock --port 47841 --host 127.0.0.1
```

`PokiTests/LocalVoiceLinkTests.swift` drives one whole turn over the WebSocket from the simulator.
`PokiTests/QwenRealtimeSessionTests.swift` drives the Qwen protocol with a fake socket and a
hand-fired scheduler, and `PokiTests/QwenAccountTests.swift` covers the Qwen account, endpoint and
engine branches; neither needs the network. They use the same `xcodebuild test` run as the rest.

`LocalVoiceLinkTests` uses a fixed test address; start the server like this first, then run the
usual `xcodebuild test`:

```sh
mkdir -p /tmp/poki-local-voice-test
printf '{"secret":"test-secret-0123456789abcdef"}\n' > /tmp/poki-local-voice-test/local-voice.json
POKI_MCP_STATE_DIR=/tmp/poki-local-voice-test node bin/local-voice.mjs --mock --port 47841 --host 127.0.0.1
```

The test skips when nothing answers there.
