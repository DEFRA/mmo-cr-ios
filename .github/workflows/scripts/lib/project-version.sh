# shellcheck shell=bash
# Shared by the release scripts: the one place that knows where the app version lives (ADR-0031).
# shellcheck disable=SC2034 # consumed by the scripts that source this file
VERSION_FILE="version.properties"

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

