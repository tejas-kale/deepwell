# CI on GitHub Actions

`.github/workflows/ci.yml` runs the tests. Publishing is not done by CI: releases go out from the Mac with
`scripts/release.sh` (docs/install.md).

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

## Merge gate

`.github/workflows/merge-gate.yml` sets a commit status named `merge-gate` on every PR; the `protect-main` ruleset
requires it. The workflow runs the copy of `.github/scripts/merge-gate.sh` on main (`pull_request_target`), never code
from the PR, so a PR cannot loosen its own gate.

| PR | `merge-gate` |
|---|---|
| Any branch other than `agent/<agent>/issue-<n>`, or from a fork | success at once: merge by hand, as before |
| `agent/…` without `review-addressed` | pending |
| `agent/…` with `review-addressed` | lands the PR (squash) when every check below holds; otherwise failure, `needs-human` and an @-mention |

Checks for an agent PR: the paired reviewer's `<!-- agent-queue:review … -->` comment exists; the writer's
`<!-- agent-queue:fixed … -->` reply came after it; a commit came after it unless the review's Blocking list is "None";
no file is under a protected path (`.github/`, agent instructions, release and signing files, `project.yml`, `Config/`,
entitlements, Swift and npm dependency manifests); and CI passed on the head commit, or the PR is docs only.

To land a PR the gate stopped, after reading it: `gh workflow run merge-gate -R tejas-kale/deepwell -f pr=<n>`.
