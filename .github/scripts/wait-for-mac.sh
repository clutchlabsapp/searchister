#!/usr/bin/env bash
# Keeps a release's Mac and iPhone builds in line for one of GitHub's Macs:
#
#   GH_TOKEN=… .github/scripts/wait-for-mac.sh owner/repository RUN_ID
#
# GitHub gives up on a build after about 15 minutes if no Mac is free, and no
# setting makes it wait longer. So this asks again each time that happens. A
# build that ran and failed, or that someone cancelled, is left alone.
set -euo pipefail
run="repos/$1/actions/runs/$2"
checks="repos/$1/check-runs"
most="${MOST_ATTEMPTS:-30}"
pause="${PAUSE_SECONDS:-60}"

# One failed call shouldn't end hours of waiting, so each gets five goes.
ask() {
  for _ in 1 2 3 4 5; do
    if gh api "$@"; then return 0; fi
    sleep "$pause"
  done
  return 1
}

while true; do
  state="$(ask "$run" --jq '[.status, .run_attempt] | @tsv')"
  read -r status attempt <<< "$state"
  if [ "$status" != completed ]; then
    sleep "$pause"
    continue
  fi
  # The Mac and iPhone builds, which both need one of GitHub's Macs.
  failed="$(ask "$run/jobs" --jq '.jobs[] | select((.name == "mac" or .name == "ios") and .conclusion != "success") | .id')"
  if [ -z "$failed" ]; then
    echo "The Mac and iPhone builds are done."
    exit 0
  fi
  waiting=false
  for job in $failed; do
    why="$(ask "$checks/$job/annotations" --jq '.[].message')"
    if grep -q "not acquired by Runner" <<< "$why"; then waiting=true; fi
  done
  if [ "$waiting" = false ]; then
    echo "The builds didn't fail for want of a Mac, so they aren't tried again."
    exit 0
  fi
  if [ "$attempt" -ge "$most" ]; then
    echo "::error::No Mac was free in $attempt tries. Re-run the failed jobs of the Release run by hand."
    exit 1
  fi
  echo "No Mac was free on try $attempt. Asking again."
  ask -X POST "$run/rerun-failed-jobs" > /dev/null
  sleep "$pause"
done
