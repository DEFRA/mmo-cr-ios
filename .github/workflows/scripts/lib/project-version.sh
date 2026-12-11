# shellcheck shell=bash
# Shared by the release scripts: the one place that knows where the app version lives (ADR-0031).
# shellcheck disable=SC2034 # consumed by the scripts that source this file
VERSION_FILE="version.properties"
LEGACY_PBXPROJ="record-catch.xcodeproj/project.pbxproj"

# Prints "<MARKETING_VERSION> <CURRENT_PROJECT_VERSION>" from the given version.properties (xcconfig syntax).
read_project_version() {
  awk '
    { sub(/\/\/.*/, "") }
    /=/ {
      key = $0; sub(/=.*/, "", key); gsub(/[ \t\r]/, "", key)
      value = $0; sub(/^[^=]*=/, "", value); gsub(/[ \t\r]/, "", value)
      if (key == "MARKETING_VERSION") m = value
      if (key == "CURRENT_PROJECT_VERSION") b = value
    }
    END { print m, b }
  ' "$1"
}

# Before ADR-0031 the version sat in the Dev app target of project.pbxproj; only check-version-bump.sh needs this,
# to compare with a target branch that has no version.properties yet.
read_legacy_pbxproj_version() {
  awk '
    /MARKETING_VERSION = / { m=$0; sub(/^.*MARKETING_VERSION = /, "", m); sub(/;.*$/, "", m) }
    /CURRENT_PROJECT_VERSION = / { b=$0; sub(/^.*CURRENT_PROJECT_VERSION = /, "", b); sub(/;.*$/, "", b) }
    /PRODUCT_BUNDLE_IDENTIFIER = mmo\.catchrecordingdev\.ios;/ { print m, b; exit }
  ' "$1"
}
