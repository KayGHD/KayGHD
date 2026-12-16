#!/usr/bin/env bash
# testmon.sh: `plan` picks record / select / full for the event and builds the cache prefix
# and key; `decide` turns the plan and the restored record into the pytest arguments.
# Pull-request cases run against a real git repo whose HEAD is a two-parent merge.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$REPO_DIR/.github/scripts/testmon.sh"
PREFIX_RE='^kayghd-testmon-v1-Linux-X64-[0-9a-f]{16}-$'

# mk_venv_stub: .venv/bin/python in cwd that never runs a real interpreter. It prints
# `testmon: <sandbox>/testmon/__init__.py` and exits 0; with FAKE_NO_TESTMON=1 it prints a
# ModuleNotFoundError line and exits 1.
mk_venv_stub() {
  mkdir -p .venv/bin
  cat >.venv/bin/python <<STUB
#!/bin/sh
if [ "\${FAKE_NO_TESTMON:-}" = 1 ]; then
  echo "ModuleNotFoundError: No module named 'testmon'"
  exit 1
fi
echo "testmon: $SANDBOX/testmon/__init__.py"
STUB
  chmod +x .venv/bin/python
}

# git_isolated: every git call in this file and in the script under test ignores the
# host's git configuration and commits with a fixed identity and date.
git_isolated() {
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
  export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
  export GIT_AUTHOR_DATE='2026-01-01T00:00:00Z' GIT_COMMITTER_DATE='2026-01-01T00:00:00Z'
}

# mk_pr_repo CMD...: a git repo in cwd. The base commit holds src/m.py plus whatever cwd
# already holds; branch `pr` runs CMD and commits; main merges it with --no-ff, so HEAD is a
# two-parent merge whose first parent is the base.
mk_pr_repo() {
  git_isolated
  git init -q -b main .
  echo '.venv/' >>.git/info/exclude
  mkdir -p src
  echo 'x = 1' >src/m.py
  git add -A
  git commit -q -m base
  git checkout -q -b pr
  "$@"
  git add -A
  git commit -q -m change
  git checkout -q main
  git merge -q --no-ff -m merge pr
}

# add_file PATH: writes PATH, creating its directories.
add_file() {
  mkdir -p "$(dirname "$1")"
  echo "$1" >"$1"
}

# run_plan VAR=VAL...: runs `testmon.sh plan` with pull-request defaults; GITHUB_SHA is HEAD
# when it resolves. Each VAR=VAL overrides a default.
run_plan() {
  local sha
  sha=$(git rev-parse -q --verify HEAD 2>/dev/null) || sha=
  run_capture env TESTMON=true DATA_PATHS= INPUTS_JSON='{}' RUNNER_OS=Linux RUNNER_ARCH=X64 \
    GITHUB_RUN_ID=42 GITHUB_RUN_ATTEMPT=1 GITHUB_EVENT_NAME=pull_request GITHUB_SHA="$sha" \
    "$@" bash "$SCRIPT" plan
}

# out KEY: the value of KEY in $GITHUB_OUTPUT.
out() {
  sed -n "s/^$1=//p" "$GITHUB_OUTPUT"
}

# assert_prefix_shape ID: the prefix output has the documented shape.
assert_prefix_shape() {
  [[ $(out prefix) =~ $PREFIX_RE ]] || fail "$1 prefix shape: [$(out prefix)]"
}

# P1 data paths without testmon: refused, nothing written
setup_sandbox
mk_venv_stub
run_plan TESTMON=false 'DATA_PATHS=tests/fixtures/*'
assert_eq 1 "$RC" "P1 exit"
assert_contains "$OUT" "::error::testmon-data-paths is set but testmon is not true" "P1 message"
assert_eq "" "$(<"$GITHUB_OUTPUT")" "P1 no outputs"
teardown_sandbox

# P2 pytest-testmon missing from the job venv
setup_sandbox
mk_venv_stub
run_plan FAKE_NO_TESTMON=1
assert_eq 1 "$RC" "P2 exit"
assert_contains "$OUT" "::error::pytest-testmon is not installed in the job venv" "P2 message"
assert_eq "" "$(<"$GITHUB_OUTPUT")" "P2 no outputs"
teardown_sandbox

# P3 schedule records under a per-attempt key
setup_sandbox
mk_venv_stub
run_plan GITHUB_EVENT_NAME=schedule FAKE_TODAY=20261216
assert_eq 0 "$RC" "P3 exit"
assert_eq record "$(out mode)" "P3 mode"
assert_eq "recording run (schedule)" "$(out reason)" "P3 reason"
assert_prefix_shape P3
assert_eq "$(out prefix)20261216-42-1" "$(out key)" "P3 key"
teardown_sandbox

# P4 workflow_dispatch records
setup_sandbox
mk_venv_stub
run_plan GITHUB_EVENT_NAME=workflow_dispatch
assert_eq 0 "$RC" "P4 exit"
assert_eq record "$(out mode)" "P4 mode"
teardown_sandbox

# P5 any other event runs the whole suite
setup_sandbox
mk_venv_stub
run_plan GITHUB_EVENT_NAME=push
assert_eq 0 "$RC" "P5 exit"
assert_eq full "$(out mode)" "P5 mode"
assert_eq "push runs the whole suite" "$(out reason)" "P5 reason"
teardown_sandbox

# P6 a changed file under a data path, the data path padded with blanks
setup_sandbox
mk_venv_stub
mk_pr_repo add_file tests/fixtures/a/b.pdf
run_plan DATA_PATHS=$'  tests/fixtures/*  \n'
assert_eq 0 "$RC" "P6 exit"
assert_eq full "$(out mode)" "P6 mode"
assert_eq "tests/fixtures/a/b.pdf matches testmon data path tests/fixtures/*" "$(out reason)" "P6 reason"
teardown_sandbox

# P6b a built-in force-full match names itself, not a data path
setup_sandbox
mk_venv_stub
mk_pr_repo add_file uv.lock
run_plan
assert_eq 0 "$RC" "P6b exit"
assert_eq full "$(out mode)" "P6b mode"
assert_eq "uv.lock matches built-in force-full pattern uv.lock" "$(out reason)" "P6b reason"
teardown_sandbox

# P7 a nested conftest.py forces a full run
setup_sandbox
mk_venv_stub
mk_pr_repo add_file pkg/conftest.py
run_plan
assert_eq full "$(out mode)" "P7 mode"
assert_contains "$(out reason)" "*/conftest.py" "P7 reason"
teardown_sandbox

# P7b uv.lock forces a full run
setup_sandbox
mk_venv_stub
mk_pr_repo add_file uv.lock
run_plan
assert_eq full "$(out mode)" "P7b mode"
assert_contains "$(out reason)" "uv.lock" "P7b reason"
teardown_sandbox

# P7c a nested pyproject.toml forces a full run
setup_sandbox
mk_venv_stub
mk_pr_repo add_file sub/pyproject.toml
run_plan
assert_eq full "$(out mode)" "P7c mode"
assert_contains "$(out reason)" "*/pyproject.toml" "P7c reason"
teardown_sandbox

# P7d .coveragerc forces a full run
setup_sandbox
mk_venv_stub
mk_pr_repo add_file .coveragerc
run_plan
assert_eq full "$(out mode)" "P7d mode"
assert_contains "$(out reason)" ".coveragerc" "P7d reason"
teardown_sandbox

# P8 a source-only change selects
setup_sandbox
mk_venv_stub
mk_pr_repo sh -c 'echo "x = 2" >src/m.py'
run_plan
assert_eq 0 "$RC" "P8 exit"
assert_eq select "$(out mode)" "P8 mode"
assert_prefix_shape P8
[[ $(out key) == "$(out prefix)"?* ]] || fail "P8 key begins with prefix: [$(out key)]"
teardown_sandbox

# P8b data paths of blank lines only match nothing
setup_sandbox
mk_venv_stub
mk_pr_repo sh -c 'echo "x = 2" >src/m.py'
run_plan DATA_PATHS=$'\n   \n'
assert_eq 0 "$RC" "P8b exit"
assert_eq select "$(out mode)" "P8b mode"
teardown_sandbox

# P9 no first parent and no origin to fetch it from: a full run, never a failure
setup_sandbox
mk_venv_stub
git_isolated
git init -q -b main .
echo '.venv/' >>.git/info/exclude
add_file src/m.py
git add -A
git commit -q -m only
run_plan
assert_eq 0 "$RC" "P9 exit"
assert_eq full "$(out mode)" "P9 mode"
[[ $(out reason) == "changed files unavailable"* ]] || fail "P9 reason: [$(out reason)]"
assert_eq 4 "$(wc -l <"$GITHUB_OUTPUT")" "P9 output lines"
grep -qvE '^(mode|reason|prefix|key)=' "$GITHUB_OUTPUT" && fail "P9 stray output line: [$(<"$GITHUB_OUTPUT")]"
teardown_sandbox

# P10 the prefix hashes the inputs, not their key order
prefix_for() {
  setup_sandbox
  mk_venv_stub
  run_plan GITHUB_EVENT_NAME=push "INPUTS_JSON=$1"
  out prefix
  teardown_sandbox
}
p_ab=$(prefix_for '{"a":1,"b":"x"}')
p_ba=$(prefix_for '{"b":"x","a":1}')
p_a2=$(prefix_for '{"a":2,"b":"x"}')
p_pretty=$(prefix_for $'{\n  "b": "x",\n  "a": 1\n}')
for p in "$p_ab" "$p_ba" "$p_a2" "$p_pretty"; do
  [[ $p =~ $PREFIX_RE ]] || fail "P10 prefix shape: [$p]"
done
assert_eq "$p_ab" "$p_ba" "P10 key order"
[[ "$p_ab" != "$p_a2" ]] || fail "P10 a changed input changes the prefix: [$p_ab]"
# P10b pretty-printed JSON hashes the same as compact
assert_eq "$p_ab" "$p_pretty" "P10b pretty-printed"

# P11 a rename lists its old side, which is under a data path
setup_sandbox
mk_venv_stub
add_file tests/fixtures/x.json
mk_pr_repo sh -c 'mkdir -p data && git mv tests/fixtures/x.json data/x.json'
run_plan 'DATA_PATHS=tests/fixtures/*'
assert_eq full "$(out mode)" "P11 mode"
assert_eq "tests/fixtures/x.json matches testmon data path tests/fixtures/*" "$(out reason)" "P11 reason"
teardown_sandbox

# P12 a non-ASCII path is matched and reported unquoted
setup_sandbox
mk_venv_stub
mk_pr_repo add_file tests/fixtures/ä.json
run_plan 'DATA_PATHS=tests/fixtures/*'
assert_eq full "$(out mode)" "P12 mode"
assert_eq "tests/fixtures/ä.json matches testmon data path tests/fixtures/*" "$(out reason)" "P12 reason"
teardown_sandbox

# run_decide VAR=VAL...: runs `testmon.sh decide` in the workspace with a fresh record
# (select mode defaults), today 20261216 and coverage on. Each VAR=VAL overrides a default.
run_decide() {
  run_capture env FAKE_TODAY=20261216 PREFIX=kayghd-testmon-v1-Linux-X64-0123456789abcdef- \
    COVERAGE=true "$@" bash "$SCRIPT" decide
}

# assert_decision ID SELECTED SELECTION ARGS SUMMARY: the outputs and the summary line.
assert_decision() {
  assert_eq 0 "$RC" "$1 exit"
  assert_eq "$2" "$(out selected)" "$1 selected"
  assert_eq "$3" "$(out selection)" "$1 selection"
  assert_eq "$4" "$(out pytest-args)" "$1 pytest-args"
  assert_eq "$5" "$(<"$GITHUB_STEP_SUMMARY")" "$1 summary"
}

DPFX=kayghd-testmon-v1-Linux-X64-0123456789abcdef-

# D1 a recording run runs everything and records
setup_sandbox
run_decide MODE=record
assert_decision D1 false full --testmon-noselect "testmon: recording run, whole suite"
teardown_sandbox

# D2 a full run carries the plan's reason
setup_sandbox
run_decide MODE=full 'REASON=push runs the whole suite'
assert_decision D2 false full "" "testmon: whole suite — push runs the whole suite"
teardown_sandbox

# D3 select without a restored record
setup_sandbox
run_decide MODE=select MATCHED=
assert_decision D3 false full "" "testmon: whole suite — no recorded data for these inputs"
teardown_sandbox

# D4 a record at the age limit selects, coverage floor off
setup_sandbox
touch .testmondata
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1"
assert_decision D4 true partial "--testmon-forceselect --cov-fail-under=0" \
  "testmon: selected run, record from 20261208 (8 days old); coverage floor not enforced"
teardown_sandbox

# D5 one day past the limit runs everything
setup_sandbox
touch .testmondata
run_decide MODE=select "MATCHED=${DPFX}20261207-1-1"
assert_decision D5 false full "" "testmon: whole suite — record from 20261207 is 9 days old (limit 8)"
teardown_sandbox

# D6 without coverage the floor option is not passed
setup_sandbox
touch .testmondata
run_decide MODE=select COVERAGE=false "MATCHED=${DPFX}20261208-1-1"
assert_decision D6 true partial --testmon-forceselect \
  "testmon: selected run, record from 20261208 (8 days old); coverage floor not enforced"
teardown_sandbox

# D7 a key that is not prefix + date
setup_sandbox
touch .testmondata
run_decide MODE=select "MATCHED=${DPFX}notadate-1-1"
assert_decision D7 false full "" "testmon: whole suite — unreadable record key ${DPFX}notadate-1-1"
teardown_sandbox

# D7b a key of another prefix, and an impossible date
setup_sandbox
touch .testmondata
run_decide MODE=select MATCHED=other-prefix-20261208-1-1
assert_decision D7b false full "" "testmon: whole suite — unreadable record key other-prefix-20261208-1-1"
run_decide MODE=select "MATCHED=${DPFX}20261399-1-1"
[[ $(out selected | tail -1) == false ]] || fail "D7b impossible date selected"
teardown_sandbox

# D8 the restored record has no database
setup_sandbox
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1"
assert_decision D8 false full "" "testmon: whole suite — restored record has no .testmondata"
teardown_sandbox

# D9 no plan
setup_sandbox
run_decide MODE=
assert_decision D9 false full "" "testmon: whole suite — no plan"
teardown_sandbox

# D9b an unknown mode is no plan either
setup_sandbox
run_decide MODE=bogus
assert_decision D9b false full "" "testmon: whole suite — no plan"
teardown_sandbox

# U1 an unknown subcommand is refused with the usage line
setup_sandbox
run_capture bash "$SCRIPT" bogus
assert_eq 1 "$RC" "U1 exit"
assert_contains "$OUT" "::error::usage: testmon.sh <plan|decide>" "U1 usage"
teardown_sandbox

# run_pytest_step TESTMON_ARGS: the extracted pytest step, with the caller's pytest-args
# fixed to `-m "not slow" -rA`, runs against a stub pytest that logs each argument in
# brackets (an empty argument shows as []).
run_pytest_step() {
  local step="$SANDBOX/pytest-step.sh"
  extract_run "$REPO_DIR/.github/workflows/python-test.yml" pytest "$step" || fail "extract pytest"
  # shellcheck disable=SC2016  # the single-quoted sed pattern is literal on purpose
  sed -i 's|\${{ inputs.pytest-args }}|-m "not slow" -rA|g' "$step"
  mkdir -p .venv/bin
  cat >.venv/bin/pytest <<'STUB'
#!/bin/sh
printf '[%s]' "$@" >"$SANDBOX/pytest-args.log"
STUB
  chmod +x .venv/bin/pytest
  run_capture env GPU_LOCK=false COVERAGE=false SANDBOX="$SANDBOX" \
    TESTMON_ARGS="$1" bash --noprofile --norc -eo pipefail "$step"
}

# S1 no testmon arguments: pytest gets the caller's arguments alone
setup_sandbox
run_pytest_step ""
assert_eq 0 "$RC" "S1 exit"
assert_eq '[-m][not slow][-rA]' "$(cat "$SANDBOX/pytest-args.log")" "S1 pytest argv"
teardown_sandbox

# S2 selection arguments land before the caller's, as separate words
setup_sandbox
run_pytest_step "--testmon-forceselect --cov-fail-under=0"
assert_eq 0 "$RC" "S2 exit"
assert_eq '[--testmon-forceselect][--cov-fail-under=0][-m][not slow][-rA]' \
  "$(cat "$SANDBOX/pytest-args.log")" "S2 pytest argv"
teardown_sandbox

finish
