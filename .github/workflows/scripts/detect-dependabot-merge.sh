#!/usr/bin/env bash
# Outputs dependabot=true when the pushed commit (or queued PR) came from Dependabot (squash, merge or rebase alike).
set -euo pipefail

if [[ "${GITHUB_EVENT_NAME:-}" == "merge_group" ]]; then
  # Queue branches are named gh-readonly-queue/<base>/pr-<number>-<base sha>.
  PR_NUMBER="$(sed -nE 's#^.*/pr-([0-9]+)-[0-9a-f]+$#\1#p' <<< "${GITHUB_REF}")"
  [[ -n "$PR_NUMBER" ]] || { echo "::error::Cannot read a PR number from ${GITHUB_REF}" >&2; exit 1; }
  PR_AUTHORS="$(gh api "repos/${GITHUB_REPOSITORY}/pulls/${PR_NUMBER}" --jq '.user.login')"
else
  PR_AUTHORS="$(gh api "repos/${GITHUB_REPOSITORY}/commits/${GITHUB_SHA}/pulls" --jq '.[].user.login')"
fi

if grep -qx 'dependabot\[bot\]' <<< "$PR_AUTHORS"; then
  echo "${GITHUB_SHA} came from a Dependabot PR: no release tag or version bump; it ships with the next bump."
  echo "dependabot=true" >> "$GITHUB_OUTPUT"
else
  echo "dependabot=false" >> "$GITHUB_OUTPUT"
fi
