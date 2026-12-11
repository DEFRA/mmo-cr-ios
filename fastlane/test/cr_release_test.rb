require "minitest/autorun"
require "stringio"
require "tmpdir"
require_relative "../lib/cr_release"

# Pure release logic; runs without macOS tools.
class CrReleaseTest < Minitest::Test
  UserError = FastlaneCore::Interface::FastlaneError

  def test_known_app_resolves_from_string_or_symbol
    assert_equal "mmo.catchrecordingdev.ios", CrRelease.app!("dev")[:app_identifier]
    assert_equal "mmo.catchrecordingtest.ios", CrRelease.app!("test")[:app_identifier]
    assert_equal "mmo.catchrecording.ios", CrRelease.app!("prod")[:app_identifier]
    assert_equal CrRelease.app!(:dev), CrRelease.app!("dev")
  end

  def test_only_dev_sends_its_internal_build_to_external_groups
    assert CrRelease.app!(:dev)[:external_on_upload]
    refute CrRelease.app!(:test)[:external_on_upload]
    refute CrRelease.app!(:prod)[:external_on_upload]
  end

  def test_only_prod_goes_to_the_app_store
    assert_equal [:prod], CrRelease::APPS.select { |_, app| app[:app_store] }.keys
  end

  def test_unknown_app_fails_with_known_list
    error = assert_raises(UserError) { CrRelease.app!("staging") }
    assert_match(/Unknown app 'staging'. Known: dev, test, prod/, error.message)
  end

  def test_missing_archive_fails
    skip "a local release archive exists" if File.directory?(CrRelease::ARCHIVE_PATH)
    error = assert_raises(UserError) { CrRelease.expect_archive! }
    assert_match(/download and decrypt/, error.message)
  end

  def test_external_groups_are_trimmed_and_required
    assert_equal ["Release testing", "Perf"], CrRelease::TestFlight.external_groups!(" Release testing , ,Perf ")
    [nil, "", " , "].each do |value|
      error = assert_raises(UserError) { CrRelease::TestFlight.external_groups!(value) }
      assert_match(/ASC_EXTERNAL_TESTING_GROUPS is empty/, error.message)
    end
  end

  def test_release_paths_sit_under_the_repository_build_folder
    assert CrRelease::RELEASE_DIR.end_with?("/build/release")
    assert File.directory?(File.expand_path("..", File.dirname(CrRelease::RELEASE_DIR)) + "/fastlane")
  end

  def test_release_tag_gives_version_and_build
    assert_equal ["2.0.0", "14"], CrRelease::ReleaseTag.parse!("v2.0.0-BUILD_14")
    assert_equal ["1", "3"], CrRelease::ReleaseTag.parse!("v1-BUILD_3")
  end

  def test_release_tag_rejects_branches_and_malformed_tags
    [nil, "main", "v2.0.0", "v2.0.0-BUILD_14.1", "2.0.0-BUILD_14", "v2.0.0-BUILD_14x"].each do |ref|
      error = assert_raises(UserError) { CrRelease::ReleaseTag.parse!(ref) }
      assert_match(/Run on a release tag/, error.message)
    end
  end

  def test_committed_version_properties_parse_and_match_a_release_tag
    version = CrRelease::Version.read
    assert_match(/\Av\d+(\.\d+){0,2}-BUILD_[1-9]\d*\z/, version.tag)
    assert_nil CrRelease::ReleaseTag.expect_matches!(version.tag, version)
  end

  def test_version_properties_use_xcconfig_syntax
    value = CrRelease::Version.parse("// comment\nMARKETING_VERSION = 2.1.0 // trailing\n\nCURRENT_PROJECT_VERSION=41\n")
    assert_equal ["2.1.0", 41, "v2.1.0-BUILD_41"], [value.marketing, value.build, value.tag]
  end

  def test_invalid_version_properties_fail
    ["CURRENT_PROJECT_VERSION = 4", "MARKETING_VERSION = v2\nCURRENT_PROJECT_VERSION = 4",
     "MARKETING_VERSION = 1.2.3.4\nCURRENT_PROJECT_VERSION = 4", "MARKETING_VERSION = 2.0\nCURRENT_PROJECT_VERSION = 0",
     "MARKETING_VERSION = 2.0\nCURRENT_PROJECT_VERSION = 4.1"].each do |text|
      assert_raises(UserError) { CrRelease::Version.parse(text) }
    end
  end

  def test_tag_must_match_version_properties
    version = CrRelease::Version.parse("MARKETING_VERSION = 2.0.0\nCURRENT_PROJECT_VERSION = 40")
    error = assert_raises(UserError) { CrRelease::ReleaseTag.expect_matches!("v2.0.0-BUILD_39", version) }
    assert_match(/does not match version.properties .*v2.0.0-BUILD_40/, error.message)
  end

  def test_build_numbers_show_build_config_revision_and_channel
    assert_equal %w[40.0.0 40.0.1], [CrRelease::Version.internal_build(40, 0), CrRelease::Version.external_build(40, 0)]
    assert_equal %w[40.2.0 40.2.1], [CrRelease::Version.internal_build(40, 2), CrRelease::Version.external_build(40, 2)]
  end

  def test_equivalent_builds_cover_every_spelling_app_store_connect_treats_as_equal
    assert_equal %w[40 40.0 40.0.0], CrRelease::Version.equivalent_builds("40.0.0")
    assert_equal %w[40.1 40.1.0], CrRelease::Version.equivalent_builds("40.1.0")
    assert_equal ["40.0.1"], CrRelease::Version.equivalent_builds("40.0.1")
    # A pre-ADR-0031 external build 40.1 is the same number as a revision-1 internal build 40.1.0.
    assert_includes CrRelease::Version.equivalent_builds(CrRelease::Version.internal_build(40, 1)), "40.1"
  end

  def test_config_revision_defaults_to_zero_locally_and_is_required_on_ci
    assert_equal 0, CrRelease::Version.revision!(nil, required: false)
    assert_equal 7, CrRelease::Version.revision!(" 7 ", required: true)
    assert_equal 99, CrRelease::Version.revision!("99", required: true)
    error = assert_raises(UserError) { CrRelease::Version.revision!("", required: true) }
    assert_match(/CONFIG_REVISION is not set/, error.message)
    %w[100 -1 01 1.5 x].each do |value|
      assert_raises(UserError) { CrRelease::Version.revision!(value, required: false) }
    end
  end

  def test_unsubmitted_versions_can_take_a_new_build
    versions = CrRelease::AppStore::OPEN_STATES.map { |state| { state: state, build: "40.0.1" } }
    assert_equal :open, CrRelease::AppStore.submission_status!([], marketing: "2.0.0", external_build: "40.1.1")
    assert_equal :open, CrRelease::AppStore.submission_status!(versions, marketing: "2.0.0", external_build: "40.1.1")
  end

  def test_submitted_or_published_version_stops_the_release
    %w[WAITING_FOR_REVIEW IN_REVIEW PENDING_DEVELOPER_RELEASE READY_FOR_DISTRIBUTION READY_FOR_SALE].each do |state|
      error = assert_raises(UserError) do
        CrRelease::AppStore.submission_status!([{ state: state, build: "40.0.1" }], marketing: "2.0.0", external_build: "40.1.1")
      end
      assert_match(/2.0.0 has already been submitted or published .*raise MARKETING_VERSION/, error.message)
    end
  end

  def test_a_rerun_after_this_build_was_submitted_is_not_an_error
    assert_equal :this_build, CrRelease::AppStore.submission_status!(
      [{ state: "WAITING_FOR_REVIEW", build: "40.1.1" }], marketing: "2.0.0", external_build: "40.1.1"
    )
  end

  def test_run_warning_is_escaped_for_the_actions_log
    io = StringIO.new
    CrRelease::Report.warn_run("dev skipped: a,b", "50%\nline", io: io, actions: true)
    assert_equal "::warning title=dev skipped%3A a%2Cb::50%25%0Aline\n", io.string
  end

  def test_skip_message_says_the_configuration_was_not_applied
    message = CrRelease::Report.skip_message(app_identifier: "x", build_number: "40.1.0", revision: 1, where: "in TestFlight")
    assert_match(/config revision 1.*NOT applied.*new iOS Release run/, message)
  end

  def test_uuids_are_parsed_per_architecture_and_sorted
    output = "UUID: BBBB-2222 (x86_64) /x/App\nUUID: AAAA-1111 (arm64) /x/App\n"
    assert_equal [%w[AAAA-1111 arm64], %w[BBBB-2222 x86_64]], CrRelease::Archive.parse_uuids(output)
    assert_empty CrRelease::Archive.parse_uuids("no uuids here")
  end

  def test_signing_xcargs_force_manual_distribution_signing_and_the_app_identity
    assert_equal 'DEVELOPMENT_TEAM=T1 CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" ' \
                 'PROVISIONING_PROFILE_SPECIFIER="match AppStore x" PRODUCT_BUNDLE_IDENTIFIER=mmo.catchrecordingtest.ios ' \
                 'INFOPLIST_KEY_CFBundleDisplayName="CR Test"',
                 CrRelease::Signing.xcargs("T1", "match AppStore x", CrRelease.app!(:test))
    refute_includes CrRelease::Signing.xcargs("T1", "p", CrRelease.app!(:prod)), "CFBundleDisplayName"
  end

  def test_missing_signing_identity_fails
    assert_nil CrRelease::Signing.expect_identity!("  1) ABC \"Apple Distribution: X\"\n     1 valid identities found")
    error = assert_raises(UserError) { CrRelease::Signing.expect_identity!("     0 valid identities found") }
    assert_match(/unencrypted PEM key/, error.message)
  end

  def test_leaked_hosts_finds_hosts_in_any_file_including_hidden_and_binary
    Dir.mktmpdir do |app|
      File.write(File.join(app, "Info.plist"), "https://prod.example.gov.uk")
      FileUtils.mkdir_p(File.join(app, "Frameworks", ".hidden"))
      File.binwrite(File.join(app, "Frameworks", ".hidden", "blob"), "\x00\x01int.example.gov.uk\x02".b)

      assert_equal ["int.example.gov.uk"],
                   CrRelease::PackageChecks.leaked_hosts(app, %w[int.example.gov.uk uat.example.gov.uk])
      assert_empty CrRelease::PackageChecks.leaked_hosts(app, ["uat.example.gov.uk"])
    end
  end
end
