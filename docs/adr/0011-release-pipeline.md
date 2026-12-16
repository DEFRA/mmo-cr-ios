# ADR 0011 — Release (CD) pipeline: Fastlane on GitHub Actions, DEV increment

- Status: Accepted — amended by [ADR-0020](0020-build-time-app-identity-configuration.md) and
  [ADR-0021](0021-compile-once-configure-at-promotion.md) (see "Amendments" at the end)
- Date: 2026-08
- Deciders: iOS engineering / DevOps
- Context tags: ci-cd, github-actions, fastlane, testflight, code-signing, match, native-iOS

## Context

[ADR-0008](0008-ci-pipeline.md) delivered PR-validation CI and left the release pipeline (signing,
TestFlight/App Store, gated GitHub Environments, versioning) as a separate future change. The DevOps
delivery design freezes a single tag-triggered release workflow with six sequential, individually gated
jobs across six GitHub Environments (`dev` … `prod-appstore`), building three per-environment
apps (`mmo.catchrecordingdev.ios` / `mmo.catchrecordingtest.ios` / `mmo.catchrecording.ios`) from one
tagged commit.

The full topology depends on artefacts that do not yet exist: the test/prod bundle IDs, the per-environment
`.xcconfig`/schemes, the Test/Prod App Store Connect app records, signing assets and the gated
Environments/secrets. This ADR therefore covers **two things now**: (1) moving CI build+test back onto
Fastlane, and (2) the **DEV-only** first increment of the release pipeline. Test/Prod build,
external-TestFlight promotion and App Store submission are explicitly deferred.

## Decision

### 1. CI build and test run through Fastlane

[.github/workflows/ios-ci.yml](../../.github/workflows/ios-ci.yml) no longer calls `xcodebuild` directly.
It sets up Ruby/Bundler (`ruby/setup-ruby`, `bundler-cache: true`) and runs `bundle exec fastlane build`
then `bundle exec fastlane test`. The Fastfile gains a self-contained `build` lane
(`run_tests(build_for_testing: true)`, UI tests skipped) as the compile gate, alongside the existing
`test` lane (unit tests + coverage + result bundle). The SonarCloud step locates the produced
`fastlane/test_output/*.xcresult` and converts coverage as before. This keeps one automation model shared
with the release pipeline.

### 2. Release workflow — DEV increment

New [.github/workflows/ios-release.yml](../../.github/workflows/ios-release.yml):

- Triggers on `v*` tags (plus `workflow_dispatch` with optional `marketing_version` and `project_version` override inputs).
- **Non-cancelling** concurrency so an in-flight release is never auto-cancelled.
- Least-privilege `permissions: contents: read`.
- A single `dev-build-internal` job on the ungated `dev` GitHub Environment, which scopes the Dev
  App Store Connect and signing secrets to this job only.
- Marketing version and build number are sourced directly from the Xcode project's `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in code (single source of truth, see decision 3a); manual `workflow_dispatch` runs allow runtime overrides when provided.

### 3. Fastlane `release_dev` lane

`release_dev` calls a parametrised private `build_and_upload` lane (so future test/prod lanes reuse it):

- App Store Connect **API-key** auth from `ASC_KEY_ID` / `ASC_ISSUER_ID` / `ASC_KEY_CONTENT` (base64).
- **Signing:** Fastlane Match in read-only mode, synced from the private signing repo (see decision 4).
- `build_app` (app-store export) without automatic build number incrementing (`GITHUB_RUN_NUMBER` is not used). The `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` baked into `project.pbxproj` are used directly unless overridden at runtime via `workflow_dispatch` inputs.
- `upload_to_testflight(distribute_external: false)` → the Dev app's internal TestFlight group.
- `distribute_dev_external` lane → waits for App Store Connect build processing and assigns the uploaded build to the "External Testers V2" external group (`distribute_only: true`).

### 3a. Versioning — project.pbxproj is the single source of truth in code & automated tag creation

The Xcode project's `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` (`record-catch.xcodeproj/project.pbxproj`, app target
`mmo.catchrecordingdev.ios`) are the **single source of truth** for versioning in code.
When a PR is merged into `main`, the CI workflow automatically creates and pushes a release tag in the format
`v<marketing_version>-BUILD_<current_project_version>` (e.g. `v2.0.0-BUILD_9`), checking first that the tag does not already exist (and failing if it does, requiring a build number increment).
A "Validate tag matches project MARKETING_VERSION" step in `ios-release.yml` parses the tag and validates both marketing version and build number against the project settings; for `workflow_dispatch` manual runs, users can optionally
supply `marketing_version` and `project_version` overrides directly at runtime. If omitted, builds default
to the exact versions configured in `project.pbxproj`. This is a deliberate deviation from the
ci-cd standard's "derive marketing version from tag / build number from GITHUB_RUN_NUMBER" preference (see
[ci-cd instructions](../../.github/instructions/ci-cd.instructions.md)), chosen so developers manage versioning directly in code without automated increment collisions.

### 4. Signing — Fastlane Match (git storage, SSH deploy key, read-only in CI)

Fastlane Match is the signing approach for the pipeline. Signing assets are encrypted with OpenSSL under
a `MATCH_PASSWORD` passphrase and stored in the **private** repo
[DEFRA/mmo-cr-ios-signing-assets](https://github.com/DEFRA/mmo-cr-ios-signing-assets), configured in
[fastlane/Matchfile](../../fastlane/Matchfile) (`storage_mode: git`, `type: appstore`, branch `main`).

- **Repo authentication is an SSH deploy key** dedicated to the signing repo and granted **read-only**
  access. The release workflow writes the key from the `MATCH_DEPLOY_KEY` secret to a `RUNNER_TEMP` file
  (`chmod 600`), pins GitHub's published `ssh-ed25519` host key into `known_hosts` rather than trusting
  `ssh-keyscan`, and exports `MATCH_GIT_PRIVATE_KEY` for `match`. A separate deploy key is required
  because GitHub will not accept the same key on two repositories; `actions/checkout` uses the
  `GITHUB_TOKEN`, so there is no conflict.
- **CI never mints credentials.** `setup_ci` creates an isolated temporary keychain (`fastlane_tmp_keychain`)
  and `match(readonly: true)` only fetches existing assets. All three apps share the team's single Apple
  Distribution certificate; each app has its own App Store profile. Adding an app's profile
  (`bundle exec fastlane match appstore --app_identifier <bundle-id>`) is a deliberate, local act by a signing
  administrator holding Apple Developer App Manager rights and write access to the signing repo; Match never
  creates a certificate. A `certificates` lane exists so developers can sync read-only.
- The certificate's private key is stored as an **unencrypted PEM RSA key** (the format Fastlane itself
  writes, under a `.p12` file name). `match` installs it with an empty password, and macOS rejects
  OpenSSL-made PKCS#12 files that have an empty password. The release lane fails fast if a certificate
  installs without its private key.
- The provisioning profile name is taken from Match's
  `SharedValues::MATCH_PROVISIONING_PROFILE_MAPPING` (falling back to sigh's env var) and passed to
  `build_app` as `PROVISIONING_PROFILE_SPECIFIER` plus the `export_options` mapping, so no profile name is
  hard-coded or held as a secret.
- The deploy key and the temporary keychain are destroyed in an `if: always()` cleanup step.

The earlier manual `.p12` + provisioning-profile approach (design §8.3) was a **proof of concept only** and
has been removed, together with its `BUILD_CERTIFICATE_BASE64`, `P12_PASSWORD`,
`BUILD_PROVISION_PROFILE_BASE64`, `KEYCHAIN_PASSWORD` and `PROVISIONING_PROFILE_NAME` secrets. Only the
release job receives signing secrets; PR CI never does.

Every administrator procedure is documented step by step, with the reason for each step, in the
Fastlane Match signing runbook (`iOS/fastlane-match-signing.md` in the `mmo-cr-devops` repository). It covers importing the existing
certificate and key into an empty store, adding the Test and Prod profiles, and replacing a stored key.

## Consequences

- The Dev release path exists as reviewable, version-controlled pipeline-as-code and extends ADR-0008’s
  single automation model.
- **Prerequisites before this workflow can run green** (provisioning, not code): the `dev` Environment
  with the App Store Connect API-key secrets `ASC_KEY_ID` / `ASC_ISSUER_ID` / `ASC_KEY_CONTENT`, plus
  `APPLE_TEAM_ID`, `ASC_EXTERNAL_TESTING_GROUPS`, `MATCH_PASSWORD` and `MATCH_DEPLOY_KEY`; the signing
  repo bootstrapped once by a signing administrator; and the Dev App Store Connect app record with an
  internal TestFlight group.
- **Custody risk accepted:** losing `MATCH_PASSWORD` makes the store undecryptable and forces a
  `match nuke` + regenerate, so it is held in the team credential store.
- **Follow-ups (out of scope here):** the three `.xcconfig`/schemes and test/prod identities (iOS
  Developer app-code work); embedding `GitCommitSHA` as read-only `Info.plist` metadata (needs an
  `Info.plist` key wired in the project); the remaining `test`/`prod` build, external-promotion and App
  Store jobs with their gated Environments (Approvals A–E); and — as flagged in ADR-0008 — pinning
  Actions to full commit SHAs before this is relied on for real release engineering.
- Xcode Cloud was considered and not adopted for release; GitHub Actions + Fastlane remains the sole
  orchestrator (design §3).

## Amendments

- **2026-12 — [ADR-0031](0031-version-properties-and-config-revisions.md):** the version now lives only in the root
  `version.properties` (included by `Config/Base.xcconfig`); the app target no longer sets it, and the tag scripts
  and Fastlane read that file. TestFlight builds are `N.R.0` / `N.R.1`, where R is the run's config revision, so a
  configuration-only release is a new run on the same tag.
- **2026-09 — [ADR-0020](0020-build-time-app-identity-configuration.md):** versions move from `project.pbxproj`
  to `Config/Base.xcconfig` (§3a's single source of truth is now that file); the tag scripts read it through
  Fastlane. The three identities, `.xcconfig`/schemes and the CI-injected backend URL follow-ups are defined there.
- **2026-09 — [ADR-0021](0021-compile-once-configure-at-promotion.md):** the six-job single-run topology is
  replaced by build jobs in `ios-release.yml` plus a manually dispatched, gated `ios-promote.yml` (GitHub's
  35-day run / 30-day approval limits). External promotion becomes *compile once, configure at promotion*
  (re-package with the external backend URL, build `N.1`, upload) instead of a metadata-only assignment.
  **Amended 2026-10:** `ios-promote.yml` is dropped; each app has its own `ios-release.yml` run holding its build and
  promotions, within the accepted 35-day / 30-day limits (ADR-0021, Amendments).
  **Amended again 2026-10:** one run from Dev to App Store with `dev`/`test`/`prod` stage inputs and a separate
  compile job; the `dev_external` proof of concept is retired (ADR-0021, Amendments).
  **Amended 2026-12:** job IDs and GitHub Environments aligned 1:1 with CDP and Android (`dev`, `test`,
  `perf-test`, `ext-test`, `pre-prod`, `production`, plus `release-build` for compile) — see ADR-0021, Amendments.
- **2026-09 — release tagging and trigger** (supersedes decision 2's triggers and 3a's overrides):
  - *iOS CI* publishes the tag on every merge to `main` **except Dependabot merges** (detected from the commit's
    PR), and on a manual run with `publish_release_tag: true` (default `false`); always after build and tests
    pass. Runs on `main` are never cancelled. **CI never starts a release.**
  - `ios-release.yml` has **one entry point, manual `workflow_dispatch` on a release tag**. The `v*` tag-push
    trigger and the `marketing_version` / `project_version` override inputs are removed: the version comes
    **only from the code**, and the run fails unless its tag matches that code.
  - Release tags are protected by a `v*` ruleset (no update/delete).
  - **PR version check:** every non-Dependabot PR must bump the version — *iOS CI* fails the PR if its tag already
    exists or its build is not higher than the target branch's. The tag job on `main` remains the final guard.
  - **POC exception:** tags may be published from non-`main` branches via manual *iOS CI*. After the POC,
    tagging and releasing are restricted to `main`.
  - **Amended 2026-12 — merge queue (parity with Android):** in the merge queue *iOS CI* detects Dependabot PRs
    from the queue branch name and re-runs the bump check against `merge_group.base_sha`, so two PRs bumped from
    the same `main` cannot share a build number. The bump check reads only `version.properties`. A final
    `main-idle` job waits up to 45 minutes for any other *iOS CI* run on `main` to finish, so a merge never
    rejects that run's tag push or cancels a pending `main` run. "Main idle check" is deliberately **not** a
    required status check (it is not part of the DEFRA standard required checks), so it is advisory: the queue
    can merge before it finishes, and a failure is a visible warning to re-run tagging rather than a merge
    block. The queue's status check timeout is 120 minutes, which covers `build-test` (up to 60 min on Xcode 27).

## Post-POC hardening (required before real Test/Prod releases)

Time-boxed POC deviations, each to be closed before this pipeline releases the Test or Prod app:

1. **Release only from `main`.** Guard the *iOS CI* `release-tag` job so manual runs tag only on
   `refs/heads/main`, and make `validate-release-tag.sh` confirm the tag's commit is on `main`
   (`git merge-base --is-ancestor <tag> origin/main`). Today a manual *iOS CI* run on a feature branch can tag
   unmerged code, and that tag can be released.
2. **Pin every third-party Action to a full commit SHA** (DEFRA supply-chain requirement) across `ios-ci.yml`,
   `ios-release.yml` and any new workflow, with Dependabot keeping the SHAs current. Actions are currently pinned
   to version tags — the POC deviation first recorded in ADR-0008.
