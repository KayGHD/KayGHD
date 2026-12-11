#!/usr/bin/env bash
# maturin-env.sh: appends the maturin PEP 517 build env to GITHUB_ENV, refuses bad calls.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$REPO_DIR/.github/scripts/maturin-env.sh"

# M1 appends exactly the two lines after what was there, prints nothing
setup_sandbox
printf 'EXISTING=1\n' >"$GITHUB_ENV"
run_capture bash "$SCRIPT"
assert_eq 0 "$RC" "M1 exit"
assert_eq "" "$OUT" "M1 output"
assert_eq $'EXISTING=1\nMATURIN_PEP517_ARGS=--locked\nMATURIN_NO_INSTALL_RUST=1' \
  "$(cat "$GITHUB_ENV")" "M1 GITHUB_ENV"
teardown_sandbox

# M2 an argument is refused, nothing written
setup_sandbox
printf 'EXISTING=1\n' >"$GITHUB_ENV"
run_capture bash "$SCRIPT" extra
assert_eq 1 "$RC" "M2 exit"
assert_contains "$OUT" "::error::usage: maturin-env.sh" "M2 usage"
assert_eq "EXISTING=1" "$(cat "$GITHUB_ENV")" "M2 GITHUB_ENV unchanged"
teardown_sandbox

# M3 GITHUB_ENV unset: refused, nothing written anywhere in the sandbox
setup_sandbox
unset GITHUB_ENV
run_capture bash "$SCRIPT"
assert_eq 1 "$RC" "M3 exit"
assert_contains "$OUT" "::error::" "M3 error"
assert_contains "$OUT" "GITHUB_ENV" "M3 names GITHUB_ENV"
assert_eq "" "$(find "$SANDBOX" -type f -size +0)" "M3 nothing written"
teardown_sandbox

# M4 GITHUB_ENV set but empty: refused, nothing written
setup_sandbox
export GITHUB_ENV=
run_capture bash "$SCRIPT"
assert_eq 1 "$RC" "M4 exit"
assert_contains "$OUT" "::error::" "M4 error"
assert_contains "$OUT" "GITHUB_ENV" "M4 names GITHUB_ENV"
assert_eq "" "$(find "$SANDBOX" -type f -size +0)" "M4 nothing written"
teardown_sandbox

finish
