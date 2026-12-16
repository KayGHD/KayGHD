#!/usr/bin/env bash
# Decides how a python-test.yml run uses pytest-testmon.
#
#   testmon.sh plan
#
# plan: from TESTMON, DATA_PATHS, INPUTS_JSON and the runner's GITHUB_EVENT_NAME, GITHUB_SHA,
# GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT, RUNNER_OS and RUNNER_ARCH, appends `mode`
# (record | select | full), `reason`, `prefix` and `key` to $GITHUB_OUTPUT in one write, as
# its last action. schedule and workflow_dispatch record; pull_request selects unless a
# changed file matches a data path or a built-in force-full pattern, or the changed files
# cannot be listed; every other event runs the whole suite. Refuses DATA_PATHS without
# TESTMON=true and a job venv without pytest-testmon. Run from the workspace root.
set -euo pipefail

# Cache-key format version: bump it when the recorded data stops being comparable.
FORMAT=v1
# Changes testmon cannot see (test configuration, collection-time hooks) or that make it
# re-run every test (the lock): a pull request touching one runs the whole suite. Bash
# patterns, `*` also matches `/`.
FORCE_FULL_BUILTIN=(
  pyproject.toml '*/pyproject.toml' pytest.ini tox.ini setup.cfg .coveragerc uv.lock
  conftest.py '*/conftest.py'
)

die() {
  echo "::error::$1"
  exit 1
}

# one_line TEXT: TEXT with newlines turned into spaces and trailing blanks dropped.
one_line() {
  local s=${1//$'\n'/ }
  echo "${s%"${s##*[![:space:]]}"}"
}

# trim TEXT: TEXT without leading and trailing blanks.
trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  echo "${s%"${s##*[![:space:]]}"}"
}

# force_full_reason DATA_PATHS: for the pull request at HEAD (a merge whose first parent is
# the base), prints why the whole suite must run, or nothing when selection is safe. Never
# fails: a fetch or diff error is itself a reason. DATA_PATHS is newline-separated globs.
force_full_reason() {
  local tmp err path glob line
  local -a changed=() globs=()
  tmp=$(mktemp -d)
  if ! git rev-parse -q --verify 'HEAD^1' >/dev/null 2>&1 &&
    ! git fetch --no-tags --depth=2 origin "$GITHUB_SHA" >/dev/null 2>"$tmp/err"; then
    err=$(<"$tmp/err")
    rm -rf "$tmp"
    echo "changed files unavailable ($(one_line "$err"))"
    return
  fi
  if ! git -c core.quotePath=false diff --name-only --no-renames -z 'HEAD^1' HEAD \
    >"$tmp/files" 2>"$tmp/err"; then
    err=$(<"$tmp/err")
    rm -rf "$tmp"
    echo "changed files unavailable ($(one_line "$err"))"
    return
  fi
  mapfile -d '' -t changed <"$tmp/files"
  rm -rf "$tmp"

  while IFS= read -r line; do
    line=$(trim "$line")
    [[ -n $line ]] && globs+=("$line")
  done <<<"$1"
  globs+=("${FORCE_FULL_BUILTIN[@]}")

  # first match wins: data paths before built-ins, changed files in git order
  for glob in "${globs[@]}"; do
    for path in "${changed[@]}"; do
      # shellcheck disable=SC2053  # the right-hand side is a pattern on purpose
      if [[ $path == $glob ]]; then
        echo "$path matches testmon data path $glob"
        return
      fi
    done
  done
}

plan() {
  local testmon=${TESTMON:-} data_paths=${DATA_PATHS:-}
  local h today prefix key mode reason
  if [[ $testmon != true && -n $data_paths ]]; then
    die "testmon-data-paths is set but testmon is not true"
  fi
  bash "$(dirname "$0")/import-check.sh" .venv/bin/python testmon ||
    die "pytest-testmon is not installed in the job venv: add pytest-testmon to [project.optional-dependencies] dev and re-lock"

  h=$(jq -S -c . <<<"$INPUTS_JSON" | sha256sum)
  prefix="kayghd-testmon-$FORMAT-$RUNNER_OS-$RUNNER_ARCH-${h:0:16}-"
  today=$(date -u +%Y%m%d)
  key="$prefix$today-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"

  case $GITHUB_EVENT_NAME in
    schedule | workflow_dispatch)
      mode=record
      reason="recording run ($GITHUB_EVENT_NAME)"
      ;;
    pull_request)
      reason=$(force_full_reason "$data_paths")
      if [[ -n $reason ]]; then
        mode=full
      else
        mode=select
        reason="no changed file forces a whole-suite run"
      fi
      ;;
    *)
      mode=full
      reason="$GITHUB_EVENT_NAME runs the whole suite"
      ;;
  esac

  printf 'mode=%s\nreason=%s\nprefix=%s\nkey=%s\n' \
    "$mode" "$(one_line "$reason")" "$prefix" "$key" >>"$GITHUB_OUTPUT"
}

case ${1:-} in
  plan) plan ;;
  *) die "usage: testmon.sh <plan|decide>" ;;
esac
