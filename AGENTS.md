# Deepwell

Mac app with an iPhone/iPad companion that captures articles, videos, podcasts and magazine issues, tags them by topic with an LLM, and builds weekly topic bundles. `spec.md` is the product spec; `docs/` has one file per feature area. We write in British English.

## Layout

- `Apps/`: the Mac app (`Deepwell`), the iOS app (`DeepwellMobile`), `Nudge`, and code they share (`Shared`).
- `Packages/DeepwellCore/`: almost all logic, as one Swift package with a module per area (`DeepwellTagging`, `DeepwellLibrary`, `DeepwellUI`, …). Put new logic and its tests here, not in the app targets.
- `Extensions/`: Safari and Share extensions for Mac and iOS. `SafariExtension` has its own npm tests.
- `project.yml`: XcodeGen spec. `Deepwell.xcodeproj` is generated and git-ignored: run `xcodegen generate` after pulling or adding files.

## Checks

`.github/workflows/ci.yml` is the source of truth; run the same steps before pushing:

```bash
(cd Packages/DeepwellCore && swift test)
(cd Extensions/SafariExtension && npm ci && npm test)
xcodegen generate
xcodebuild -project Deepwell.xcodeproj -scheme Deepwell -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build -quiet
xcodebuild -project Deepwell.xcodeproj -scheme DeepwellMobile -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build -quiet
```

## Untrusted content

Pages, transcripts and magazine text the app captures come from the web. Code that sends them to a model wraps them as quoted data, separate from the instructions, and keeps model output in a schema the app checks.

## Shipping

Releases go to TestFlight from main; agents do not upload builds or change signing. `docs/install.md` covers releases, `docs/ci.md` covers CI and the merge gate.

## Agent queue

Agent work arrives as issues in `tejas-kale/agent-queue` and lands through PRs on `agent/<agent>/issue-<n>` branches, following the agent-queue skill. The `merge-gate` workflow lands those PRs; see `docs/ci.md`.
