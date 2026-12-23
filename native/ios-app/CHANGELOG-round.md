# Nivo iPhone app: changes per round

What changed in each round, and what still needs the phone. Newest first.

## Health through Shortcuts (Unreleased, 2026-12-12)

Added:
- `health` reads the numbers a shortcut saves. HealthKit needs `com.apple.developer.healthkit`, which Apple's capability table gives to paid memberships only, so a free-Apple-ID build can never show the Health prompt; Shortcuts holds the Health permission itself. `HealthFile` (`Nivo/NativeTools/HealthFile.swift`) reads `health.txt` from Nivo's Documents folder — one metric per line, `name value date`, units fixed (millilitres, seconds, kilograms) — and is forgiving: an unknown name or an unreadable line costs only its own line.
- `HealthTool` uses the file whenever HealthKit is out of reach (no Health data on the device, or a signature that cannot carry it), and answers `summary` with each number, its date, and how long ago the shortcut saved the file; a file older than 48 hours says so and points at an automation. `log` explains that writing needs HealthKit.
- Settings › Connectors › System Permissions: tapping Health when it is unavailable (or after a request that discovers the missing capability) opens `HealthShortcutGuide` — why the restriction exists, five steps, the exact template with a Copy button, and buttons to Shortcuts and Health.
- Fourteen strings in English, Simplified and Traditional Chinese.

Needs the phone:
- The shortcut itself is built by the owner in the Shortcuts app; Nivo ships the guide and the format, not a signed shortcut file (a health shortcut cannot be authored and verified from this Mac).
- The end-to-end path — Shortcuts writes health.txt, `health` reads it, the guide opens — is covered by unit tests and the simulator's own container, but nobody has run it on the iPhone yet.

## Health that tells the truth, connector marks, a quiet launch (Unreleased, 2026-12-12)

Changed:
- Starting Nivo no longer opens Shortcuts. The recovery shortcut used to run on its own for Screen History whenever the loopback was down, which took over the screen on every launch without VPN. `LoopbackRecovery.Demand` now reaches the gate: `AppModel.canAutoRecoverLoopback(for:)` runs the shortcut for Screen History only when the owner turns on the new Setup toggle (`loopback.shortcut.autoRun`, off by default), while automation, pairing and signing — their own requests — keep it. `LoopbackRecovery.canRun` takes the demand, and `AppModel.mayAutoRunShortcut(for:byItself:)` holds the rule with a test.
- A Shortcuts automation that runs Nivo Loopback when Nivo opens is the silent path: it starts inside Shortcuts, never leaves Nivo, and the shortcut's own `/ready` call is what answers here. Setup says so under the toggle.

Fixed:
- Health's permission asked nothing and looked as if it had. `requestAuthorization` returns normally with no sheet when the signing carries no `com.apple.developer.healthkit`, and the page marked it asked anyway. The page and the tool now ask `statusForAuthorizationRequest` first (a sheet is only owed for `.shouldRequest`), keep Health at asked-or-denied (never allowed, which HealthKit does not reveal), and read the entitlement error to say the build cannot carry Health at all. `HealthPermissionProbe` caches what iOS answered; `NativePermissionMemory` remembers the missing capability so neither asks in vain again. HomeKit gives no such evidence, so Home no longer pretends to check a capability it cannot see.
- Canva, Hugging Face, Figma, Sentry and Vercel had no icon on the Connectors page. Hugging Face's artwork moved into the app's own catalogue, and the rest draw a brand-tinted monogram tile (`ConnectorMark`). Tests assert every preset has something to draw and every named picture is in the target's catalogue.

Needs the phone:
- The entitlement error can only be seen on the phone: the Simulator never refuses HealthKit, so the classification is covered by a unit test and the device by the new log line (`[health] authorization: …`).
- Nobody has tapped the new toggle, the permission page or the loopback sheet on the iPhone yet: Developer Mode is off, so automation cannot tap. Everything above is unit-tested and screenshot-checked in the Simulator.

## iPhone permissions, asked in advance (Unreleased, 2026-12-12)

Changed:
- Seven tools answer calendar events and schedules, reminders and memos, contacts, health, home accessories, nearby Bluetooth devices and the music library through their system frameworks instead of tapping the apps, each with an action and a bounded write (`Nivo/NativeTools/`). The chat offers them beside the web and file tools and leaves them out of the split view's.
- Each tool asks iOS for its permission on the first real call and nothing at launch. A refusal is answered in words with the setting to change, never by falling back to taps.
- Settings › Connectors grew a second-level page, System Permissions (`NativePermissionsView`), listing all seven with live status and one action per row: ask, open Nivo's page in Settings after a refusal, or nothing once allowed. The Connectors row counts the allowed ones, `3/7`. Health reads and Home are never reported to an app, so those two say when they were asked and point at Settings for the answer.

Needs the phone:
- Health and Home exist only on a device: HealthKit has no data in the Simulator, and HomeKit finds no homes without one. The permission page shows them as asked, not as allowed, and that is iOS's answer, not a missing check.
- Bluetooth is unavailable in the Simulator by design; the page says Unavailable there and the live test asserts it.

## Unreachable screens removed (Unreleased, 2026-12-10)

Changed:
- The standalone voice page is gone. It had no button anywhere in the app; `-nivoScreen voice` was its only way in. Talk with Nivo still starts from the message field's button and stays in the chat. `HomeRoute.voice`, its launch case and the `-nivoVoice` sample out of `VoicePage.swift` went with it, and the dock test no longer expects the route.
- The replaced three-tab layout's screens are gone with `App/MainTabs.swift`: `AgentsView`, `ApprovalsView`/`ApprovalsSections`, `SetupTab`/`SetupRoute`, `AdvancedView` and `AgentsRoute`. None had a button since Home became the six dock pages. `HealthRelayLoopbackTests` keeps its `AgentsAndRelayView` and `RelayView` checks and drops the `AgentsView` copy.
- `SettingsView` and its `SettingsHome` page are gone; `SettingsRoute`, `SettingsDestination`, `RelayView` and `ConnectorDetail` stay. The idle-stop choices moved to `AdvancedSettingsView`, the only page that offered them.
- `SetupView` (the single-page wizard replaced by `SetupChecklist` and `SetupStepPage`) is gone with its private `SetupFootnote`, `GlassActionRow`, `SectionCaption` and `LoopbackStatusRow`. `OpenSettingsRow`, `InstructionsCard`, `ConfirmCard`, `NoteLine`, `LoopbackPage` and `PairingPage` stay: `SetupStepPage` draws them. The test that asserted where setup opens now asks `SetupItem.firstOpen`, the live rule.
- Page pieces nothing drew any more: `ComposerPlusMenu`, `SitePage`, `CapsuleButton`, `GroupLabel`, `GroupFootnote`, `RowValue`, `SheetHeader`, `Grabber`, `StatusDot`, `HomeSectionHeader`, `NivoStatusLine`, `SettingsPill`, `SettingsChoiceCard` and `TypewriterText`. The two files that no longer hold the page they were named for are now `Setup/SetupPages.swift` and `Connect/SettingsPages.swift`.

Still kept on purpose: the `#if DEBUG` screenshot stages (`-nivoScreen bear`, `-nivoScreen fonts`) have no button either, but they are the build's screenshot tools.

Found on the phone (iPhone 12 mini, iOS 27.2.1, 0.5.3 build 2955, 2026-12-10):
- The built-in connection cannot read a VPN configuration on this install, so it was reported as a failure every time Nivo came to the front (once per return, not on a timer): `[loopback] local VPN: failed("Cannot read Nivo's VPN configuration…")`. The extension is embedded, so the build is the local-tunnel one; the signing that installed it has no Network Extensions, which is expected for a sideloaded build and is why this iPhone uses LocalDevVPN. Fixed: an unreadable configuration now means "this build has no built-in connection" — said once, `unavailable` rather than `failed`, `available` false so the Setup page stops offering it and a saved built-in choice moves to the external one, and the full reason still appears only when the owner asks for that connection. `LoopbackTunnel.unreadableConfigurationState(opening:)` holds the decision, with a test; the read itself cannot run in the Simulator, so the device path is covered by code and by this log only.
- Update check fails: `[signing] looking up the newest build: network: error sending request for url (https://api.github.com/…)`, so Updates reads 无法检查 and shows its red "cannot check for updates" banner. Earlier the same call got HTTP 404 for the private repository.
- Feed reports `[feed] search 1/1: failed (navigation)` (earlier runs: `(timeout)`) and stops with `build stopped: network` — the same GitHub-side network failure, not a feed regression.
- The signing certificate expired in 6 days 20 hours on 2026-12-17: the app stops opening then unless Nivo Setup renews it.
- Talk with Nivo says 实时语音 不可用 (no OpenAI key), and Senses is behind Face ID, which could not be cleared without taps.
- Taps are still unavailable to automation on this Mac (`DevToolsSecurity -status`: developer mode disabled), so every page above was opened with a launch flag and checked from a screenshot; nothing was driven by hand.

## Optional Live Activities (Unreleased, 2026-11-15)

- Turning off Live Activities no longer marks background setup as incomplete or displays “Nivo can’t stay on in the background yet” when location permission is already granted. Live Activity status and approval buttons remain optional; normal notification and in-app approvals are unchanged.

## Idle return to Nivo (Unreleased, 2026-11-15)

Changed:
- Returning to Nivo after the idle timeout keeps automation open until the return finishes. The foreground callback and another idle timer tick no longer close the session while it is still being used.

## Developer Mode only when the phone says so (2026-11-09, on standalone)

Changed:
- Nivo says Developer Mode is off only when the phone says so. A listener, tunnel or RSD failure after pair-verify says Nivo can't reach this iPhone and lists the checks in order: Setup › Loopback, Setup › Pairing, then Developer Mode; the Live Activity says Can’t Reach iPhone. A phone without cryptexd is asked for DeveloperModeStatus first. A runner that stops before it answers points to UI Automation and to trusting Nivo Runner's developer (#69).
- The Loopback page's text for a local interface with no answer says to reconnect and check Wi-Fi, then to pair again, then to check Developer Mode.
- The app acts on the launcher's failure code, not on words in its message. `-nivoLoopback noanswer` shows that Loopback state on a simulator.

Needs the phone:
- Reading DeveloperModeStatus through the tunnel's lockdown service.
- Home and the Live Activity after a listener, tunnel or RSD failure, for example with the proxy app turned off mid-connection.

## Remote pairing that does not answer (2026-11-09, on standalone)

Changed:
- When the loopback takes the connection but the phone's remote pairing service does not answer, Nivo no longer says to turn on Developer Mode. It points to Setup › Loopback, then to pairing again in Setup › Pairing with the loopback on; Home offers Open Setup and the Live Activity says Loopback or Pairing (#69).
- The Loopback page no longer shows only Working in that case: the loopback probe only connects, and a proxy app can take the connection even when it cannot reach the phone, so the page says the remote pairing service is not answering through it.
- That failure names the I/O error under "device socket io failed" and how long the connection was held, and the pairing check and the first runner failure log the loopback kind, the local VPN state, Wi-Fi and the network path.

Needs the phone:
- The failure in #69 itself: automation that stops after about 25 minutes idle with a proxy app carrying the loopback. Its cause is not known yet.

## From nivo/ios-integration (2026-11-08, onto standalone)

Changed:
- In-process path: an open of the automation session that has not answered in 5 s is waiting on iOS's passcode prompt. The Live Activity shows Passcode for automation, Nivo's home asks the owner, and the agent reads that only the owner can enter the iPhone passcode; when iOS gives up, the call fails with that reason (from #48).
- Live voice stops after its answer: 8 s with nobody speaking ends the conversation, lets go of the microphone and turns the orange dot off; speaking within the 8 s goes on in the same conversation, and one opened within 5 minutes of the last conversation with something said in it is told the last turns. In the background Nivo stops listening, also while connecting, unless a step it was asked for is running or its answer is still to be said, and then ends once that is said (from #50, #51).
- Live voice does not wait for the server for ever: an answer, the end of speech or the end of the audio that does not come (say, an error that names no request) ends the conversation after 60 s without a server event, or 30 s after Nivo went to the background. A running step is not cut off (from #52).

Needs the phone:
- The passcode card when Automation Mode comes back on more than 8 hours after the passcode was last entered.
- Live voice with a person speaking: the end 8 s after the answer, and the background stop.

## Round 10 (2026-11-07, on nivo/ios-integration), version 0.2.8

Changed:
- In-process path: the automation session is closed after the idle time, from Stop and when Nivo is turned off, so iOS's "Automation Running" banner shows only while an agent works, as on the runner path. The next agent request opens a new session (new generation; an action meant for the old one is refused). A restart NivoCore asks for closes and reopens the session instead of being ignored. `scripts/inprocess-sim/check.sh --cycle` checks close, refusal while closed, reopen, read, tap and type on a simulator, and CI runs all three check modes.
- The idle stop applies to the in-process path too (Settings > Stop When Idle For).
- Setup, loopback page: the chosen app's tag is live (Working while 10.7.0.1 answers, Not Answering while it does not, with a line saying what to do); Stash, Quantumult X and Clash Mi added as users report them (marked "as reported", with the lines to add); Egern left out for want of a documented setting.
- Setup, pairing page: on iOS 26 and earlier, where the phone cannot pair with itself, the page shows pairing from a computer (Nivo Setup) and the ways to send the file; Start Pairing and Pair Again appear only on iOS 27 and later. A pairing file opened from AirDrop or Files, or sent by `nivo://pairing?url=…&sha256=…` from Nivo Setup, lands in Nivo; `nivo://setup?relay=…` sets the relay.
- The pairing file and the setup state are kept in the Keychain as well, so a reinstall or a re-sign by a sideloading tool does not send the owner through setup again.
- iPad is in the device family with every orientation, and CI screenshots home, setup and connect on an iPad Pro 11 simulator. Beside another app (the iPhone Duo's side-by-side apps, iPad windows) Nivo's own process is never the front app; the driven app's part of the screen is the agent's screen: the tree's frames and the screenshot are relative to it and touches are moved back onto the screen (`PKInProcess.viewport`).

Needs the phone:
- That the banner goes within seconds of the idle stop, and that reopening asks for no passcode within the same boot.

## Integration (2026-11-08, nivo/ios-integration), version 0.2.7

Our branches merged onto the standalone branch (cdebb5d). 0.2.5 and 0.2.6 were our beta builds; this is the first version from the shared branch. By default only Nivo is installed: it automates the iPhone in its own process, and Nivo Runner is optional.

Changed:
- App screens in the website's design language, with Simplified Chinese; setup one tap away from every screen.
- Chat page with pi as the model loop (Anthropic, OpenAI, DeepSeek, Gemini, ChatGPT login), Nivo's details page, model settings and the voice page.
- Built-in local connection for using the iPhone on its own; it reconnects with backoff after a failure or drop, unless the owner turned it off or another VPN is up.
- One app by default: Nivo automates the iPhone in its own process through testmanagerd, without Nivo Runner. The session opens ahead of the first look, a session that fails to open answers at once and is tried again, and the clipboard works in-process. The runner path stays behind the switch in Settings > Diagnostics.
- When a task ends (do with finish, a client ending its session, the chat's turn ending, or the idle stop), the phone goes back to the app the task began in.
- do waits up to 115 s for the owner's approval (less behind a relay that gives up sooner) and runs in the same call once approved; the Live Activity's Allow, Deny and Stop do not open the app.
- NivoCore from cdebb5d: a launch reads until the launched app is in front; wait_until gets the time it asks for; a long call says where its time went.
- The relay accepts any https callback; its default request timeout is 180 s.
- A type that fails or times out is checked against the focused field before anything is sent again; the log keeps the failed step's error line without the typed text.
- The hand-off card's content line is a fixed short line per kind; the agent's own note is in the alert and the issue row.
- The chat shows the setup bubble while a step is left after pairing.

Needs the phone:
- Chat with pi on real keys and the ChatGPT login; voice with a person speaking.
- The local connection's reconnect after a failure, and no reconnect after it is turned off in Settings.
- An approval that takes about 45 s, through the relay.
- The in-process path's tree compared with Nivo Runner's; a failed type in a field with a placeholder on the in-process path.

## Round 9 (2026-11-07, unattended gym round continued, 9:00 am-12:00 pm ET), version 0.2.5

Changed:
- NivoCore (dev/ios-core 1ca12e5) after six more gym runs, now also on Settings, Contacts, Safari and Photos, an alert popping up mid-scroll and an app relaunch under wait_until: scroll_to drags (84 % of the area, no momentum) and reads between drags, so a row can no longer be flicked past unread; a launch re-reads inside the call until the launched app is in front (the tree was the old app's over the new app's picture); wait_until keeps the time it asks for; the keyboard's own Go/Search/Return key is tapped for {key: "return"}; a system alert over a launched app, an alert over a scrolled list, a field the app replaced after typing, and an app that is not installed are all said in one line; when no picture comes at all, the last picture is attached with its age; a long call ends with where its time went ("took: ...").
- Gym (dev/ios-gym d062708): interrupt scenario (alert mid-scroll), system apps, permission alerts answered, the runner waited for while it restarts.

Needs the phone:
- JD.com and WeChat feeds with scroll_to across calls; Safari address bar with the Go key; a permission alert over a launched app.

## Round 8 (2026-11-07, unattended gym round, 1:30-5:00 am ET), version 0.2.4

Changed:
- Live Activity: a tap on it never opens Nivo (a no-op intent under every surface, no links); the island stays compact during steps.
- Hand-off: the agent can hand a screen to you (passcode, password, verification, payment, other) with its own words; the Live Activity shows "Your turn" with Done; inputs pause, reads go on, the agent keeps polling. The runner's own passcode prompt after a restart uses the same card (the launcher waits up to 5 min).
- NivoCore (dev/ios-core 37fe4d8) after twelve gym runs on the simulator: a wedged app no longer blocks the runner for good (15 s watchdog, restart, "this is the new runner" note); a picture from outside the runner when the runner gives none; busy answers carry the picture and are not errors; a timed-out tree is read again in the same call (fewer children, then shallower); scroll_to reports progress and continues on the next call, never "unknown", never swipes past an unread screen (a swipe moves at most 70 % of the area; an unread swipe is read first), and names the found element's number; taps on containers name the buttons inside; no more GET /element/active (the keyboard in the tree is the focus signal); web views say to read again while their parts load.
- App unit tests run on the simulator in CI (fake launcher: loopback drops, pairing, the agent's view of the runner, the passcode card).
- Nivo Gym (native/ios-gym): ten hard screens and three faults scored per commit; all pass on 9e06c49.

Needs the phone:
- The hand-off card and Done on the Lock Screen and the island; a tap on the island that does not open Nivo.
- JD.com / WeChat again: tree reads under their animations, scroll_to across long feeds, the watchdog's restart if an app wedges.
- The passcode card after a restart.

## Round 6 (2026-11-07, after the 10:32 pm ET Mail test), version 0.2.2

Changed:
- Nivo stays out of the agent's way: no Dynamic Island pop-up per step, at start or on an app switch (approval, problem, pairing and finish only); the island area is never listed in the tree; if a tap lands in Nivo, NivoCore brings the previous app back; Allow from the Live Activity reaches NivoCore 1.5 s after the tap.
- Live Activity margins for iOS 27's container (22 pt sides, 18 pt top/bottom; expanded island 24/18/22 pt).
- NivoCore: the action clock starts once the runner answers; per-action budgets in a batch; "buy" inside "Best Buy" is not a payment.
- The app logs when Nivo came to the front during a step.

Needs the phone:
- No Nivo in front after taps near the top of Mail or X; the action after Allow runs in the right app.
- Lock Screen and expanded island without clipped text.

## Round 5 (2026-11-07, after the 00:20Z phone test)

Changed:
- Events reach the screen for the app's whole life. After the first Turn off, no steps or approvals reached Home or the Live Activity (the event stream ended with the task that read it). One pump now lives in AppModel for the app's life.
- Stop really ends the runner: Nivo ends the WDA session, asks the runner to shut down, the launcher ends its process, and Nivo watches for up to 30 s. The "still running" notice only appears after 10 s and clears by itself once the runner is gone. The launcher reports what happened to the process.
- Live Activity: fits inside the system's height on every surface, 16 pt insets, no clipped corners; a silent small pop-up for each step; the large card for approvals; no gradients.
- Pairing is a real file check. Re-pair is always offered in Setup, a refused pairing is shown with "Pair again", the Agent tile and Setup agree, and a passcode hint shows while the runner takes long to start.
- Design: no gradients anywhere (Home, runner screens, Live Activity); rounded type on Home to match Nivo Runner; the Agent tile says Idle or Working instead of Off; Copy log has an icon; the Live Activity preview link is gone from Debug.
- Runner opened by hand stays on its own screen with an Open Nivo button (no automatic switch). Started by Nivo it shows the in-use screen.
- Version 0.2.1 shows in Settings and the log header (was 1.0 (1)).
- Launcher: disk image mount capped at 120 s, failures named by cause (network, image refused, image bad, timeout) with the right fix; a bad image is downloaded again.

Needs the phone:
- Stop ends the runner within seconds and the notice clears.
- Each step pops up in the island and approvals show the large card with Allow and Deny.
- Scrolling and the element tree while an agent works (NivoCore fixes land next).
- Re-pair from Setup and the passcode hint after a force quit.

## Round 4 (2026-11-06, after the 11:51Z phone test)

Changed:
- Steps are plain words everywhere (NivoCore StepLabels.swift), e.g. Tap “Send”, then type “hi”. No JSON on Home, the Live Activity or in approvals.
- Home redesigned: a hero card with live tiles for Agents, Runner and Loopback, an approval card with a countdown, a Now card (current step, latest screen, Stop), setup progress, a step timeline, runner settings, and Issue cards that each name one fix (runner stopped, loopback off, offline, location denied, approval ran out, Live Activity off).
- Approvals: the Live Activity pops up by itself. If it isn't running, a notification says to open Nivo.
- Runner: the idle stop default is now 2 min, so long tasks keep the banner. Every restart request is logged with whether the runner answered. Stop checks 8 s later that the runner really ended, and says so if not.
- Runner screens: NivoRunnerHost draws a designed screen as soon as the scene is up, both in use and opened by hand, so it is never black. Opened by hand, it opens Nivo after 1.2 s.
- Scrolling: the loopback check no longer redraws the screens every 3 s.
- Debug: Copy log and Share log (AppLog; it never holds what is typed into password fields).
- Merged dev/ios-core db52fe9 (WeChat Send hit-test; approval time no longer eats the actions' time).

Needs the phone:
- No flicker of the automation banner during a long task, and Stop ends it within a few seconds.
- The approval pop-up and its notification; Allow and Deny from the Lock Screen.
- Opening Nivo Runner by hand shows its screen, then Nivo.
- Scrolling on Home stays smooth while Nivo is on.
