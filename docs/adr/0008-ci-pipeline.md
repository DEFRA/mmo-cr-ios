# ADR 0008 — Continuous integration (PR validation) pipeline

- Status: Accepted
- Date: 2026-08
- Deciders: iOS engineering / DevOps
- Context tags: ci-cd, github-actions, fastlane, sonarcloud, swiftlint, native-iOS

## Context

The repository had no automated CI. Per the
[CI/CD standards](../../.github/instructions/ci-cd.instructions.md) and the working framework in
[copilot-instructions.md](../../.github/copilot-instructions.md), the app needs a pull-request
validation pipeline that lints, builds, tests with coverage, and feeds the SonarCloud quality gate —
running in the open in the DEFRA org, on GitHub-hosted macOS runners, with Fastlane as the Apple
toolkit.

This ADR covers **only the CI (PR validation) pipeline**. The release pipeline (signing, TestFlight /
App Store, gated GitHub Environments, versioning) and the GitHub-native security setup (CodeQL,
Dependabot) are separate future changes with their own ADRs, as is the gating configuration-strategy /
bundle-ID reconciliation.

## Decision

### 1. GitHub Actions workflow `.github/workflows/ios-ci.yml`

- Triggers on `pull_request` to `main` and `push` to `main`.
- `runs-on: xcode-27` (see §6); least-privilege `permissions: contents: read`; a `concurrency` group cancels
  superseded PR runs (never other refs).
- Steps: **checkout** (full history for Sonar) → **verify iOS SDK** (fail below the App Store minimum) →
  **Ruby/Bundler** → **SPM cache** → **SwiftLint** → **Build** (plain `xcodebuild build`, catches
  compile errors independently of the test run) → **`bundle exec fastlane test`** (unit tests +
  coverage) → **convert coverage** → **SonarQube Cloud scan**.
- **POC deviation — remaining Actions pinned to version tags, not full commit SHAs.** The DEFRA CI/CD
  standard requires every third-party Action pinned to a full commit SHA (a supply-chain control: tags
  are mutable and can be repointed, e.g. the March 2025 `tj-actions/changed-files` compromise). For this
  proof-of-concept the workflow instead pins semantic version tags (e.g. `actions/checkout@v5.1.0`) for
  readability while the pipeline is being stood up. **This must be reverted to full-SHA pinning (with a
  version comment, updated by Dependabot) before this workflow is relied on for real branch-protection
  gating or release engineering**, or else raised as a formal governance exception with the Delivery
  Architecture team (`delivery.architecture@defra.gov.uk`).

### 2. Tests run through a minimal Fastlane `test` lane

`Gemfile` (Bundler) pins Fastlane; the `test` lane runs `run_tests` for the `record-catch` scheme with
code coverage and a result bundle. This keeps one automation model that the later release pipeline
reuses. `Appfile` carries only the bundle identifier; no App Store Connect credentials live in the repo.
`ruby/setup-ruby` (with `bundler-cache: true`) generates the lockfile on the runner when one is not
committed; a `Gemfile.lock` should be generated locally (`bundle install`) and committed to fully pin
the Fastlane dependency tree.

### 3. Unit tests now; UI tests deferred

Only the `record-catchTests` target runs in PR CI (`skip_testing: [record-catchUITests]`). XCUITests are
slower and flakier and will be added to CI in a follow-up once stabilised.

### 4. SwiftLint as the lint gate, conservative to start

A starter `.swiftlint.yml` is adopted. Rules are intentionally lenient at first so the gate is useful
without blocking on a backlog of pre-existing nits; strictness is ratcheted up over time. SwiftLint is
used from the runner (installed via Homebrew if not preinstalled).

### 5. SonarCloud (SonarQube Cloud) — wired now, inert until provisioned

`sonar-project.properties` holds the org/project keys and points coverage at `sonar-coverage.xml`
(generated from the Xcode `.xcresult` by `scripts/xccov_to_sonarqube.rb`). The scan uses
`SonarSource/sonarqube-scan-action` and `sonar.qualitygate.wait=true` to fail CI on a failing gate.
Because the DEFRA SonarCloud project and `SONAR_TOKEN` are **not yet created**, the scan step is guarded
with `if: env.SONAR_TOKEN != ''` and is skipped (not failed) until the secret exists — so PRs stay green.

The converter makes a single `xcrun xccov view --json` export per `.xcresult` and parses it in-process
(`fastlane/test/xccov_to_sonarqube_test.rb` unit-tests the pure XML transform). The original shell-script
converter (`scripts/xccov-to-sonarqube-generic.sh`, removed) instead shelled out to `xcrun xccov view
--file <name>` once per source file — several hundred separate process launches, slow enough on
GitHub-hosted runners to make the `build-test` job exceed its timeout and get cancelled.

### 6. Xcode selection — by runner image label, guarded by an SDK check

The workflows use the Xcode that the pinned runner image selects by default. They do **not** run
`xcode-select` or a third-party action such as `maxim-lobanov/setup-xcode`. (An earlier inline
`xcode-select` script that globbed `/Applications/Xcode_26*.app` was removed in #42 because the image
default was already correct.) The runner label is therefore the Xcode pin. It is a **deliberate,
explicit pin**, never the floating `macos-latest` alias, so upgrades are a reviewed, visible change.

**Amendment (2026-12-16): re-pinned from `macos-26` (Xcode 26.6, iOS 26.5 SDK) to `xcode-27`.**
Starting April 2027, App Store Connect only accepts iOS apps built with the **iOS 27 SDK (Xcode 27) or
later**. GitHub does not add Xcode 27 to `macos-26`: each macOS image supports only one Xcode major.
Xcode 27 ships as the dedicated `xcode-27` image, generally available since 2026-11-23
([actions/runner-images#15397](https://github.com/actions/runner-images/issues/15397)). Its macOS 27
image has Xcode 27.0, 27.1 (default) and 27.2
([image readme](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)).
Every macOS job in `ios-ci.yml` and `ios-release.yml` uses it, including the release compile job and the
stage jobs that re-sign and re-package the archive, so one toolchain builds and packages each binary.

- **SDK guard.** `.github/workflows/scripts/verify-ios-sdk.sh` runs in CI and in the release compile job.
  It fails the build when `xcrun --sdk iphoneos --show-sdk-version` is below 27, so an image or label
  regression cannot silently produce a build App Store Connect would reject.
- **Simulator** stays `iPhone 17`, which the Xcode 27 image ships. `verify-simulator.sh` still downloads
  the runtime on demand.
- **Fastlane** is already on the latest release (2.243.0), which has the Xcode 27 upload fixes. The IPA
  `upload_to_testflight` calls now pass `app_platform: "ios"` explicitly, to work around
  [fastlane/fastlane#30850](https://github.com/fastlane/fastlane/issues/30850): on Xcode 27, platform
  detection can hand `altool` an empty `-t`.
- `ruby/setup-ruby` needs no change. Its macOS Ruby builds run on any arm64 macOS from version 13 up.
- This is a **CI/tooling-only** change. `IPHONEOS_DEPLOYMENT_TARGET` is unchanged, so the app's minimum
  supported iOS version for end users is unaffected. Developers should move their local Xcode to 27 to
  match.

## Consequences

- PRs get fast, reproducible lint/build/test feedback with coverage.
- **Manual follow-up to activate SonarCloud:** create the project in the DEFRA org, disable *Automatic
  Analysis*, add the `SONAR_TOKEN` secret, then make the SonarCloud check required on `main`.
- **Follow-up required: re-pin Actions to full commit SHAs.** The version-tag pinning above is a
  known, deliberate, time-boxed POC deviation from the DEFRA supply-chain standard, not a
  permanent decision — track it to closure before this pipeline gates real merges/releases.
- The image-default Xcode trades exact-patch reproducibility for resilience to image refreshes; the SDK guard
  enforces the App Store floor regardless.
- SwiftLint's first run may surface violations to fix or explicitly silence.
- The runner/Xcode/simulator pins will need periodic, deliberate bumps as GitHub deprecates older GA
  images and as Apple raises the App Store SDK minimum (bump the runner label and `MIN_IOS_SDK_MAJOR`
  together) — a visible maintenance task, not a silent one.
- Out of scope here and tracked separately: release pipeline + signing, gated Environments/approvals,
  versioning model, CodeQL + Dependabot, and the configuration-strategy / bundle-ID ADRs.
