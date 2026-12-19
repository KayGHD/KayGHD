#!/usr/bin/env bash
# python-test.yml: the "Move the shared scripts out of the workspace" step moves the
# checked-out .kayghd-ci directory to $RUNNER_TEMP/kayghd-ci, replacing what was there.
# The step's run body is extracted from the workflow and run the way GitHub runs a bash
# step.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

WORKFLOW="$REPO_DIR/.github/workflows/python-test.yml"

# the step body is extracted once and reused by every case
MOVE_SH=$(mktemp)
trap 'rm -f "$MOVE_SH"' EXIT
extract_run "$WORKFLOW" "Move the shared scripts out of the workspace" "$MOVE_SH" ||
  fail "extract the move step"

# mk_ws: the workspace as the checkout leaves it, one script reading "new".
mk_ws() {
  mkdir -p "$SANDBOX/ws/.kayghd-ci/.github/scripts"
  echo new >"$SANDBOX/ws/.kayghd-ci/.github/scripts/x.sh"
}

# run_move: runs the extracted step with the given extra env assignments.
run_move() {
  run_capture env "$@" bash --noprofile --norc -eo pipefail "$MOVE_SH"
}

# assert_moved: the move succeeded, the script is under $RUNNER_TEMP/kayghd-ci and the
# workspace is empty.
assert_moved() {
  local label=$1
  assert_eq 0 "$RC" "$label: exit code"
  assert_eq new "$(cat "$RUNNER_TEMP/kayghd-ci/.github/scripts/x.sh")" "$label: moved script"
  assert_eq "" "$(ls -A "$SANDBOX/ws")" "$label: workspace left empty"
}

# M1 an empty temp directory receives the scripts and the workspace is left empty
setup_sandbox
mk_ws
run_move
assert_moved "M1"
teardown_sandbox

# M2 an earlier copy is replaced, not moved into
setup_sandbox
mk_ws
mkdir -p "$RUNNER_TEMP/kayghd-ci/.github/scripts"
echo old >"$RUNNER_TEMP/kayghd-ci/.github/scripts/x.sh"
run_move
assert_moved "M2"
[[ ! -e "$RUNNER_TEMP/kayghd-ci/.kayghd-ci" ]] || fail "M2: the move nested the directory"
teardown_sandbox

# M3 a regular file at the target is replaced
setup_sandbox
mk_ws
echo stale >"$RUNNER_TEMP/kayghd-ci"
run_move
assert_moved "M3"
teardown_sandbox

# assert_aborts LABEL ENV...: with RUNNER_TEMP made unusable by the env arguments, the step
# fails naming RUNNER_TEMP and leaves the scripts where they were.
assert_aborts() {
  local label=$1
  shift
  setup_sandbox
  mk_ws
  run_move "$@"
  [[ "$RC" -ne 0 ]] || fail "$label: expected a non-zero exit"
  assert_contains "$OUT" RUNNER_TEMP "$label: output"
  [[ -f "$SANDBOX/ws/.kayghd-ci/.github/scripts/x.sh" ]] || fail "$label: the scripts were moved"
  teardown_sandbox
}

# M4 an empty RUNNER_TEMP fails by name and leaves the scripts where they were
assert_aborts M4 RUNNER_TEMP=

# M5 a RUNNER_TEMP with a space in it
setup_sandbox
use_spaced_runner_temp
mk_ws
run_move
assert_moved "M5"
teardown_sandbox

# M6 an unset RUNNER_TEMP fails like an empty one
assert_aborts M6 -u RUNNER_TEMP

# M7 a symlink at the target is replaced, and what it points at is left alone
setup_sandbox
mk_ws
mkdir "$SANDBOX/elsewhere"
echo old >"$SANDBOX/elsewhere/x.sh"
ln -s "$SANDBOX/elsewhere" "$RUNNER_TEMP/kayghd-ci"
run_move
assert_eq 0 "$RC" "M7: exit code"
[[ -d "$RUNNER_TEMP/kayghd-ci" && ! -L "$RUNNER_TEMP/kayghd-ci" ]] || fail "M7: target is not a real directory"
assert_eq new "$(cat "$RUNNER_TEMP/kayghd-ci/.github/scripts/x.sh")" "M7: moved script"
assert_eq old "$(cat "$SANDBOX/elsewhere/x.sh")" "M7: the link target"
assert_eq "" "$(ls -A "$SANDBOX/ws")" "M7: workspace left empty"
teardown_sandbox

finish
