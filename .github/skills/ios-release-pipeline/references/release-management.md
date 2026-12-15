# Release management: development → production (iOS)

This reference describes the end-to-end release flow the pipeline implements for the MMO Catch Recording
iOS app. It is **iOS-only** and assumes **trunk-based development with tag-driven releases** — there are
**no release branches**. See [ci-cd.instructions.md](../../../instructions/ci-cd.instructions.md) for the
governing standards.

## Roles (small team)
- **Developer** — writes app code on short-lived feature branches, opens PRs into `main`.
- **Project QA** — sprint testing on the **Test** app's internal group (Test backend); release testing and
  performance testing on its external group (Perf-Test backend).
- **MMO QA** — external testing on the **Prod** app's internal group (Ext-Test backend).
- **Sanity testers** — pre-prod sanity check on the **Prod** app's external group (Prod backend).
- **DevOps** — owns the pipeline, approves the gated Environments, dispatches promotions, monitors production.

## The flow

```
1. Develop        feature/* branch  ──PR──▶  main
                    PR CI: SwiftLint · build · unit/UI tests + coverage · SonarCloud (PR)
                    Native gates: CodeQL · Dependabot · secret scanning + push protection
                    Branch protection: green CI + review required to merge

2. Integrate      merge to main (trunk, always releasable)
                    main CI: full tests + SonarCloud (main) + release tag vX.Y.Z-BUILD_N on every merge
                    except Dependabot's (a manual iOS CI run with publish_release_tag=true also tags)

3. Cut a release  start iOS Release manually on the tag (dev/test/prod inputs, all ticked by default) — its only entry point;
                  CI never starts a release
                    marketing version = X.Y.Z, build number = N (version.properties, validated vs tag)
                    GitCommitSHA      = read-only Info.plist metadata (traceability only)

4. Build          ios-release.yml compile job [env: release-build — no gate] — each selected app COMPILED ONCE,
                  encrypted .xcarchive kept as an artifact of the run, Mach-O UUID recorded; then build N.R.0 →
                  internal TestFlight, in order (an unticked app is skipped, a rejection stops the rest)
                    [env: dev      — no gate]    Dev app  → Dev backend, internal + external groups
                    [env: test     — APPROVAL A] Test app → Test backend       (sprint testing)
                    [env: ext-test — APPROVAL C] Prod app → Ext-Test backend   (external testing, after release-testing sign-off)

5. Promote        same ios-release.yml run — NO RECOMPILE: same archive, backend URL swapped,
                  build N.R.1, re-signed, proven (UUID match, codesign verify, internal host absent)
                    [env: perf-test — APPROVAL B] Test app N.R.1 → Perf-Test → external group
                    [env: pre-prod  — APPROVAL D] Prod app N.R.1 → Prod    → external group (sanity)
                    (TestFlight Beta App Review applies to each N.R.1)

6. Production     [env: production — APPROVAL E]  last job of the run
                    submit the SAME Prod N.R.1 upload → review → PHASED RELEASE (build once)

7. Monitor        App Store Connect metrics + crash reporting during the phased roll-out
                    pause the phased release if regressions appear

8. Hotfix         fix on main  →  new higher patch tag  vX.Y.(Z+1)
                    (no hotfix/release branch — the trunk is always releasable)
```

> **Compile once, configure at promotion** (ADR-0021). Internal and external builds of an app share the same
> compiled program; only `MMOCRAppConfig` and the build number differ. The App Store receives the exact `N.R.1`
> upload the sanity testers used. Promotion runs in the app's own `ios-release.yml` run; a GitHub run is cancelled
> after 35 days including approval waits, which is accepted.

## Why no release branches
For a single team shipping a single live version, a release branch adds merge/maintenance overhead without
benefit. A Git tag on `main` is an immutable, auditable release point; the gated Environments provide the
control that a release branch would otherwise gate. Release branches would only be justified to stabilise a
release while `main` moves on, or to support multiple live versions in parallel — neither applies here. Any
future need is an ADR + governance discussion, not an ad hoc branch.

## Versioning rules
- **Marketing version** (`CFBundleShortVersionString`) and **build number** `N` (`CFBundleVersion` of the
  compiled archive): from the root `version.properties` (included by `Config/Base.xcconfig`), validated against
  the tag; **not** queried from App Store Connect (ADR-0031).
- **TestFlight uploads** are `N.R.0` (internal) and `N.R.1` (external, and the App Store submission): build N,
  config revision R, then 0/1 — readable without decoding. R = earlier *iOS Release* runs on the tag.
- **Configuration-only release:** run *iOS Release* again on the same tag; it ships as the next R. Re-running a job
  never ships new configuration (existing builds are skipped with a warning).
- **Submitted or published marketing version:** cannot take another build — raise `MARKETING_VERSION`.
- Every upload must be **unique** for a given marketing version (`40.1` = `40.1.0`); never reused or hand-edited
  once released.
- **Commit SHA**: embedded as read-only `Info.plist` metadata (e.g. `GitCommitSHA`) for traceability only
  — it is never the build number.

## Approval & environments
**Six** Environments — **`dev`** (ungated), **`test`** (A), **`perf-test`** (B), **`ext-test`** (C),
**`pre-prod`** (D) and **`production`** (E) — each gated (except `dev`) by a **manual reviewer
approval** before its job runs (prevent self-approval where supported). Each scopes its release secrets to
the Environment and holds its stage config as `CR_APP_CFG_*` variables. Restrict deployments to
`main` and `v*` tags.

## Traceability
Every production build is traceable end to end: **tag → commit SHA → workflow run → marketing version →
build number (`N.R.0` / `N.R.1`) → Mach-O UUID → App Store Connect build → TestFlight groups & sign-off → App
Store version & release status**. Keep release notes tester-friendly for TestFlight ("what to test", "known
limitations").
