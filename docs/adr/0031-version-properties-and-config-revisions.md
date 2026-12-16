# ADR 0031 — version.properties and config revisions

- Status: Accepted
- Date: 2026-12-11
- Deciders: iOS engineering / DevOps
- Context tags: ci-cd, release, versioning, testflight, app-store, fastlane
- Related: amends [ADR-0011](0011-release-pipeline.md) §3a, [ADR-0020](0020-build-time-app-identity-configuration.md)
  §1 and [ADR-0021](0021-compile-once-configure-at-promotion.md) (build numbers, re-runs); mirrors the Android
  repository's ADR 0032 (config revisions)

## Context

1. **The version was hard to find and to change.** ADR-0020 said `MARKETING_VERSION` and
   `CURRENT_PROJECT_VERSION` would move to `Config/Base.xcconfig`, but they stayed as literals on the app target in
   `project.pbxproj`. The release scripts found them with an `awk` search of that file, and a version bump was a
   two-line edit inside a large, merge-conflict-prone file.
2. **A configuration-only change could not be released.** Stage configuration (`CR_APP_CFG_*` Environment variables)
   is written into the compiled archive at packaging time (ADR-0021), so it should not need a source change. But
   every run on a tag uploaded the same build numbers (`N` internal, `N.1` external), App Store Connect rejects a
   build number already used for that version, and `upload_internal` failed with "Bump the version and release
   again". New configuration therefore needed a source change, a new tag and a new compile.
3. **Re-runs were fragile.** *Re-run all jobs* recompiled the app; re-uploading the packaged archive of a re-run
   job failed because artifact names are immutable within a run (`actions/upload-artifact` v4+); and a stage whose
   build was already in TestFlight could fail the run. `v2.0.0-BUILD_14` needed five release runs and
   `v2.0.0-BUILD_21` three.

Apple's rules that shape the decision:

- `CFBundleVersion` is one to three period-separated integers; missing parts are zero (`40.1` is `40.1.0`).
- For iOS apps App Store Connect needs each **version + build number** pair to be unique; build numbers need not
  rise across versions
  ([Setting the next build number for Xcode Cloud builds](https://developer.apple.com/documentation/xcode/setting-the-next-build-number-for-xcode-cloud-builds)).
- A version that has been submitted for review or released cannot take a different build without first being
  removed from review, and a released version cannot take any new build.

## Decision

### 1. `version.properties` is the only place the version lives

```
MARKETING_VERSION = 2.0.0
CURRENT_PROJECT_VERSION = 40
```

- A root file in **xcconfig syntax** (`KEY = VALUE`, `//` comments) using Xcode's own setting names.
  `Config/Base.xcconfig` does `#include "../version.properties"`, so Xcode builds (local and CI), the CI scripts
  (`.github/workflows/scripts/lib/project-version.sh`) and Fastlane (`CrRelease::Version`) all read the same values.
- The app target sets neither key (target-level settings would override the xcconfig). Do not edit *Version* or
  *Build* in Xcode's General tab: that writes them back into `project.pbxproj`.
- Guards: `fastlane/test/project_config_test.rb` fails if the target sets either key; *iOS CI* runs
  `verify-app-version.sh`, which checks the values Xcode resolves for Debug and Release; and the `compile` lane
  fails unless the archive's `CFBundleShortVersionString` / `CFBundleVersion` equal the file.
- Tag format, the PR bump rule and CI tagging are unchanged (`v<MARKETING_VERSION>-BUILD_<CURRENT_PROJECT_VERSION>`).
  The bump check reads only `version.properties`: a target with no such file has nothing to compare against, so
  the check passes. (The one-off `project.pbxproj` fallback used by the PR that introduced the file was removed.)

### 2. TestFlight build numbers say what they are

| Upload | Build number | Example (N = 40) |
|---|---|---|
| Internal TestFlight | `N.R.0` | `40.0.0`, then `40.1.0`, `40.2.0` |
| External TestFlight and App Store | `N.R.1` | `40.0.1`, then `40.1.1`, `40.2.1` |

Read left to right: **build N from the tag . config revision R . 0 internal / 1 external**. Nothing is calculated;
`40.2.1` is build 40, config revision 2, external. The compiled archive keeps `CFBundleVersion = N`; packaging sets
the stage's number (ADR-0021). R is also shown in the run name, the job summaries and TestFlight's *What to Test*
text ("Version 2.0.0 (40.2.1), config revision 2").

### 3. A configuration-only release is a new run on the same tag

- **R is automatic.** `resolve-config-revision.sh` in the `validate` job counts earlier `ios-release.yml` runs on the
  same tag and commit with a lower run id (GitHub Actions API, `actions: read`). The first run is R = 0; each later
  run adds one. App Store Connect is never queried to choose a number.
- **Stable within a run.** Only older runs count, so every attempt of a run resolves the same R and passes it to
  every stage as a job output.
- **Override for recovery only.** The optional `config_revision` input (0–99) replaces the automatic value with a
  run warning — for example to finish an earlier run's release in a new run after its approval expired.
- **Limits.** A run that fails before uploading still uses its R; the gaps are harmless. The 101st run on a tag
  fails: raise `CURRENT_PROJECT_VERSION` instead.

### 4. Re-runs repeat, they do not rebuild (aligned with Android)

- *Re-run all jobs*: `compile` downloads this run's archive from the earlier attempt instead of compiling, so every
  stage still ships the same binary. *Re-run failed jobs* keeps earlier job outputs as before.
- Packaged-archive artifacts are uploaded with `overwrite: true`, so a re-run job can replace its own artifact.
- A stage whose build number (in any spelling App Store Connect treats as equal) is already in TestFlight uploads
  nothing. It finishes distribution where it has external groups, raises a run warning and shows
  **⚠️ SKIPPED** in its summary with a note that this run's configuration was **not** applied. Re-runs fetch
  current variables, but because the build already exists a re-run can never ship new configuration — start a new
  run for that.

### 5. A submitted or published marketing version cannot be updated

Before any Prod-app stage (`ext-test`, `pre-prod`, `production`) uploads or submits, Fastlane reads the App Store
version for `MARKETING_VERSION`. If it is in any state other than `PREPARE_FOR_SUBMISSION`, `DEVELOPER_REJECTED`,
`REJECTED`, `METADATA_REJECTED` or `INVALID_BINARY` — waiting for or in review, pending release, processing or
live — the run stops: *"a build that has already been submitted or published cannot be updated with the same
marketing version: raise MARKETING_VERSION"*. The one exception is a re-run whose own `N.R.1` is the submitted
build: `production` is then skipped with a warning. A configuration change for a submitted or live version is
therefore always a source change with a new `MARKETING_VERSION`.

## Consequences

- Version bumps are a one-file, two-line change that is easy to review; `project.pbxproj` no longer changes per
  release.
- Configuration can be re-released from the same tag without a source change, and each upload says which revision
  it carries.
- **Change of build-number shape.** Builds from this ADR read `40.0.0` / `40.0.1` instead of `40` / `40.1`. Tags
  released before it can still be re-released, but their R = 1 internal build `N.1.0` equals the old external `N.1`;
  that stage is skipped with the warning above while its external stage uploads `N.1.1`. Prefer a new tag.
- Every revision is a real new TestFlight build that testers install; rolling configuration back is another
  revision carrying the old values.
- All Actions in this repository's workflows are pinned to full commit SHAs (ADR-0008 follow-up); the
  `mmo-cr-devops-common` reusable workflows are pinned too, so their updates must be adopted by changing the SHA.
- Still open: there is no `.github/dependabot.yml`, so pinned SHAs are not bumped automatically.

## Alternatives considered

- **Android's arithmetic code** (`channel × 1 000 000 + N × 100 + R`): needed on Android because `versionCode` is
  one integer. iOS build numbers have three parts, so the revision can be shown directly.
- **`N.R` internal / `N.R.1` external**: R = 1 internal (`N.1`) would collide with the external build of R = 0.
- **A generated `Version.xcconfig` from a Java-style properties file**: an extra generation step for local builds.
  Using xcconfig syntax lets Xcode include the file directly.
- **Re-running a job to pick up new configuration**: re-runs keep the same build numbers, which App Store Connect
  rejects; documented GitHub behaviour for re-run variables has also been reported unreliable
  ([cli/cli#13522](https://github.com/cli/cli/issues/13522)).
