# Release channels

Nivo and Nivo Setup offer Beta updates. The phone and desktop settings no longer ask users to choose a channel. Historical Stable, Alpha and Pre-alpha preferences also use Beta. A missing Beta does not select a preview build.

Configured clients read a signed R2 catalog first. Network failures fall back to GitHub with a visible notice. Invalid signatures, unsafe URLs, redirects and corrupt downloads stop the operation. For an asset already selected from R2, fallback uses the same GitHub release and filename and still verifies the signed size and checksum. See [Update sources](update-sources.md) for configuration and recovery.

The build and approval stages below remain in place. Their tags describe release preparation and compatibility with installed clients; they are not channel choices in the new app.

| Stage | Tag | GitHub release |
| --- | --- | --- |
| Stable compatibility | `app-X.Y.Z` | full release for older Stable clients |
| Beta | `app-X.Y.Z-beta.K` | the user-facing update |
| Alpha | `app-X.Y.Z-alpha.N` | approved testing before Beta |
| Pre-alpha | `app-X.Y.Z-prealpha.N` | automatic development build |

A manual unsigned build for testers is not a channel release: it uses an `app-v<version>` tag (`release-nivo.yml`), carries the build number in the IPA's `CFBundleVersion` rather than the tag, and never becomes a promotion source. The app and Nivo Setup read the Beta (`app-*`) releases and the signed R2 catalog, so a manual build does not appear as an update. GitHub may still show it as the Latest release when it is the only full (non-pre-release) release; that badge is not a channel and the clients do not read it.

Older clients retain their original selection rules. Stable takes Stable if one exists; Beta includes Stable; Alpha adds Alpha; Pre-alpha adds all previews. Removing their compatibility releases would strand users. Publish the migration build through their existing GitHub paths before relying on R2. Keep independently numbered compatibility releases so old clients cannot reuse a signing archive cached under a rolling tag.

## When GitHub refuses the release list

When using the GitHub fallback, Nivo Setup, the checkout installer and the iPhone app read `api.github.com` without signing in. GitHub limits these anonymous requests per network address, and everyone
behind the same address shares that limit. Over it, GitHub answers 403 or 429, and the error reads
`Could not read Nivo's releases from GitHub` with the status. The error does not say whether it was
the limit or another refusal, but a 403 or 429 here is usually the limit. The phone shows an update-check error.

Retrying at once does not help, because each attempt is another request against the same limit. Switch to
another network or proxy node and try again, or wait an hour. In Nivo Setup, Install from an IPA
File installs a `Nivo-external-*.ipa` and the `Nivo-signing.zip` beside it downloaded from the
release page in a browser, which does not read the list. Use it only over a Nivo signed with the
same Apple Account.

Nivo Setup orders versions so that `0.3.0-beta.1 < 0.3.0-beta.2 < 0.3.0 < 0.3.0-712`: a pre-release
suffix sorts below the plain version, a build number above it.

Until November 2026 app releases were tagged `ios-vX.Y.Z`, `ios-vX.Y.Z-beta.K`, `ios-alpha-X.Y.Z-N` and
`ios-prealpha-X.Y.Z-N`; Nivo Setup reads both schemes. Older Nivo Setup builds that do not recognize `app-*` still need the old
rolling releases `ios-prealpha-latest` and `ios-alpha-latest`, which carry the Nivo Setup update too.
Compatibility depends on the build, not just the 0.2.2 version label: revision `481faf22`, whose main commit count is
661, already recognizes both schemes. This is a source check, not a check of the shipped binary. Pre-alpha and Alpha continue to publish those compatibility
copies. New Betas use `app-*`; the independently numbered `ios-beta-*` compatibility records below remain available to installed clients.

N is the number of commits reachable from the source commit, on `main` or the hotfix branch. New Beta IPA filenames retain the numeric build, which must match `CFBundleVersion` inside the app. Stable filenames carry the promoted Beta's build too (`Nivo-external-X.Y.Z-N.ipa`), because installed Nivo 0.4.0 and earlier read the build from the name and never install an update that has none.

## One build, promoted

Only the pre-alpha step compiles. Each promotion copies that same IPA to the next channel, so
testers on Alpha run the file that was tried on Pre-alpha, and Beta runs the file the Gym scored.

1. **Pre-alpha, automatic.** Every merge into `main` runs `.github/workflows/prealpha.yml`: one
   macOS job builds the external IPA, tags `app-<VERSION>-prealpha.<N>` and replaces the files of
   `app-prealpha-latest`. Its artifact is kept 90 days for later promotions.
   Re-run a failed main build from its existing Actions run.
   To build a hotfix, dispatch Pre-alpha from `main` with a `hotfix/` branch and version.
   Its files go to the versioned Pre-alpha release. If publishing stops at a draft,
   retry with the same version and keep the branch at the original source commit. The successful run publishes its
   files and notes together. Ordinary promotions continue to use
   the rolling `app-prealpha-latest` release and look up artifacts from pushes to `main`.
2. **Alpha, after approval.** Actions > Promote to Alpha > Run workflow (`promote-alpha.yml`), with a
   pre-alpha tag or empty for the current main build. For a hotfix, provide its versioned
   pre-alpha tag and enable **Promote a versioned hotfix Pre-alpha**. The workflow selects the
   newest successful run for that commit, version, and build. It runs the alpha tests on that commit (`ios-app.yml`:
   NivoCore and loopback tests, in-process field, apps and idle-cycle checks, simulator smoke test,
   agent chat end to end; Nivo Setup's core tests), then waits for approval in `alpha`, tags `app-<VERSION>-alpha.<N>` and puts the
   pre-alpha's IPA and Nivo Setup files into `app-alpha-latest`.
3. **Beta, by PR.** Actions > Propose promotion > beta (`propose-promotion.yml`), with an alpha tag or
   empty for the current Alpha. The Nivo Release Bot opens a PR that adds the promotion to
   `.github/channels.json` and moves `native/ios-app/VERSION` to the next patch version. The PR's
   `promotion gate` check (`promotion-gate.yml`) verifies that `CHANGELOG.md` has a dated entry for
   this version, runs the Gym on that commit and passes when neither scorecard has more failures
   than the last beta's. Merging waits for approval in `beta`, re-checks `CHANGELOG.md`, then
   publishes `app-X.Y.Z-beta.K` (`publish-promotion.yml`) with that changelog section in its release
   notes and the scorecards attached, and creates `release/X.Y` on a version's first beta.

   Promotions only move the patch version. To start a new minor version (0.3.x to 0.4.0), the
   repository owner merges a PR that sets `native/ios-app/VERSION` to it; the pre-alpha built from
   that merge is the first build of the new version, and later promotions bump its patch as above.
4. **Stable, by PR.** Propose promotion > stable, with a beta tag or empty for the newest beta. The
   gate verifies `CHANGELOG.md` has a dated entry for `X.Y.Z` and passes once that beta has been out
   for `soak_days` (3, in `.github/channels.json`) and no issue labelled `blocker` is open. To ship
   sooner, add the `soak-override` label to the PR, or give a reason in the proposal's skip field
   (it is kept in `channels.json`). Merging creates the `app-X.Y.Z` draft with that changelog
   section and stops there. A free private repository cannot attach required reviewers to an
   environment, so publish it by running **Publish promotion** with `approve_stable=true`; that run
   reuses the draft, checks its files again and takes it out of draft.

Every publish creates a draft first, checks its file count, then publishes: Beta in the same run,
Stable after the `approve_stable` dispatch. Releases carry
`Nivo-external-<name>.ipa`, `Nivo-signing.zip`, `nivo-relay-worker.js` (the relay Worker Nivo Setup
deploys) and `SHA256SUMS`, plus Nivo Setup's `NivoSetup-*` installers and `SHA256SUMS-desktop.txt`.

## Installed clients

New Beta promotions retain `Nivo-external-X.Y.Z-N.ipa` and mirror the approved files into the signed R2 catalog. The older Beta filename limitation below still matters for releases already published and older clients. Keep compatibility records until their actual selectors have been checked. See [Update sources](update-sources.md#acceptance-without-changing-the-installed-phone) for the old-client entry, source evidence and isolated outage plan, and [Internal preview testing](update-sources.md#internal-preview-testing) for testing without adding another user channel.

A Nivo or Nivo Setup that is already installed picks its update with the code it shipped with, so a
release has to suit that code as published. Two of its rules decide the layout. Both are in every
Nivo published so far and in Nivo Setup 0.2.2 (661).

- **The file name is the build.** The picker reads the version and build from the IPA's name
  (`installable` in `desktop/core/src/release.rs`). Nivo on the iPhone installs an update only once
  the copy it signed reports that same version and build (`updateNotReady` in
  `native/ios-app/Nivo/Signing/SelfSigner.swift`). A Beta's `Nivo-external-0.4.0-beta.1.ipa` is
  offered as build `beta.1`, the signed copy reports its number, and Install never starts. Nivo
  Setup's Renew has no such check and installs the file.
- **One `Nivo-signing.zip` per tag.** `fetch` keeps downloads in a folder named after the release
  tag and uses a `Nivo-signing.zip` that is already there. On a rolling tag, a new build is signed
  with the entitlements cached from an earlier one. This is harmless while the entitlements do not
  change; `publish-compat.sh` prints a digest to compare.

Until people have a Nivo without these rules, a Beta gets two more releases, made by hand from the
same Pre-alpha files:

| Release | Tag | Made | Picked by |
| --- | --- | --- | --- |
| The Alpha, on its own | `app-X.Y.Z-alpha.N`, the tag Promote to Alpha made | after Promote to Alpha | Alpha users, in place of the rolling release (same build, published later) |
| The Beta, under its build number | `ios-beta-X.Y.Z-N` | public just before the Beta is approved | Stable and Beta users, in place of `app-X.Y.Z-beta.K` (a build number sorts above `beta.K`) |

Both carry `Nivo-external-X.Y.Z-N.ipa`, `Nivo-signing.zip`, `nivo-relay-worker.js` and `SHA256SUMS`.
`scripts/release/publish-compat.sh` makes them in three steps:

1. `check` (the default) downloads the Pre-alpha run's files and verifies them. Run it before
   Promote to Alpha too: it prints the digest of the entitlements in `Nivo-signing.zip`, and a
   changed digest has to be known before a rolling tag hands the new build to clients that cached
   the old zip. For a hotfix, the same command checks the files from its versioned Pre-alpha release.
2. `draft` uploads a draft release, which no client can see.
3. `public --confirm <tag>` checks the draft again, file by file, against the same Pre-alpha files,
   and only then makes it public. A draft with a file missing, a file from another build or another
   title stays a draft: delete it and run `draft` again. Without `--confirm` it prints the tag and
   the files and publishes nothing.

`draft` and `public` are not behind an environment approval. Only the repository owner runs them, or
someone the owner has told to for that build; agents do not, and a draft that exists is not that
permission. Releases of a later version sort above both. A Stable's `Nivo-external-X.Y.Z-N.ipa`
carries the promoted Beta's build, so older clients read the same version and build from its name as
the signed copy reports, and the Stable needs no second release.

To take a Beta back, return `app-X.Y.Z-beta.K` to a draft first and `ios-beta-X.Y.Z-N` second. In
the other order Stable and Beta users are offered the beta-named file alone and stay on an update
they cannot install. Afterwards all three channels fall back to the Alpha, which is the same build:
taking releases back does not take a build away from people, and a Nivo that installed it does not
go back. A bad build is replaced by publishing a newer one.

Before publishing, `node scripts/release/first-hop-check.mjs <plan> --build N` prints what Nivo 0.3.1
and Nivo Setup 0.2.2 (661) pick on each channel after every step of a plan in
`scripts/release/plans/`, and fails when a channel ends on another build or on an update it cannot
install. `--live` reads today's releases from GitHub in place of the saved copy; with
`plans/as-published.json` it shows where a release stands after each real publish.
`plans/withdraw-beta.json` replays taking a Beta back.
`scripts/release/oracle.sh` runs the picker cut from the `app-0.3.1-alpha.752` source over the same
releases and fails when the script's port of it answers differently.

## Setup-only updates

A public `desktop-vX.Y.Z` prerelease can reach Nivo Setup through the signed Beta catalog on its own schedule. Publish both installers from the same build and their desktop checksum list, then run **Mirror approved release to R2** on `main` with the exact desktop tag. The repository owner approves the `beta` job. Users can then find the Setup update through their normal update check. Phone updates and the phone installer continue to select the numbered Nivo Beta. See [publishing an approved release](update-sources.md#publishing-an-approved-release).

## Branches

- `main`: trunk; changes land through a PR. Every merge is a pre-alpha.
- `dev/<topic>`: one change, one PR into `main`, deleted on merge.
- `release/X.Y`: from a version's first beta; takes cherry-picked fixes from `main` for later betas
  and X.Y.Z hotfixes.
- `promote/<channel>-<version>`: the bot's promotion PRs.

## Checks

`pr-checks.yml` runs on every PR into `main` or `release/**`, on Linux only so it never takes one of
the 5 macOS runners: Nivo Setup's core tests, the Rust lockfiles, and the workflows (actionlint).

## Setup (once)

- A GitHub App for the bot (Contents, Pull requests and Workflows read and write; Actions and Checks
  read), installed on this repository, with its id and private key in the Actions secrets
  `NIVO_BOT_APP_ID` and `NIVO_BOT_PRIVATE_KEY`.
- Labels `promotion`, `soak-override` and `blocker`.
- The `alpha`, `beta`, and `stable` environments exist. This repository is private on GitHub's free
  plan, which cannot attach required reviewers to an environment: a job in one of them starts as
  soon as its workflow is dispatched. Publishing therefore starts only when the owner runs the
  workflow, and a Stable needs `approve_stable=true` in addition. Agents must not run or approve
  these workflows on the owner's behalf.
- Branch protection and required checks also need GitHub Pro or a public repository. Until then the
  PR workflow is a convention the owner follows, not something GitHub enforces: the `PR checks`
  jobs and `promotion gate / verdict` show on each PR but cannot block a merge.

### Actions secrets

Set these in Settings > Secrets and variables > Actions. A workflow that needs a missing secret fails
or skips the step it enables, so add all of them before the first release.

| Secret | Used for |
| --- | --- |
| `NIVO_BOT_APP_ID`, `NIVO_BOT_PRIVATE_KEY` | The Nivo Repo Bot GitHub App: promotion PRs, comments, and the signatures branch. Without them, actions fall back to `github-actions`. |
| `NIVO_R2_ACCESS_KEY_ID`, `NIVO_R2_SECRET_ACCESS_KEY`, `NIVO_R2_ENDPOINT` | The R2 credential and endpoint for the signed Beta catalog. |
| `NIVO_RELEASE_SIGNING_KEY` | The Ed25519 catalog signing key. See [Publishing an approved release](update-sources.md#publishing-an-approved-release) for the formats. |
| `MACOS_CERT_P12`, `MACOS_CERT_PASSWORD` | Developer ID signing of the macOS installer. |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID`, `NOTARY_KEY_P8` | Notarization with an App Store Connect team key. |
| `NOTARY_APPLE_ID`, `NOTARY_APP_PASSWORD`, `APPLE_TEAM_ID` | Notarization with an Apple Account and an app-specific password; use this set instead of the team key. |

The signing and notarization formats are in [Nivo Setup for Mac](../desktop/mac/README.md#developer-id-signing-and-notarization).

## Fallback

`channel-release.yml` still builds from a pushed alpha or pre-alpha tag
(`native/ios-app/scripts/cut-release.sh`). Its publish job uses `alpha` only for alpha tags. Pre-alpha tags publish without environment approval.
It starts with cold caches (about 20 minutes) and will be
removed once the pipeline above has shipped a few builds.

App releases can be marked Latest, for example a Beta published as a full release. The Mac
server's update notice (`src/update-check.mjs`) only understands Nivo MCP's `vX.Y.Z` tags, and links
to Nivo MCP's prebuilt package name its `vX.Y.Z` release instead of `releases/latest`.

## Approval coverage

A free private repository cannot require reviewers, so an environment name does not by itself wait
for anyone. Pre-alpha builds and publishes automatically from `main`. Alpha, Beta, and installer
uploads start only when the owner dispatches their workflow. Stable publishing needs a second
explicit dispatch with `approve_stable=true` after its verified draft exists. The two Promote to
Alpha workflows use `alpha`. The tag fallback selects `alpha` for Alpha and no environment for
Pre-alpha. Beta and Stable use their respective environments in `publish-promotion.yml`.
The Windows installer job uses `stable`, including artifact-only runs, because its optional release
upload shares the build job. The macOS installer workflow only uploads Actions artifacts.

These rules protect the workflows that reference the environments. Manual Release uploads and
workflow edits remain outside this gate. An agent using the owner's credentials is not a separate
GitHub identity. Keep approval in the owner's hands.
