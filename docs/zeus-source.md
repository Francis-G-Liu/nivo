# Zeus / AltStore Source Guide

This document explains where Nivo's online sideloading source lives and how future agents refresh it after publishing a new `local-vX.Y.Z-BUILD` unsigned IPA release on `Francis-G-Liu/nivo` (currently a **PUBLIC** repository).

## Live Source URLs

Add either URL directly in **Zeus**, **AltStore**, **SideStore**, **Feather**, or **ESign**:

- **Local edition (`Nivo-unsigned.ipa`, includes `NivoTunnel.appex` + `NivoWidgets.appex`)**
  `https://raw.githubusercontent.com/Francis-G-Liu/nivo/zeus-source/source.json`
- **External edition (`Nivo-external-unsigned.ipa`, no packet-tunnel extension — suited for free Apple ID / sideloading)**
  `https://raw.githubusercontent.com/Francis-G-Liu/nivo/zeus-source/source-external.json`
- **App icon**
  `https://raw.githubusercontent.com/Francis-G-Liu/nivo/zeus-source/icon.png`

Both sources are intentionally split so each uses `bundleIdentifier: "com.francisliu.nivo"` without conflicting in the same feed.

## Where Everything Lives

- **Generator script**: `scripts/release/update-zeus-source.py`
  - Reads GitHub Releases from `Francis-G-Liu/nivo` via `gh api`.
  - Includes non-draft tags matching `^local-v(\d+\.\d+\.\d+)-(\d+)$`, sorted by numeric build descending.
  - Emits AltStore v2 `versions[]` (with `buildVersion`, `date`, `downloadURL`, `size`, `minOSVersion`, `sha256` from GitHub `digest`) plus app-level mirror fields (`version`, `versionDate`, `versionDescription`, `downloadURL`, `size`) for older parsers.
  - Keeps `appPermissions.entitlements` empty (`[]`).
- **Published GitHub branch**: orphan branch `zeus-source` on `origin` (`https://github.com/Francis-G-Liu/nivo.git`), containing `source.json`, `source-external.json`, `icon.png`, and `README.md`.
  - Never push source-feed files to protected `main`.

## How to Refresh the Source After a New Build

### 1. Publish the new unsigned IPA as a GitHub pre-release

Follow the existing `local-v<VERSION>-<BUILD>` naming convention (example for `0.5.4 (2962)`):

```sh
(cd out && shasum -a 256 Nivo-unsigned.ipa > /tmp/nivo-SHA256SUMS)
gh release create "local-v0.5.4-2962" \
  out/Nivo-unsigned.ipa \
  /tmp/nivo-SHA256SUMS#SHA256SUMS \
  --repo Francis-G-Liu/nivo \
  --target <COMMIT_SHA> \
  --prerelease \
  --title "Nivo 0.5.4 (2962) test build" \
  --notes-file /tmp/nivo-notes.md
```

Attach `out/Nivo-external-unsigned.ipa` to the same release (when built) so `source-external.json` advances too. Do not use official `app-*`, `ios-*`, or `desktop-*` tags by hand.

### 2. Regenerate and push the `zeus-source` branch

Use a temporary directory so the main working tree (`Nivo-0.5.3`) is untouched:

```sh
TMP=/tmp/nivo-zeus-source-refresh
rm -rf "$TMP"
git clone --branch zeus-source --single-branch https://github.com/Francis-G-Liu/nivo.git "$TMP"

python3 scripts/release/update-zeus-source.py --out-dir "$TMP"
cp docs/images/nivo-app-icon.png "$TMP/icon.png"   # Only needed when the icon changed

cd "$TMP"
git status -s
git add source.json source-external.json icon.png
git commit -m "chore(source): refresh Zeus/AltStore source"
git push origin zeus-source
rm -rf "$TMP"
```

### 3. Verify anonymously (no auth headers)

```sh
curl -sS -o /dev/null -w "%{http_code} source.json\n" \
  https://raw.githubusercontent.com/Francis-G-Liu/nivo/zeus-source/source.json
curl -sS -o /dev/null -w "%{http_code} source-external.json\n" \
  https://raw.githubusercontent.com/Francis-G-Liu/nivo/zeus-source/source-external.json
curl -sSL https://raw.githubusercontent.com/Francis-G-Liu/nivo/zeus-source/source.json \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); v=d["apps"][0]["versions"][0]; print(v["version"], v["buildVersion"], v["size"], v["downloadURL"])'
curl -sSLI -o /dev/null -w "%{http_code} latest ipa\n" "<downloadURL-from-above>"
```

All checks must return `200` and show the expected version/build/size. Note that `raw.githubusercontent.com` caches responses briefly (usually seconds to a few minutes), so wait a moment if an immediately-pushed update still shows the previous build.

## Notes & Caveats

- **Public access**: Because `Francis-G-Liu/nivo` is public, anyone can download the JSON and unsigned IPAs.
- **Edition lag**: If only `local` (`Nivo-unsigned.ipa`) was built for a release, `source.json` moves forward while `source-external.json` stays on the latest release that includes `Nivo-external-unsigned.ipa`.
- **Keep old coexisting app**: When testing on the owner's phone, keep the existing older coexisting Nivo install — do not delete it.
