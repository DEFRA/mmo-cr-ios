platform :ios do
  desc "Compile the app and test bundle without running tests — the CI compile gate."
  lane :build do
    run_tests(
      project: CrRelease::PROJECT,
      scheme: CrRelease::SCHEME,
      devices: [CrRelease::SIMULATOR],
      build_for_testing: true,
      skip_testing: ["record-catchUITests"],
      code_coverage: true,
      derived_data_path: "DerivedData"
    )
  end

  desc "Run the unit tests with code coverage against the build produced by `build` (used by CI). UI tests are excluded for now."
  lane :test do
    run_tests(
      project: CrRelease::PROJECT,
      scheme: CrRelease::SCHEME,
      devices: [CrRelease::SIMULATOR],
      test_without_building: true,
      skip_testing: ["record-catchUITests"],
      code_coverage: true,
      result_bundle: true,
      output_directory: "fastlane/test_output",
      derived_data_path: "DerivedData",
      # Bounds every individual test's run time so a single hung test (e.g. MKMapView start-up on a
      # headless CI simulator) fails with its name in the log instead of exhausting the whole job's
      # timeout and getting reported as "The operation was canceled."
      #
      # -parallel-testing-worker-count caps how many Simulator clones xcodebuild runs concurrently.
      # The shared scheme marks test targets `parallelizable`, and by default Xcode sizes the worker
      # pool to the host's core count. That's fine on an 8-core dev Mac, but GitHub's `macos-26`
      # runner has only 3 cores and 7 GB RAM (see actions/runner-images spec) — running several full
      # Simulator clones (SpringBoard, WindowServer, the test host) concurrently on that little
      # headroom starves whichever clone draws the short straw, and *whatever test happens to be
      # running on it at that moment* fails with an unrelated-looking "TEST EXECUTE FAILED". That's
      # the actual cause of the sporadic single-test CI failures we've seen (a map-rendering test,
      # then an unrelated keychain test) that never reproduce locally. Capping the worker count to 2
      # keeps CI reliable without going fully serial; local/Xcode runs are unaffected since the
      # scheme itself is untouched.
      #
      # Even at worker-count 2 the starved-clone failure above is still possible under enough
      # contention — it's an infra-timing artefact, not a defect in whichever test happens to be
      # running at the time. Occasionally the contention is bad enough that the post-timeout relaunch
      # (`-test-repetition-relaunch-enabled YES`) itself stalls waiting on a Simulator boot/shutdown XPC
      # call that never completes (seen 2026-12-18: ReferenceDataEndpointTests hit the 60s
      # `-default-test-execution-time-allowance` and xcodebuild then produced no further output). That
      # outer hang — not the worker count — is handled one level up, by the retry-with-watchdog loop
      # around this lane's invocation in ios-ci.yml's "Run unit tests with coverage" step, which kills
      # and retries a wedged `fastlane test` process rather than waiting on it indefinitely. Keep
      # worker-count at 2 here for throughput; don't drop it to 1 to "fix" hangs — that trades a rare,
      # now-handled infra hang for making every single run slower.
      #
      # `-retry-tests-on-failure` re-runs only the tests that failed, in a fresh process
      # (`-test-repetition-relaunch-enabled YES`), so a one-off starved run doesn't fail the whole job;
      # a genuinely broken test still fails every retry and keeps failing the build.
      xcargs: "-test-timeouts-enabled YES -default-test-execution-time-allowance 60 -maximum-test-execution-time-allowance 120 -parallel-testing-worker-count 2 -retry-tests-on-failure -test-iterations 3 -test-repetition-relaunch-enabled YES"
    )
  end
end
