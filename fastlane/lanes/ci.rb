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
      prelaunch_simulator: true,
      output_directory: "fastlane/test_output",
      derived_data_path: "DerivedData",
      # Bounds every individual test's run time so a single hung test (e.g. MKMapView start-up on a
      # headless CI simulator) fails with its name in the log instead of exhausting the whole job's
      # timeout and getting reported as "The operation was canceled."
      #
      # `-parallel-testing-enabled NO` stops xcodebuild cloning the Simulator. The shared scheme marks
      # test targets `parallelizable`, so even at worker-count 1 Xcode still created "Clone 1 of
      # iPhone 17" — that clone set-up took ~8 min per attempt on GitHub's 3-core/7 GB `xcode-27`
      # runner and was where the wedged-Simulator stalls happened (run 50323468117, 2026-12-18:
      # ~3 min of actual testing inside a 30 min step). Running directly on the pre-booted base
      # Simulator (`prelaunch_simulator`) avoids both. Worker-count 2 was tried earlier the same day
      # and caused starved clones and runner-wide hangs, so do not re-enable parallelism unless CI
      # moves to a larger-spec runner. Local/Xcode runs are unaffected since the scheme is untouched;
      # the watchdog in ios-ci.yml stays as defence-in-depth for any other xcodebuild stall.
      #
      # `-retry-tests-on-failure` re-runs only the tests that failed, in a fresh process
      # (`-test-repetition-relaunch-enabled YES`), so a one-off flaky test doesn't fail the whole job;
      # a genuinely broken test still fails every retry and keeps failing the build.
      xcargs: "-test-timeouts-enabled YES -default-test-execution-time-allowance 90 -maximum-test-execution-time-allowance 180 -parallel-testing-enabled NO -retry-tests-on-failure -test-iterations 3 -test-repetition-relaunch-enabled YES"
    )
  end
end
