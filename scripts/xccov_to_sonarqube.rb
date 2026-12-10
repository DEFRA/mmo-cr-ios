#!/usr/bin/env ruby
# frozen_string_literal: true

# Converts Xcode code-coverage results (.xcresult) into the SonarQube/SonarQube Cloud
# "Generic Test Coverage" XML format, written to stdout.
#
# Usage:
#   ruby scripts/xccov_to_sonarqube.rb <path-to.xcresult> [<more.xcresult> ...] > sonar-coverage.xml
#
# Requires the Xcode command line tools (xcrun xccov), i.e. it runs on the macOS CI runner.
#
# Unlike the historic shell-script converter, this makes a SINGLE `xcrun xccov view --json`
# call per archive and parses the result in-process, instead of shelling out to `xcrun xccov
# view --file <name>` once per source file (~450 separate process launches, each ~1-2s on CI
# runners -- roughly 13 minutes locally, and enough to make the CI job exceed its timeout and
# get cancelled on slower GitHub-hosted runners). The single JSON export reports the exact
# same per-line execution-count data in a couple of seconds regardless of file count.

require "json"
require "open3"
require "rexml/document"

module XccovSonarqube
  module_function

  # Pure transform: takes an array of parsed `xcrun xccov view --json` hashes (one per
  # archive) and returns the SonarQube generic coverage XML as a string. No shelling out,
  # no filesystem access -- this is the piece covered by unit tests.
  def generate_xml(coverage_by_file_list)
    doc = REXML::Document.new
    doc << REXML::XMLDecl.new
    coverage = doc.add_element("coverage", "version" => "1")

    coverage_by_file_list.each do |coverage_by_file|
      coverage_by_file.keys.sort.each do |file_path|
        file_element = coverage.add_element("file", "path" => file_path)

        coverage_by_file[file_path].each do |entry|
          next unless entry["isExecutable"]

          covered = entry.fetch("executionCount", 0).to_i.positive?
          file_element.add_element(
            "lineToCover",
            "lineNumber" => entry["line"].to_s,
            "covered" => covered.to_s
          )
        end
      end
    end

    formatter = REXML::Formatters::Pretty.new(2)
    formatter.compact = true
    output = +""
    formatter.write(doc, output)
    output
  end

  # Shells out to `xcrun xccov` once for the given archive/result path and parses its JSON
  # export. Raises CoverageSourceError if the archive is missing or xccov fails.
  def coverage_by_file(xcresult_path)
    raise CoverageSourceError, "Coverage FILE NOT FOUND AT PATH: #{xcresult_path}" unless File.exist?(xcresult_path)

    xccov_options = xcresult_path.include?(".xcresult") ? ["--archive"] : []
    stdout, stderr, status = Open3.capture3("xcrun", "xccov", "view", *xccov_options, "--json", xcresult_path)
    unless status.success?
      raise CoverageSourceError, "Coverage FILE NOT FOUND OR UNREADABLE AT PATH: #{xcresult_path}\n#{stderr}"
    end

    JSON.parse(stdout)
  end

  class CoverageSourceError < StandardError; end
end

if __FILE__ == $PROGRAM_NAME
  if ARGV.empty?
    warn "Usage: ruby scripts/xccov_to_sonarqube.rb <path-to.xcresult> [<more.xcresult> ...]"
    exit 1
  end

  begin
    coverage_by_file_list = ARGV.map { |path| XccovSonarqube.coverage_by_file(path) }
    puts XccovSonarqube.generate_xml(coverage_by_file_list)
  rescue XccovSonarqube::CoverageSourceError => e
    warn e.message
    exit 1
  end
end
