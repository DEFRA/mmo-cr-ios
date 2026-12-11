#!/usr/bin/env bash
# Proves Xcode takes the app version from version.properties via Config/Base.xcconfig (ADR-0031), for every configuration.
set -euo pipefail
# shellcheck source=lib/project-version.sh
source "$(dirname "$0")/lib/project-version.sh"

read -r EXPECTED_VERSION EXPECTED_BUILD <<< "$(read_project_version "$VERSION_FILE")"

for configuration in Debug Release; do
  settings="$(xcodebuild -showBuildSettings -project record-catch.xcodeproj -target record-catch -configuration "$configuration" 2>/dev/null)"
  version="$(awk -F' = ' '$1 ~ /^ *MARKETING_VERSION$/ { print $2; exit }' <<< "$settings")"
  build="$(awk -F' = ' '$1 ~ /^ *CURRENT_PROJECT_VERSION$/ { print $2; exit }' <<< "$settings")"
  if [[ "$version" != "$EXPECTED_VERSION" || "$build" != "$EXPECTED_BUILD" ]]; then
    echo "::error file=${VERSION_FILE}::${configuration} resolves ${version:-<unset>} (${build:-<unset>}), expected ${EXPECTED_VERSION} (${EXPECTED_BUILD}) from ${VERSION_FILE}. Remove Version/Build from the target in Xcode." >&2
    exit 1
  fi
  echo "${configuration}: ${version} (${build}) from ${VERSION_FILE}"
done
