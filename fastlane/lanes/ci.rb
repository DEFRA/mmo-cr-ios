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
      # pool to the host's core count. GitHub's `xcode-27` runner has only 3 cores and 7 GB RAM (see
      # actions/runner-images spec) — running several full Simulator clones (SpringBoard, WindowServer,
      # the test host) concurrently on that little headroom is unreliable: worker-count 2 was tried as
      # a middle ground (2026-12-18), but produced two separate real incidents the same day — a
      # starved clone blowing a per-test timeout and then its own recovery stalling with no further
      # xcodebuild output, and later a second clone failing outright ("unable to connect to
      # com.apple.instruments.deviceservice.lockdown — timed out after 120 seconds") while the whole
      # runner VM became sluggish enough that even GitHub's own cancellation signal took several
      # minutes to land. A retry-with-watchdog wrapper around this lane's invocation (see
      # ios-ci.yml's "Run unit tests with coverage" step) was built to recover from exactly this, but
      # a hang that degrades the whole runner VM is costly and slow to diagnose/verify while it's
      # running. Worker-count is therefore fully serial (1) — slower per run, but it removes this
      # entire class of problem outright instead of continuing to chase it. The watchdog step stays
      # in place as defence-in-depth for any other kind of xcodebuild stall; local/Xcode runs are
      # unaffected since the scheme itself is untouched. Revisit if CI moves to a larger-spec runner.
      #
      # `-retry-tests-on-failure` re-runs only the tests that failed, in a fresh process
      # (`-test-repetition-relaunch-enabled YES`), so a one-off flaky test doesn't fail the whole job;
      # a genuinely broken test still fails every retry and keeps failing the build.
      xcargs: "-test-timeouts-enabled YES -default-test-execution-time-allowance 90 -maximum-test-execution-time-allowance 180 -parallel-testing-worker-count 1 -retry-tests-on-failure -test-iterations 3 -test-repetition-relaunch-enabled YES"
    )
  end
end
