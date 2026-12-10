require "minitest/autorun"
require_relative "../../scripts/xccov_to_sonarqube"

# Pure XML-generation logic; runs without macOS tools or a real .xcresult bundle.
#
# Regression test for the CI timeout fix: the previous shell-script converter shelled out to
# `xcrun xccov view --file <name>` once per source file (~450 processes), which was slow
# enough on CI runners to blow the job's timeout and get the step cancelled. This converter
# instead parses a single `xcrun xccov view --json` export in-process -- that transform is
# what this test exercises.
class XccovToSonarqubeTest < Minitest::Test
  SAMPLE_ARCHIVE = {
    "/repo/record-catch/Foo.swift" => [
      { "isExecutable" => false, "line" => 1 },
      { "isExecutable" => true, "line" => 2, "executionCount" => 3 },
      { "isExecutable" => true, "line" => 3, "executionCount" => 0 },
      { "isExecutable" => false, "line" => 4 }
    ],
    "/repo/record-catch/Bar.swift" => [
      { "isExecutable" => true, "line" => 1, "executionCount" => 1 }
    ]
  }.freeze

  def xml
    @xml ||= XccovSonarqube.generate_xml([SAMPLE_ARCHIVE])
  end

  def test_only_executable_lines_are_reported
    foo_block = xml[%r{<file path='/repo/record-catch/Foo\.swift'>.*?</file>}m]
    refute_nil foo_block
    assert_equal 2, foo_block.scan("lineToCover").length
    refute_match(/lineNumber='1'/, foo_block)
    refute_match(/lineNumber='4'/, foo_block)
  end

  def test_execution_count_above_zero_is_covered_true
    assert_match(/lineNumber='2' covered='true'/, xml)
  end

  def test_execution_count_of_zero_is_covered_false
    assert_match(/lineNumber='3' covered='false'/, xml)
  end

  def test_missing_execution_count_on_executable_line_defaults_to_uncovered
    sample = { "/repo/Zero.swift" => [{ "isExecutable" => true, "line" => 7 }] }
    out = XccovSonarqube.generate_xml([sample])
    assert_match(/lineNumber='7' covered='false'/, out)
  end

  def test_files_are_emitted_in_sorted_path_order
    out = XccovSonarqube.generate_xml([SAMPLE_ARCHIVE])
    paths = out.scan(/<file path='([^']+)'>/).flatten
    assert_equal paths.sort, paths
  end

  def test_multiple_archives_each_contribute_their_own_file_blocks
    other_archive = { "/repo/record-catch/Baz.swift" => [{ "isExecutable" => true, "line" => 1, "executionCount" => 2 }] }
    out = XccovSonarqube.generate_xml([SAMPLE_ARCHIVE, other_archive])
    assert_includes out, "Foo.swift"
    assert_includes out, "Baz.swift"
  end

  def test_root_element_declares_coverage_version_1
    assert_match(/<coverage version='1'>/, xml)
  end

  def test_coverage_source_error_is_raised_when_archive_path_is_missing
    error = assert_raises(XccovSonarqube::CoverageSourceError) do
      XccovSonarqube.coverage_by_file("/nonexistent/path.xcresult")
    end
    assert_match(/FILE NOT FOUND/, error.message)
  end
end
