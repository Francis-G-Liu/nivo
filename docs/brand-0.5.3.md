# Nivo iOS 0.5.3 brand pass

This note records the 0.5.3 internal visual direction and how the app carries it, for the product
review and for the next person who touches these surfaces. It is a design record, not a functional
specification: the information architecture, content and interactions remain the ones the product
specification defines.

## The direction

The two 0.5.3 sketches ("Nivo 新应用图标方案" and "Nivo iOS 内部 UI 视觉方向") give the app one
palette and one character:

| Use | Colour |
| --- | --- |
| Titles, navigation, primary buttons | deep indigo `#303456` |
| Pages and the companion | warm white `#FFF9F2` |
| The companion's eyes and smile | ink `#353044` |
| Secondary words, borders, low emphasis | system neutrals |

The companion is an original rounded, warm-white character with two soft ear-like bumps, round eyes
and a restrained smile. It peeks in from the bottom edge. The direction gives it four jobs — the
welcome, an empty state, a waiting/loading state and a small success note — and says it must never
cover the content it accompanies. It also rules out robots, a glowing mono-eye, tech trails, sound
waves, NFC/Wi-Fi marks, personified chat bubbles and other AI-tech imagery, and asks that a state be
said in words, never by colour alone.

## Where it lives in the code

| Piece | File |
| --- | --- |
| Palette tokens | `native/ios-app/Nivo/App/Theme.swift` (`Tint.brandIndigo`, `brandCream`, `brandInk`, `brandOnIndigo`, `brandPage`, `brandCard`, `brandSecondary`, `brandLine`, `brandSoft`, `brandLinkText`) |
| Companion and hero card | `native/ios-app/Nivo/Brand/NivoCompanion.swift` (`NivoCompanion`, `NivoBrandHero`) |
| App icon source | `docs/images/nivo-app-icon.png`, drawn by `native/ios-runner/branding/render-app-icon.swift` |
| Generated icon, in-app mark and fallback | `native/ios-app/scripts/make-assets.sh` (`AppIcon`, `NivoIcon`, `Bear`) |

## What the pass changed

- **App icon (task 6).** `docs/images/nivo-app-icon.png` is the new full-bleed 1024 × 1024 icon:
  deep-indigo ground, warm-white companion, ink features. `make-assets.sh` derives the Home Screen
  icon, the in-app mark and the fallback app icon from that one image.
- **New Home (tasks 4 and 7).** `HomeDashboardView` led with a `NivoBrandHero` welcome card
  (greeting and its one line on the indigo ground, companion peeking from the bottom edge). A
  "This version" section gives direct entries to Voice, Feed and Connectors. The primary buttons,
  selected chips and section links across the Home pages use the brand tokens; a selected chip also
  shows a checkmark and carries `.isSelected`, so the choice is not colour-only. That dashboard has
  since been removed: the six dock pages are the whole of Home, and `nivo://home` no longer opens a
  page.
- **Feed (task 3).** The feed's title and controls carry the indigo, the waiting card shows the
  companion beside the stage words, and the empty state uses the indigo card with the companion.
  The story list itself is untouched: content stays the protagonist.
- **Local voice (task 2).** The standalone voice page this pass restyled has since been removed: it
  had no entry in the app and opened only from the `-nivoScreen voice` screenshot flag. Talk with
  Nivo stays in the chat.
- **Localization.** New user-facing strings are in `Shared/Localizable.xcstrings` with English source
  keys and Simplified and Traditional Chinese entries.

## 2026-12-22 palette unification

A follow-up pass unified the remaining bright-blue surfaces onto the same deep-indigo (`#303456`), warm-white (`#FFF9F2`) and deep-indigo-black (`#14162A`) palette:

- `Nivo/App/Theme.swift`, `Nivo/App/StartStyle.swift`, `Nivo/Chat/HomeBackdrop.swift` (plus regenerated `Nivo/LaunchArt/LaunchBackdrop.png` and `LaunchBackdropDark.png` via `scripts/make-launch-backdrop.sh`).
- `Nivo/Chat/TaskCard.swift`, `Nivo/Chat/MessageBubble.swift`, `Nivo/Chat/QuestionCard.swift`, `Nivo/Chat/NivoDetailsView.swift`, `Nivo/Chat/HomeView.swift`, `Nivo/Chat/ChatView.swift` (Stop button progress ring set to `Color(light: 0xC8CAE6, dark: 0x303456)` for contrast against `Tint.solid`).
- `Nivo/Home/SpaceStore.swift` (`.app` and `.sparkles` gradients), `Nivo/App/WhatsNew.swift`, `Nivo/Capsule/AppPickerCatalog.swift` (`highlightBlue`).
- `Shared/ActivityTheme.swift`, `Shared/ActivityCardGround.swift`, `Nivo/LaunchArt/LaunchScreen.storyboard`, `Nivo/LaunchArt/README.md`, `desktop/app/src/styles.css`, `desktop/mac/Sources/NivoSetup/App.swift`, `native/ios-runner/branding/brand.sh`.
- `Nivo/ConnectorIcons/huggingface.svg` and `huggingface-dark.svg` copied from `Nivo/ProviderIcons/` so `Connector-huggingface` renders in both appearances.

## What was deliberately left alone

- The 3D Nivo bear in the chat (`Chat/HomeView.swift`, `Nivo/Bear/`), the launch bear (`Nivo/LaunchArt/LaunchBear.png`) and the Live Activity poses (`Nivo/ActivityBears/`). The companion is a 0.5.3 mark used for the four states above, not a replacement for the bear.
- Semantic category colours (for example `SpaceKind.weather` sky blue, green, amber and red).

## Verification

- `xcodebuild build` for the iOS Simulator (`Nivo.xcodeproj`, Debug): `** BUILD SUCCEEDED **`.
- `NivoCoreTests` (SwiftPM): 494/494 passed.
- `NivoLoopbackTests` (SwiftPM): 4/4 passed.
- `test_loopback_shortcut.py`: 8/8 passed; `loopback-shortcut.py verify-app`: ok.
- `NivoTests` on `iPhone 18 Pro` (iOS 27.0, `-testLanguage en -testRegion US`): 14 targeted suites passed, including `FeedPageTests` (17/17), `FeedEngineTests`, `FeedLocalizationTests`, `FeedWebTests`, `HomePageTests`, `HomePagerTests`, `HomeStoresTests`, `LaunchScreenTests`, `ResultCardLookTests`, `NativeToolsTests` (12/12), `LoopbackShortcutFileTests`, `GeminiRetryTests`, `MemoryPageEditTests` and `ConnectorTests` (including `Connector-huggingface`).
- Screenshots (`build/design/after-empty.png`, `after-darkempty.png`, `after-working.png`, `after-launch-light.png`) captured on `iPhone 18 Pro` (1206 × 2622) and compared against `before-*.png`.
- Not covered by automated tests: Dynamic Type companion reserve at very large text sizes, physical-iPhone HealthKit / Shortcuts `health.txt` flow, `loopback.shortcut.autoRun` toggle and free-signing renewal (see `native/ios-app/CHANGELOG-round.md`).
