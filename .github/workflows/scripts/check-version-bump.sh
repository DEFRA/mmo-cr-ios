#!/usr/bin/env bash
# PR-time guard: a merged PR must produce a new, higher release tag. Dependabot PRs are skipped by the workflow.
set -euo pipefail
# shellcheck source=lib/project-version.sh
source "$(dirname "$0")/lib/project-version.sh"

fail() {
  echo "::error file=${VERSION_FILE}::$1" >&2
  exit 1
}

[[ -f "$VERSION_FILE" ]] || fail "${VERSION_FILE} not found"
read -r VERSION BUILD <<< "$(read_project_version "$VERSION_FILE")"
[[ -n "${VERSION:-}" && -n "${BUILD:-}" ]] || fail "Could not read MARKETING_VERSION / CURRENT_PROJECT_VERSION"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || fail "MARKETING_VERSION '${VERSION}' must look like 1.2.3"
[[ "$BUILD" =~ ^[1-9][0-9]*$ ]] || fail "CURRENT_PROJECT_VERSION '${BUILD}' must be a whole number from 1"
TAG="v${VERSION}-BUILD_${BUILD}"

set +e
git ls-remote --exit-code --tags origin "refs/tags/${TAG}" >/dev/null
TAG_LOOKUP=$?
set -e
case "$TAG_LOOKUP" in
  0) fail "Release tag ${TAG} already exists. Bump CURRENT_PROJECT_VERSION (and MARKETING_VERSION if needed)." ;;
  2) ;;
  *) fail "Could not query remote tags (git exit ${TAG_LOOKUP}); refusing to assume ${TAG} is new." ;;
esac

# Compare with the latest target branch so a PR that is behind can't reuse a number already merged.
BASE_FILE="$(mktemp)"
if git show "origin/${GITHUB_BASE_REF:?}:${VERSION_FILE}" > "$BASE_FILE" 2>/dev/null; then
  read -r BASE_VERSION BASE_BUILD <<< "$(read_project_version "$BASE_FILE")"
else
  # The target branch predates version.properties (ADR-0031): its version is still in project.pbxproj.
  git show "origin/${GITHUB_BASE_REF}:${LEGACY_PBXPROJ}" > "$BASE_FILE"
  read -r BASE_VERSION BASE_BUILD <<< "$(read_legacy_pbxproj_version "$BASE_FILE")"
fi
rm -f "$BASE_FILE"

LOWEST="$(printf '%s\n%s\n' "$VERSION" "$BASE_VERSION" | sort -V | head -n1)"
if [[ "$VERSION" != "$BASE_VERSION" && "$LOWEST" == "$VERSION" ]]; then
  fail "MARKETING_VERSION ${VERSION} is lower than ${BASE_VERSION} on ${GITHUB_BASE_REF}."
fi
if [[ "$VERSION" == "$BASE_VERSION" && "$BASE_BUILD" =~ ^[0-9]+$ ]] && (( BUILD <= BASE_BUILD )); then
  fail "CURRENT_PROJECT_VERSION ${BUILD} must be higher than ${BASE_BUILD} on ${GITHUB_BASE_REF} (version ${VERSION})."
fi

echo "Version bump OK: ${GITHUB_BASE_REF} has ${BASE_VERSION} (${BASE_BUILD}); merging this PR will publish ${TAG}."
