# CI on GitHub Actions

`.github/workflows/ci.yml` runs the tests. `.github/workflows/testflight.yml` ships main to TestFlight every night
(below). `scripts/ship.sh` on the Mac still works for a build in between.

| When | What |
|---|---|
| Push to `main`, every pull request, or by hand (Actions > CI > Run workflow). Changes that only touch `*.md`, `docs/` or `.scratch/` are skipped. | `npm test` in `Extensions/SafariExtension` (Ubuntu, Node 24). On the `xcode-27` runner: `swift test` in `Packages/DeepwellCore`, `xcodegen generate`, then unsigned builds (`CODE_SIGNING_ALLOWED=NO`) of the Mac app, DeepwellMobile and DeepwellUI (iOS Simulator). |

No secrets are needed: nothing is signed or uploaded, and `Config/Local.xcconfig` is optional (`#include?`).

Runner: `xcode-27` is GitHub's Xcode 27 image (macOS 27, Apple Silicon, generally available since 2026-10-15). The
code needs the iOS 26+ SDK. The `macos-26`/`macos-latest` images default to Xcode 26.x. The "Toolchain" step prints
the Xcode version in use.

## Cost

The repository is public, so GitHub-hosted runners, macOS included, cost nothing. A run is roughly 10–20 macOS minutes.

## Not verified yet

The workflow has not run on GitHub yet. The first run confirms the `xcode-27` label and the Xcode version.

## Nightly TestFlight

`.github/workflows/testflight.yml` runs at 02:17 UTC. If main has moved since the last successful run, it runs
`swift test`, then `scripts/release.sh --platform ios` and `--platform mac` with the same build number:
`1000 + the workflow's run number`, so it always sits above the numbers shipped from the Mac and never needs a commit.
Actions > TestFlight > Run workflow ships main at once, changed or not.

Signing: CI has no Apple ID, so `DW_SIGNING=manual` makes `release.sh` sign with a distribution identity from the
keychain and the App Store profiles committed in `Config/profiles/`, and use the API key only to upload. Profiles hold
no private key, so they can live in the repo; `Config/` is a protected path, so changing them needs you.

| Thing | Where | Renew |
|---|---|---|
| Apple Distribution and Mac Installer Distribution certificates, exported together as one `.p12` | secrets `DIST_P12` (base64 of the file) and `DIST_P12_PASSWORD` | yearly |
| Six App Store profiles: iOS for `com.tejaskale.deepwell`, `.MobileShare`, `.MobileSafari`; macOS for `com.tejaskale.deepwell`, `.SafariExtension`, `.ShareExtension` | `Config/profiles/*.mobileprovision`, `*.provisionprofile` | yearly, or when the certificate or a capability changes |
| App Store Connect API key, App Manager role, made only for CI | secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (the whole `.p8` file) | when revoked |

The secrets live in the `testflight` environment (Settings > Environments), whose deployment branches allow only
`main`. `release.sh` prints each profile's expiry date in the run log.

Only code on main runs with these secrets, and the merge gate never auto-merges `.github/`, `scripts/`, `Config/`,
`project.yml` or dependency changes, so an agent PR cannot change what the job holding them runs.

Builds from the Mac: `project.yml` still says the Mac's last number. After the first nightly build, set
`CURRENT_PROJECT_VERSION` above the latest CI number before running `scripts/ship.sh`, or App Store Connect rejects
the upload as a duplicate.

## Merge gate

`.github/workflows/merge-gate.yml` sets a commit status named `merge-gate` on every PR; the `protect-main` ruleset
requires it. Every PR event runs the empty `PR event` workflow (`pr-event.yml`); when it or CI finishes, merge-gate
starts through `workflow_run`, which always runs the copy of `.github/scripts/merge-gate.sh` on main, never code from
the PR, so a PR cannot loosen its own gate. (GitHub blocks `pull_request_target` on public repos by default since
2 December 2026, which is why the relay exists.)

| PR | `merge-gate` |
|---|---|
| Any branch other than `agent/<agent>/issue-<n>` | success within a minute: merge by hand, as before |
| From a fork | none (`workflow_run` gets no PR for forks): land it with the command below |
| `agent/…` without `review-addressed` | pending |
| `agent/…` with `review-addressed` | lands the PR (squash) when every check below holds; otherwise failure, `needs-human` and an @-mention |

Checks for an agent PR: the paired reviewer's `<!-- agent-queue:review … -->` comment exists; the writer's
`<!-- agent-queue:fixed … -->` reply came after it; a commit came after it unless the review's Blocking list is "None";
no file is under a protected path (`.github/`, agent instructions, `scripts/` (release and build-phase scripts), signing files, `project.yml`, `Config/`,
entitlements, Swift and npm dependency manifests); and CI passed on the head commit, or the PR is docs only.

To land a PR the gate stopped, after reading it: `gh workflow run merge-gate -R tejas-kale/deepwell -f pr=<n>`.
