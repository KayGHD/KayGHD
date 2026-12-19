# shellcheck shell=bash
# shellcheck disable=SC2034  # REPO_DIR, OUT, RC are read by the sourcing test files
# Shared helpers for the shell test suite, sourced by tests/test_*.sh. Every tool the
# scripts under test call is replaced by a fake in tests/fakebin/ that appends its argv
# to $CALLS_LOG.

set -uo pipefail

TESTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_DIR=$(cd "$TESTS_DIR/.." && pwd)
FAILURES=0
ORIG_PATH=${ORIG_PATH:-$PATH}

# setup_sandbox: a fresh $SANDBOX with cwd $SANDBOX/ws, the GitHub file-command files,
# a RUNNER_TEMP directory and a fakebin-first PATH, per test case.
setup_sandbox() {
  SANDBOX=$(mktemp -d)
  mkdir -p "$SANDBOX/ws" "$SANDBOX/runner-temp"
  cd "$SANDBOX/ws" || exit 1
  export CALLS_LOG="$SANDBOX/calls.log"
  export GITHUB_ENV="$SANDBOX/github-env"
  export GITHUB_PATH="$SANDBOX/github-path"
  export GITHUB_OUTPUT="$SANDBOX/github-output"
  export GITHUB_STEP_SUMMARY="$SANDBOX/step-summary"
  export RUNNER_TEMP="$SANDBOX/runner-temp"
  : >"$CALLS_LOG"
  : >"$GITHUB_ENV"
  : >"$GITHUB_PATH"
  : >"$GITHUB_OUTPUT"
  : >"$GITHUB_STEP_SUMMARY"
  export PATH="$TESTS_DIR/fakebin:$ORIG_PATH"
  # a fresh sandbox scripts no fake: clear every FAKE_* left by a previous case
  unset "${!FAKE_@}"
}

# use_spaced_runner_temp: after setup_sandbox, moves RUNNER_TEMP to a new directory whose
# path contains a space.
use_spaced_runner_temp() {
  export RUNNER_TEMP="$SANDBOX/runner temp"
  mkdir -p "$RUNNER_TEMP"
}

# link_shared_scripts: the shared scripts as the workflows leave them, this repo's
# .github/scripts linked at $RUNNER_TEMP/kayghd-ci/.github/scripts.
link_shared_scripts() {
  mkdir -p "$RUNNER_TEMP/kayghd-ci/.github"
  ln -s "$REPO_DIR/.github/scripts" "$RUNNER_TEMP/kayghd-ci/.github/scripts"
}

teardown_sandbox() {
  cd "$TESTS_DIR" || exit 1
  rm -rf "$SANDBOX"
}

fail() {
  echo "FAIL: $*" >&2
  FAILURES=$((FAILURES + 1))
}

assert_eq() {
  # assert_eq EXPECTED ACTUAL MESSAGE
  [[ "$1" == "$2" ]] || fail "$3: expected [$1], got [$2]"
}

assert_contains() {
  # assert_contains HAYSTACK NEEDLE MESSAGE
  [[ "$1" == *"$2"* ]] || fail "$3: [$2] not found in [$1]"
}

assert_not_contains() {
  # assert_not_contains HAYSTACK NEEDLE MESSAGE
  [[ "$1" != *"$2"* ]] || fail "$3: [$2] unexpectedly found"
}

assert_call_line() {
  # assert_call_line CALLS LINE MESSAGE: LINE is one whole line of the CALLS_LOG content
  grep -qxF -- "$2" <<<"$1" || fail "$3: [$1]"
}

# run_capture CMD... : runs CMD, sets $OUT (stdout+stderr) and $RC.
run_capture() {
  OUT=$("$@" 2>&1)
  RC=$?
}

# out_value NAME: the value of the last NAME=... line of $GITHUB_OUTPUT.
out_value() {
  sed -n "s/^$1=//p" "$GITHUB_OUTPUT" | tail -n 1
}

# extract_run WORKFLOW STEP_NAME DEST [JOB]: writes the run body of job JOB's step
# STEP_NAME in WORKFLOW to DEST; JOB defaults to test. Fails when no step has that name.
extract_run() {
  uvx --from pyyaml==6.0.2 python - "$1" "$2" "$3" "${4:-test}" <<'PY'
import sys

import yaml

path, name, dest, job = sys.argv[1:5]
with open(path, encoding="utf-8") as f:
    steps = yaml.safe_load(f)["jobs"][job]["steps"]
for step in steps:
    if step.get("name") == name:
        with open(dest, "w", encoding="utf-8") as out:
            out.write(step["run"])
        sys.exit(0)
print(f"no step named {name!r}", file=sys.stderr)
sys.exit(1)
PY
}

finish() {
  if ((FAILURES > 0)); then
    echo "$(basename "$0"): $FAILURES failure(s)" >&2
    exit 1
  fi
  echo "$(basename "$0"): ok"
}
