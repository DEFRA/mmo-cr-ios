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
      xcargs: "-test-timeouts-enabled YES -default-test-execution-time-allowance 60 -maximum-test-execution-time-allowance 120"
    )
  end
end
