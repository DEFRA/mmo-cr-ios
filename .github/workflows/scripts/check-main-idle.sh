#!/usr/bin/env bash
# Merging while a main run is active can reject its tag push or cancel a pending main run, losing its tag.
set -euo pipefail

TIMEOUT_SECONDS="${IDLE_TIMEOUT_SECONDS:-1800}"
POLL_SECONDS="${IDLE_POLL_SECONDS:-30}"
DEADLINE=$(( SECONDS + TIMEOUT_SECONDS ))

# The push run started by this group's own merge (same commit, squash queue) is not a competing run.
active_runs() {
  gh run list --repo "${GITHUB_REPOSITORY}" --workflow "${CI_WORKFLOW_FILE}" --branch main --limit 20 \
    --json status,event,headSha,url \
    --jq ".[] | select(.status != \"completed\" and .event != \"merge_group\" and .headSha != \"${GITHUB_SHA}\") | .url"
}

while true; do
  ACTIVE_RUNS="$(active_runs)"
  if [[ -z "${ACTIVE_RUNS}" ]]; then
    echo "No other active iOS CI runs on main; safe to merge."
    exit 0
  fi
  if (( SECONDS >= DEADLINE )); then
    while read -r RUN_URL; do
      echo "::error::iOS CI is still running on main: ${RUN_URL}"
    done <<< "${ACTIVE_RUNS}"
    echo "::error::Main stayed busy for ${TIMEOUT_SECONDS}s. Re-queue this PR once that run finishes." >&2
    exit 1
  fi
  echo "Waiting for iOS CI on main to finish: $(tr '\n' ' ' <<< "${ACTIVE_RUNS}")"
  sleep "${POLL_SECONDS}"
done
