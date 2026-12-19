#!/usr/bin/env bash
# testmon.sh: `plan` picks record / select / full for the event and builds the cache prefix
# and key; `decide` turns the plan and the restored record into the pytest arguments.
# Pull-request cases run against a real git repo whose HEAD is a two-parent merge.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' ||
  { echo "test_testmon.sh: python3 >= 3.11 required (tomllib)" >&2; exit 1; }

SCRIPT="$REPO_DIR/.github/scripts/testmon.sh"
LCC="$REPO_DIR/.github/scripts/line-coverage-config.py"
PREFIX_RE='^kayghd-testmon-v1-Linux-X64-[0-9a-f]{16}-$'

# mk_venv_stub: .venv/bin/python in cwd. For the import check (`-c` and the module `testmon`
# last) it prints `testmon: <sandbox>/testmon/__init__.py` and exits 0; with FAKE_NO_TESTMON=1
# it prints a ModuleNotFoundError line and exits 1. Every other call runs the host python3.
mk_venv_stub() {
  mkdir -p .venv/bin
  cat >.venv/bin/python <<STUB
#!/bin/sh
for last; do :; done
if [ "\${1:-}" = -c ] && [ "\$last" = testmon ]; then
  if [ "\${FAKE_NO_TESTMON:-}" = 1 ]; then
    echo "ModuleNotFoundError: No module named 'testmon'"
    exit 1
  fi
  echo "testmon: $SANDBOX/testmon/__init__.py"
  exit 0
fi
exec python3 "\$@"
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
  run_capture env TESTMON=true DATA_PATHS= ALWAYS_RUN= INPUTS_JSON='{}' RUNNER_OS=Linux RUNNER_ARCH=X64 \
    GITHUB_RUN_ID=42 GITHUB_RUN_ATTEMPT=1 GITHUB_EVENT_NAME=pull_request GITHUB_SHA="$sha" \
    "$@" bash "$SCRIPT" plan
}

# assert_prefix_shape ID: the prefix output has the documented shape.
assert_prefix_shape() {
  [[ $(out_value prefix) =~ $PREFIX_RE ]] || fail "$1 prefix shape: [$(out_value prefix)]"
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
assert_eq record "$(out_value mode)" "P3 mode"
assert_eq "recording run (schedule)" "$(out_value reason)" "P3 reason"
assert_prefix_shape P3
assert_eq "$(out_value prefix)20261216-42-1" "$(out_value key)" "P3 key"
teardown_sandbox

# P4 workflow_dispatch records
setup_sandbox
mk_venv_stub
run_plan GITHUB_EVENT_NAME=workflow_dispatch
assert_eq 0 "$RC" "P4 exit"
assert_eq record "$(out_value mode)" "P4 mode"
teardown_sandbox

# P5 any other event runs the whole suite
setup_sandbox
mk_venv_stub
run_plan GITHUB_EVENT_NAME=push
assert_eq 0 "$RC" "P5 exit"
assert_eq full "$(out_value mode)" "P5 mode"
assert_eq "push runs the whole suite" "$(out_value reason)" "P5 reason"
teardown_sandbox

# P6 a changed file under a data path, the data path padded with blanks
setup_sandbox
mk_venv_stub
mk_pr_repo add_file tests/fixtures/a/b.pdf
run_plan DATA_PATHS=$'  tests/fixtures/*  \n'
assert_eq 0 "$RC" "P6 exit"
assert_eq full "$(out_value mode)" "P6 mode"
assert_eq "tests/fixtures/a/b.pdf matches testmon data path tests/fixtures/*" "$(out_value reason)" "P6 reason"
teardown_sandbox

# P6b a built-in force-full match names itself, not a data path
setup_sandbox
mk_venv_stub
mk_pr_repo add_file uv.lock
run_plan
assert_eq 0 "$RC" "P6b exit"
assert_eq full "$(out_value mode)" "P6b mode"
assert_eq "uv.lock matches built-in force-full pattern uv.lock" "$(out_value reason)" "P6b reason"
teardown_sandbox

# P7 a nested conftest.py forces a full run
setup_sandbox
mk_venv_stub
mk_pr_repo add_file pkg/conftest.py
run_plan
assert_eq full "$(out_value mode)" "P7 mode"
assert_contains "$(out_value reason)" "*/conftest.py" "P7 reason"
teardown_sandbox

# P7b uv.lock forces a full run
setup_sandbox
mk_venv_stub
mk_pr_repo add_file uv.lock
run_plan
assert_eq full "$(out_value mode)" "P7b mode"
assert_contains "$(out_value reason)" "uv.lock" "P7b reason"
teardown_sandbox

# P7c a nested pyproject.toml forces a full run
setup_sandbox
mk_venv_stub
mk_pr_repo add_file sub/pyproject.toml
run_plan
assert_eq full "$(out_value mode)" "P7c mode"
assert_contains "$(out_value reason)" "*/pyproject.toml" "P7c reason"
teardown_sandbox

# P7d .coveragerc forces a full run
setup_sandbox
mk_venv_stub
mk_pr_repo add_file .coveragerc
run_plan
assert_eq full "$(out_value mode)" "P7d mode"
assert_contains "$(out_value reason)" ".coveragerc" "P7d reason"
teardown_sandbox

# P7e a Rust source forces a full run: testmon cannot see compiled code
setup_sandbox
mk_venv_stub
mk_pr_repo add_file src/lib.rs
run_plan
assert_eq 0 "$RC" "P7e exit"
assert_eq full "$(out_value mode)" "P7e mode"
assert_eq "src/lib.rs matches built-in force-full pattern *.rs" "$(out_value reason)" "P7e reason"
teardown_sandbox

# P7f a nested Cargo.toml, then Cargo.lock, forces a full run
setup_sandbox
mk_venv_stub
mk_pr_repo add_file bindings/Cargo.toml
run_plan
assert_eq full "$(out_value mode)" "P7f Cargo.toml mode"
assert_eq "bindings/Cargo.toml matches built-in force-full pattern */Cargo.toml" \
  "$(out_value reason)" "P7f Cargo.toml reason"
teardown_sandbox
setup_sandbox
mk_venv_stub
mk_pr_repo add_file Cargo.lock
run_plan
assert_eq full "$(out_value mode)" "P7f Cargo.lock mode"
assert_eq "Cargo.lock matches built-in force-full pattern Cargo.lock" \
  "$(out_value reason)" "P7f Cargo.lock reason"
teardown_sandbox

# P8 a source-only change selects
setup_sandbox
mk_venv_stub
mk_pr_repo sh -c 'echo "x = 2" >src/m.py'
run_plan
assert_eq 0 "$RC" "P8 exit"
assert_eq select "$(out_value mode)" "P8 mode"
assert_prefix_shape P8
[[ $(out_value key) == "$(out_value prefix)"?* ]] || fail "P8 key begins with prefix: [$(out_value key)]"
teardown_sandbox

# P8b data paths of blank lines only match nothing
setup_sandbox
mk_venv_stub
mk_pr_repo sh -c 'echo "x = 2" >src/m.py'
run_plan DATA_PATHS=$'\n   \n'
assert_eq 0 "$RC" "P8b exit"
assert_eq select "$(out_value mode)" "P8b mode"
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
assert_eq full "$(out_value mode)" "P9 mode"
[[ $(out_value reason) == "changed files unavailable"* ]] || fail "P9 reason: [$(out_value reason)]"
assert_eq 5 "$(wc -l <"$GITHUB_OUTPUT")" "P9 output lines"
grep -qvE '^(mode|reason|prefix|key|always-run)=' "$GITHUB_OUTPUT" && fail "P9 stray output line: [$(<"$GITHUB_OUTPUT")]"
teardown_sandbox

# P10 the prefix hashes the inputs, not their key order
prefix_for() {
  setup_sandbox
  mk_venv_stub
  run_plan GITHUB_EVENT_NAME=push "INPUTS_JSON=$1"
  out_value prefix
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
assert_eq full "$(out_value mode)" "P11 mode"
assert_eq "tests/fixtures/x.json matches testmon data path tests/fixtures/*" "$(out_value reason)" "P11 reason"
teardown_sandbox

# P12 a non-ASCII path is matched and reported unquoted
setup_sandbox
mk_venv_stub
mk_pr_repo add_file tests/fixtures/ä.json
run_plan 'DATA_PATHS=tests/fixtures/*'
assert_eq full "$(out_value mode)" "P12 mode"
assert_eq "tests/fixtures/ä.json matches testmon data path tests/fixtures/*" "$(out_value reason)" "P12 reason"
teardown_sandbox

# always_run_ws: a sandbox whose pull request changes src/m.py only, over a tracked tests/
# tree of two test files under tests/arch beside a conftest, an __init__ and a helper, and two
# top-level test files.
always_run_ws() {
  setup_sandbox
  mk_venv_stub
  local f
  for f in tests/arch/test_g.py tests/arch/conftest.py tests/arch/__init__.py \
    tests/arch/helper.py tests/test_identity.py tests/test_other.py; do
    add_file "$f"
  done
  mk_pr_repo sh -c 'echo "x = 2" >src/m.py'
}

# assert_refused ID MESSAGE: exit 1, MESSAGE on stdout, nothing written to $GITHUB_OUTPUT.
assert_refused() {
  assert_eq 1 "$RC" "$1 exit"
  assert_contains "$OUT" "$2" "$1 message"
  assert_eq "" "$(<"$GITHUB_OUTPUT")" "$1 no outputs"
}

# A1 always-run paths without testmon: refused, nothing written
setup_sandbox
mk_venv_stub
run_plan TESTMON=false ALWAYS_RUN=tests/test_a.py
assert_refused A1 "::error::testmon-always-run is set but testmon is not true"
teardown_sandbox

# A2 a directory line names the test files under it; a padded line is trimmed; blank lines
# are skipped
always_run_ws
run_plan ALWAYS_RUN=$'tests/arch/\n  tests/test_identity.py  \n\n'
assert_eq 0 "$RC" "A2 exit"
assert_eq select "$(out_value mode)" "A2 mode"
assert_eq "tests/arch/test_g.py tests/test_identity.py" "$(out_value always-run)" "A2 always-run"
teardown_sandbox

# A2b a directory line without a trailing slash resolves the same
always_run_ws
run_plan ALWAYS_RUN=tests/arch
assert_eq 0 "$RC" "A2b exit"
assert_eq tests/arch/test_g.py "$(out_value always-run)" "A2b always-run"
teardown_sandbox

# A2c CRLF line endings are trimmed; the files come in git order, not line order
always_run_ws
run_plan ALWAYS_RUN=$'tests/test_identity.py\r\ntests/arch/\r\n'
assert_eq 0 "$RC" "A2c exit"
assert_eq "tests/arch/test_g.py tests/test_identity.py" "$(out_value always-run)" "A2c always-run"
teardown_sandbox

# A3 a glob crosses /; a file two lines name is listed once
always_run_ws
run_plan ALWAYS_RUN=$'tests/arch/*\ntests/arch/test_g.py'
assert_eq 0 "$RC" "A3 exit"
assert_eq tests/arch/test_g.py "$(out_value always-run)" "A3 always-run"
teardown_sandbox

# A4 a line that matches no tracked file is refused by name
always_run_ws
run_plan ALWAYS_RUN=$'tests/arch/\ntests/gone_test.py'
assert_refused A4 \
  "::error::testmon-always-run: tests/gone_test.py matches no tracked test file (test_*.py or *_test.py)"
teardown_sandbox

# A5 a tracked file that is not a test file matches nothing
always_run_ws
run_plan ALWAYS_RUN=tests/arch/conftest.py
assert_refused A5 "::error::testmon-always-run: tests/arch/conftest.py matches no tracked test file"
teardown_sandbox

# A6 an untracked test file matches nothing
setup_sandbox
mk_venv_stub
mk_pr_repo sh -c 'echo "x = 2" >src/m.py'
add_file tests/test_new.py
run_plan ALWAYS_RUN=tests/test_new.py
assert_refused A6 "::error::testmon-always-run: tests/test_new.py matches no tracked test file"
teardown_sandbox

# A7 a matched file containing whitespace is refused
setup_sandbox
mk_venv_stub
mk_pr_repo add_file 'tests/test_a b.py'
run_plan 'ALWAYS_RUN=tests/test_a b.py'
assert_refused A7 "::error::testmon-always-run: tests/test_a b.py contains whitespace"
teardown_sandbox

# A8 a matched file starting with - is refused
setup_sandbox
mk_venv_stub
mkdir -p ./-x && : >./-x/test_y.py
mk_pr_repo sh -c 'echo "x = 2" >src/m.py'
run_plan 'ALWAYS_RUN=-x/*'
assert_refused A8 "::error::testmon-always-run: -x/test_y.py starts with -"
teardown_sandbox

# A9 push and schedule validate and resolve too
for ev in push:full schedule:record; do
  always_run_ws
  run_plan GITHUB_EVENT_NAME="${ev%%:*}" ALWAYS_RUN=$'tests/arch/\n  tests/test_identity.py  \n\n'
  assert_eq 0 "$RC" "A9 ${ev%%:*} exit"
  assert_eq "${ev#*:}" "$(out_value mode)" "A9 ${ev%%:*} mode"
  assert_eq "tests/arch/test_g.py tests/test_identity.py" "$(out_value always-run)" \
    "A9 ${ev%%:*} always-run"
  teardown_sandbox
done

# A10 no always-run paths outside a git repo: an empty always-run line, no git needed
setup_sandbox
mk_venv_stub
run_plan GITHUB_EVENT_NAME=schedule
assert_eq 0 "$RC" "A10 exit"
grep -qx 'always-run=' "$GITHUB_OUTPUT" || fail "A10 empty always-run line: [$(<"$GITHUB_OUTPUT")]"
teardown_sandbox

# A11 always-run paths outside a git repo: the tracked files cannot be listed
setup_sandbox
mk_venv_stub
run_plan GITHUB_EVENT_NAME=schedule ALWAYS_RUN=tests/test_a.py
assert_refused A11 "::error::testmon-always-run: cannot list tracked files ("
teardown_sandbox

# A12 a non-ASCII path is resolved and reported unquoted
setup_sandbox
mk_venv_stub
mk_pr_repo add_file tests/ä/test_x.py
run_plan 'ALWAYS_RUN=tests/ä/*'
assert_eq 0 "$RC" "A12 exit"
assert_eq tests/ä/test_x.py "$(out_value always-run)" "A12 always-run"
teardown_sandbox

# run_decide VAR=VAL...: runs `testmon.sh decide` in the workspace with a fresh record
# (select mode defaults), today 20261216 and coverage on. Each VAR=VAL overrides a default.
run_decide() {
  run_capture env FAKE_TODAY=20261216 PREFIX=kayghd-testmon-v1-Linux-X64-0123456789abcdef- \
    COVERAGE=true ALWAYS_RUN_FILES= "$@" bash "$SCRIPT" decide
}

# assert_decision ID SELECTED SELECTION LINECOV ARGS SUMMARY: the outputs and the summary line.
assert_decision() {
  assert_eq 0 "$RC" "$1 exit"
  assert_eq "$2" "$(out_value selected)" "$1 selected"
  assert_eq "$3" "$(out_value selection)" "$1 selection"
  assert_eq "$4" "$(out_value line-coverage)" "$1 line-coverage"
  assert_eq "$5" "$(out_value pytest-args)" "$1 pytest-args"
  assert_eq "$6" "$(<"$GITHUB_STEP_SUMMARY")" "$1 summary"
}

# decide_ws [CMD...]: a workspace with the job venv stub, a coverage pyproject whose source is
# the directory pkg, and CMD run in it.
decide_ws() {
  mk_venv_stub
  printf '[tool.coverage.run]\nsource = ["pkg"]\nbranch = true\n' >pyproject.toml
  mkdir -p pkg
  "$@"
}

# assert_derived ID [JSON]: the derived config parses to JSON, by default the pyproject's table
# with branch off.
assert_derived() {
  local pkg_doc='{"tool": {"coverage": {"run": {"source": ["pkg"], "branch": false}}}}'
  assert_eq "${2:-$pkg_doc}" \
    "$(python3 -c 'import json,sys,tomllib; print(json.dumps(tomllib.load(open(sys.argv[1],"rb"))))' \
      "$RUNNER_TEMP/kayghd-testmon/coverage.toml")" "$1 derived config"
}

DPFX=kayghd-testmon-v1-Linux-X64-0123456789abcdef-
LC_NOTE='line coverage only, coverage floor not enforced'

# cfg_args: the expected coverage arguments for the current sandbox's RUNNER_TEMP.
cfg_args() {
  echo "--cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml --cov-fail-under=0"
}

# D1 a recording run runs everything and records, with the line-only config
setup_sandbox
decide_ws
run_decide MODE=record
assert_decision D1 false full true "--testmon-noselect $(cfg_args)" \
  "testmon: recording run, whole suite; $LC_NOTE"
assert_derived D1
teardown_sandbox

# D1b without coverage nothing is derived
setup_sandbox
decide_ws
run_decide MODE=record COVERAGE=false
assert_decision D1b false full false --testmon-noselect "testmon: recording run, whole suite"
[[ ! -e $RUNNER_TEMP/kayghd-testmon ]] || fail "D1b derived a config"
teardown_sandbox

# D1c a record run whose config cannot be derived fails loud
setup_sandbox
decide_ws
touch .coveragerc
run_decide MODE=record
assert_eq 1 "$RC" "D1c exit"
assert_contains "$OUT" "::error::testmon: cannot derive a line-only coverage config:" "D1c error"
assert_contains "$OUT" ".coveragerc" "D1c names the file"
assert_eq "" "$(<"$GITHUB_OUTPUT")" "D1c output"
teardown_sandbox

# D1d a RUNNER_TEMP with whitespace cannot carry --cov-config as one word
setup_sandbox
decide_ws
mkdir "$SANDBOX/run ner"
run_decide MODE=record "RUNNER_TEMP=$SANDBOX/run ner"
assert_eq 1 "$RC" "D1d exit"
assert_contains "$OUT" "::error::testmon: cannot derive a line-only coverage config:" "D1d error"
assert_contains "$OUT" "whitespace" "D1d names whitespace"
assert_eq "" "$(<"$GITHUB_OUTPUT")" "D1d output"
teardown_sandbox

# D1e an empty or unset RUNNER_TEMP is refused by name
setup_sandbox
decide_ws
run_decide MODE=record RUNNER_TEMP=
assert_eq 1 "$RC" "D1e empty exit"
assert_contains "$OUT" \
  "::error::testmon: cannot derive a line-only coverage config: \$RUNNER_TEMP is empty or unset" \
  "D1e empty error"
assert_eq "" "$(<"$GITHUB_OUTPUT")" "D1e empty output"
run_capture env -u RUNNER_TEMP FAKE_TODAY=20261216 MODE=record COVERAGE=true bash "$SCRIPT" decide
assert_eq 1 "$RC" "D1e unset exit"
assert_contains "$OUT" \
  "::error::testmon: cannot derive a line-only coverage config: \$RUNNER_TEMP is empty or unset" \
  "D1e unset error"
assert_not_contains "$OUT" "unbound variable" "D1e unset no shell error"
teardown_sandbox

# D1f a config script that fails without a word still gives a reason
setup_sandbox
decide_ws
printf '#!/bin/sh\nexit 3\n' >.venv/bin/python
run_decide MODE=record
assert_eq 1 "$RC" "D1f exit"
assert_contains "$OUT" \
  "::error::testmon: cannot derive a line-only coverage config: line-coverage-config.py exited without a reason" \
  "D1f error"
teardown_sandbox

# D2 a full run carries the plan's reason
setup_sandbox
decide_ws
run_decide MODE=full 'REASON=push runs the whole suite'
assert_decision D2 false full false "" "testmon: whole suite — push runs the whole suite"
teardown_sandbox

# D3 select without a restored record
setup_sandbox
decide_ws
run_decide MODE=select MATCHED=
assert_decision D3 false full false "" "testmon: whole suite — no recorded data for these inputs"
teardown_sandbox

# D4 a record at the age limit selects, line-only coverage, floor off
setup_sandbox
decide_ws touch .testmondata
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1"
assert_decision D4 true partial true "--testmon-forceselect $(cfg_args)" \
  "testmon: selected run, record from 20261208 (8 days old); $LC_NOTE"
assert_derived D4
teardown_sandbox

# D5 one day past the limit runs everything
setup_sandbox
decide_ws touch .testmondata
run_decide MODE=select "MATCHED=${DPFX}20261207-1-1"
assert_decision D5 false full false "" \
  "testmon: whole suite — record from 20261207 is 9 days old (limit 8)"
teardown_sandbox

# D6 without coverage no coverage argument is passed and nothing is derived
setup_sandbox
decide_ws touch .testmondata
run_decide MODE=select COVERAGE=false "MATCHED=${DPFX}20261208-1-1"
assert_decision D6 true partial false --testmon-forceselect \
  "testmon: selected run, record from 20261208 (8 days old)"
[[ ! -e $RUNNER_TEMP/kayghd-testmon ]] || fail "D6 derived a config"
teardown_sandbox

# D6b a select run whose config cannot be derived runs the whole suite
setup_sandbox
decide_ws touch .testmondata
printf '[coverage:run]\nbranch = True\n' >setup.cfg
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1"
assert_eq 0 "$RC" "D6b exit"
assert_eq false "$(out_value selected)" "D6b selected"
assert_eq full "$(out_value selection)" "D6b selection"
assert_eq false "$(out_value line-coverage)" "D6b line-coverage"
assert_eq "" "$(out_value pytest-args)" "D6b pytest-args"
[[ $(<"$GITHUB_STEP_SUMMARY") == "testmon: whole suite — cannot derive a line-only coverage config: "* ]] ||
  fail "D6b summary prefix: [$(<"$GITHUB_STEP_SUMMARY")]"
assert_contains "$(<"$GITHUB_STEP_SUMMARY")" setup.cfg "D6b names the file"
teardown_sandbox

# D6c a select run with whitespace in RUNNER_TEMP runs the whole suite
setup_sandbox
decide_ws touch .testmondata
mkdir "$SANDBOX/run ner"
run_decide MODE=select "RUNNER_TEMP=$SANDBOX/run ner" "MATCHED=${DPFX}20261208-1-1"
assert_eq 0 "$RC" "D6c exit"
assert_eq false "$(out_value selected)" "D6c selected"
assert_eq full "$(out_value selection)" "D6c selection"
assert_eq false "$(out_value line-coverage)" "D6c line-coverage"
assert_eq "" "$(out_value pytest-args)" "D6c pytest-args"
[[ $(<"$GITHUB_STEP_SUMMARY") == "testmon: whole suite — cannot derive a line-only coverage config: "* ]] ||
  fail "D6c summary prefix: [$(<"$GITHUB_STEP_SUMMARY")]"
assert_contains "$(<"$GITHUB_STEP_SUMMARY")" whitespace "D6c names whitespace"
teardown_sandbox

# D6d a malformed pyproject.toml falls back to one summary line and one output append
setup_sandbox
decide_ws touch .testmondata
printf '[tool.coverage.run\nsource = \n' >pyproject.toml
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1"
assert_eq 0 "$RC" "D6d exit"
assert_eq false "$(out_value selected)" "D6d selected"
assert_eq full "$(out_value selection)" "D6d selection"
assert_eq 1 "$(wc -l <"$GITHUB_STEP_SUMMARY")" "D6d summary lines"
assert_eq 6 "$(wc -l <"$GITHUB_OUTPUT")" "D6d output lines"
assert_contains "$(<"$GITHUB_STEP_SUMMARY")" \
  "testmon: whole suite — cannot derive a line-only coverage config: " "D6d summary"
teardown_sandbox

# D7 a key that is not prefix + date
setup_sandbox
decide_ws touch .testmondata
run_decide MODE=select "MATCHED=${DPFX}notadate-1-1"
assert_decision D7 false full false "" \
  "testmon: whole suite — unreadable record key ${DPFX}notadate-1-1"
teardown_sandbox

# D7b a key of another prefix, and an impossible date
setup_sandbox
decide_ws touch .testmondata
run_decide MODE=select MATCHED=other-prefix-20261208-1-1
assert_decision D7b false full false "" \
  "testmon: whole suite — unreadable record key other-prefix-20261208-1-1"
run_decide MODE=select "MATCHED=${DPFX}20261399-1-1"
[[ $(out_value selected) == false ]] || fail "D7b impossible date selected"
teardown_sandbox

# D8 the restored record has no database
setup_sandbox
decide_ws
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1"
assert_decision D8 false full false "" \
  "testmon: whole suite — restored record has no .testmondata"
teardown_sandbox

# D8b the config is derived only after every other check passed: a .coveragerc does not hide
# the missing database
setup_sandbox
decide_ws touch .coveragerc
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1"
assert_decision D8b false full false "" \
  "testmon: whole suite — restored record has no .testmondata"
teardown_sandbox

# D9 no plan
setup_sandbox
decide_ws
run_decide MODE=
assert_decision D9 false full false "" "testmon: whole suite — no plan"
teardown_sandbox

# D9b an unknown mode is no plan either
setup_sandbox
decide_ws
run_decide MODE=bogus
assert_decision D9b false full false "" "testmon: whole suite — no plan"
teardown_sandbox

# D10 a package source is derived as its workspace directory
setup_sandbox
decide_ws rmdir pkg
mkdir -p src/pkg && : >src/pkg/__init__.py
run_decide MODE=record "PYTHONPATH=$SANDBOX/ws/src"
assert_decision D10 false full true "--testmon-noselect $(cfg_args)" \
  "testmon: recording run, whole suite; $LC_NOTE"
assert_derived D10 '{"tool": {"coverage": {"run": {"source": ["src/pkg"], "branch": false}}}}'
teardown_sandbox

# D11 a record run whose package source does not resolve fails loud
setup_sandbox
decide_ws
printf '[tool.coverage.run]\nsource = ["kayghd_absent_pkg"]\nbranch = true\n' >pyproject.toml
run_decide MODE=record
assert_eq 1 "$RC" "D11 exit"
assert_contains "$OUT" \
  "::error::testmon: cannot derive a line-only coverage config: run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)" \
  "D11 error"
assert_eq "" "$(out_value pytest-args)" "D11 pytest-args"
grep -q '^pytest-args=' "$GITHUB_OUTPUT" && fail "D11 wrote a pytest-args line"
teardown_sandbox

# D12 a select run whose package source does not resolve runs the whole suite
setup_sandbox
decide_ws touch .testmondata
printf '[tool.coverage.run]\nsource = ["kayghd_absent_pkg"]\nbranch = true\n' >pyproject.toml
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1"
assert_decision D12 false full false "" \
  "testmon: whole suite — cannot derive a line-only coverage config: run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)"
teardown_sandbox

# assert_no_always_run ID: both always-run outputs are present and empty, in six output lines.
assert_no_always_run() {
  assert_eq 6 "$(wc -l <"$GITHUB_OUTPUT")" "$1 output lines"
  assert_eq 2 "$(grep -cxE 'always-run-(args|paths)=' "$GITHUB_OUTPUT")" "$1 empty always-run outputs"
  assert_eq 1 "$(wc -l <"$GITHUB_STEP_SUMMARY")" "$1 summary lines"
}

AR_FILES='tests/a_test.py tests/test_b.py'

# E1 a selected run ignores the always-run files and hands them over with their own arguments
setup_sandbox
decide_ws touch .testmondata
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1" "ALWAYS_RUN_FILES=$AR_FILES"
assert_decision E1 true partial true \
  "--testmon-forceselect $(cfg_args) --ignore=tests/a_test.py --ignore=tests/test_b.py" \
  "testmon: selected run, record from 20261208 (8 days old); $LC_NOTE"$'\ntestmon: always-run, outside the selection and without testmon (2 file(s)): tests/a_test.py, tests/test_b.py'
assert_eq "--no-testmon --cov-append $(cfg_args)" "$(out_value always-run-args)" "E1 always-run-args"
assert_eq "tests/a_test.py tests/test_b.py" "$(out_value always-run-paths)" "E1 always-run-paths"
assert_eq 6 "$(wc -l <"$GITHUB_OUTPUT")" "E1 output lines"
teardown_sandbox

# E2 without coverage the always-run arguments carry no coverage argument
setup_sandbox
decide_ws touch .testmondata
run_decide MODE=select COVERAGE=false "MATCHED=${DPFX}20261208-1-1" "ALWAYS_RUN_FILES=$AR_FILES"
assert_eq "--testmon-forceselect --ignore=tests/a_test.py --ignore=tests/test_b.py" \
  "$(out_value pytest-args)" "E2 pytest-args"
assert_eq "--no-testmon" "$(out_value always-run-args)" "E2 always-run-args"
teardown_sandbox

# E3 a recording run runs the files once, in the suite
setup_sandbox
decide_ws
run_decide MODE=record "ALWAYS_RUN_FILES=$AR_FILES"
assert_decision E3 false full true "--testmon-noselect $(cfg_args)" \
  "testmon: recording run, whole suite; $LC_NOTE"
assert_no_always_run E3
teardown_sandbox

# E4 a full run and a stale record run the files once, in the suite
setup_sandbox
decide_ws
run_decide MODE=full 'REASON=push runs the whole suite' "ALWAYS_RUN_FILES=$AR_FILES"
assert_decision E4 false full false "" "testmon: whole suite — push runs the whole suite"
assert_no_always_run E4
teardown_sandbox
setup_sandbox
decide_ws touch .testmondata
run_decide MODE=select "MATCHED=${DPFX}20261207-1-1" "ALWAYS_RUN_FILES=$AR_FILES"
assert_decision E4b false full false "" \
  "testmon: whole suite — record from 20261207 is 9 days old (limit 8)"
assert_no_always_run E4b
teardown_sandbox

# E5 no always-run files: a selected run is as before, with both outputs empty
setup_sandbox
decide_ws touch .testmondata
run_decide MODE=select "MATCHED=${DPFX}20261208-1-1" ALWAYS_RUN_FILES=
assert_decision E5 true partial true "--testmon-forceselect $(cfg_args)" \
  "testmon: selected run, record from 20261208 (8 days old); $LC_NOTE"
assert_no_always_run E5
teardown_sandbox

# U1 an unknown subcommand is refused with the usage line
setup_sandbox
run_capture bash "$SCRIPT" bogus
assert_eq 1 "$RC" "U1 exit"
assert_contains "$OUT" "::error::usage: testmon.sh <plan|decide>" "U1 usage"
teardown_sandbox

# run_pytest_step TESTMON_ARGS [ALWAYS_RUN_ARGS ALWAYS_RUN_PATHS]: the extracted pytest step,
# with the caller's pytest-args fixed to `-m "not slow" -rA`, runs against a stub pytest that
# appends one line per call with each argument in brackets (an empty argument shows as []).
# The sandbox carries the shared scripts under $RUNNER_TEMP/kayghd-ci, where the step looks.
run_pytest_step() {
  local step="$SANDBOX/pytest-step.sh"
  extract_run "$REPO_DIR/.github/workflows/python-test.yml" pytest "$step" || fail "extract pytest"
  # shellcheck disable=SC2016  # the single-quoted sed pattern is literal on purpose
  sed -i 's|\${{ inputs.pytest-args }}|-m "not slow" -rA|g' "$step"
  mkdir -p .venv/bin "$RUNNER_TEMP/kayghd-ci/.github"
  ln -s "$REPO_DIR/.github/scripts" "$RUNNER_TEMP/kayghd-ci/.github/scripts"
  cat >.venv/bin/pytest <<'STUB'
#!/bin/sh
printf '[%s]' "$@" >>"$SANDBOX/pytest-args.log"
echo >>"$SANDBOX/pytest-args.log"
STUB
  chmod +x .venv/bin/pytest
  run_capture env GPU_LOCK=false COVERAGE=false SANDBOX="$SANDBOX" \
    TESTMON_ARGS="$1" ALWAYS_RUN_ARGS="${2:-}" ALWAYS_RUN_PATHS="${3:-}" bash --noprofile --norc -eo pipefail "$step"
}

# S1 no testmon arguments: pytest gets the caller's arguments alone
setup_sandbox
run_pytest_step ""
assert_eq 0 "$RC" "S1 exit"
assert_eq '[-m][not slow][-rA]' "$(cat "$SANDBOX/pytest-args.log")" "S1 pytest argv"
teardown_sandbox

# S2 selection arguments land before the caller's, as separate words
setup_sandbox
run_pytest_step "--testmon-forceselect --cov-config=/tmp/rt/kayghd-testmon/coverage.toml --cov-fail-under=0"
assert_eq 0 "$RC" "S2 exit"
assert_eq '[--testmon-forceselect][--cov-config=/tmp/rt/kayghd-testmon/coverage.toml][--cov-fail-under=0][-m][not slow][-rA]' \
  "$(cat "$SANDBOX/pytest-args.log")" "S2 pytest argv"
teardown_sandbox

# S-space a RUNNER_TEMP with a space in it: the always-run pass still finds its script
setup_sandbox
export RUNNER_TEMP="$SANDBOX/runner temp"
mkdir -p "$RUNNER_TEMP"
run_pytest_step "--testmon-forceselect --ignore=tests/test_g.py" "--no-testmon" "tests/test_g.py"
assert_eq 0 "$RC" "S-space exit"
assert_eq '[--testmon-forceselect][--ignore=tests/test_g.py][-m][not slow][-rA]
[--no-testmon][-m][not slow][-rA][tests/test_g.py]' \
  "$(cat "$SANDBOX/pytest-args.log")" "S-space pytest argv"
teardown_sandbox

# S3 always-run files: the selection runs, then the always-run files without testmon
setup_sandbox
run_pytest_step "--testmon-forceselect --ignore=tests/test_g.py" "--no-testmon" "tests/test_g.py"
assert_eq 0 "$RC" "S3 exit"
assert_eq '[--testmon-forceselect][--ignore=tests/test_g.py][-m][not slow][-rA]
[--no-testmon][-m][not slow][-rA][tests/test_g.py]' \
  "$(cat "$SANDBOX/pytest-args.log")" "S3 pytest argv"
teardown_sandbox

# run_lcc [VAR=VAL...]: line-coverage-config.py on ws/pyproject.toml, writing
# $SANDBOX/out/coverage.toml, with each VAR=VAL in its environment.
run_lcc() {
  run_capture env "$@" python3 "$LCC" pyproject.toml "$SANDBOX/out/coverage.toml"
}

# mk_pkg DIR...: each DIR as a regular package with an empty __init__.py.
mk_pkg() {
  local dir
  for dir; do
    mkdir -p "$dir" && : >"$dir/__init__.py"
  done
}

# assert_out ID JSON: the out file parses to exactly the document JSON, key order ignored.
assert_out() {
  local want got
  want=$(python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1]), sort_keys=True))' "$2")
  got=$(python3 -c 'import json,sys,tomllib; print(json.dumps(tomllib.load(open(sys.argv[1],"rb")), sort_keys=True))' \
    "$SANDBOX/out/coverage.toml")
  assert_eq "$want" "$got" "$1 out file"
}

# assert_no_out ID: no out file was written.
assert_no_out() {
  [[ ! -e $SANDBOX/out/coverage.toml ]] || fail "$1 out file written"
}

# assert_roundtrip ID: the out file is exactly {"tool": {"coverage": X}}, X being the input's
# tool.coverage with run.branch false.
assert_roundtrip() {
  python3 - "$SANDBOX/ws/pyproject.toml" "$SANDBOX/out/coverage.toml" <<'PY' ||
import json
import sys
import tomllib

with open(sys.argv[1], "rb") as f:
    want = tomllib.load(f).get("tool", {}).get("coverage", {})
want.setdefault("run", {})["branch"] = False
with open(sys.argv[2], "rb") as f:
    got = tomllib.load(f)
canon = lambda v: json.dumps(v, sort_keys=True)
sys.exit(canon(got) != canon({"tool": {"coverage": want}}))
PY
    fail "$1 does not round-trip"
}

# C1 marginalia's shape: the package source is named by its directory
setup_sandbox
cat >pyproject.toml <<'EOF'
[tool.coverage.run]
source = ["marginalia"]
branch = true

[tool.coverage.report]
fail_under = 96.5
precision = 2
include_namespace_packages = true
EOF
mk_pkg src/marginalia
S=$SANDBOX/ws/src
run_lcc "PYTHONPATH=$S"
assert_eq 0 "$RC" "C1 exit"
assert_out C1 '{"tool": {"coverage": {"run": {"source": ["src/marginalia"], "branch": false},
  "report": {"fail_under": 96.5, "precision": 2, "include_namespace_packages": true}}}}'
assert_eq 96.5 "$(python3 -c 'import tomllib,sys; print(tomllib.load(open(sys.argv[1],"rb"))["tool"]["coverage"]["report"]["fail_under"])' "$SANDBOX/out/coverage.toml")" "C1 fail_under"
teardown_sandbox

# C2 parsim's shape: the package source is named by its directory, other keys kept
setup_sandbox
cat >pyproject.toml <<'EOF'
[tool.coverage.run]
source = ["parsim"]
branch = true
parallel = true
patch = ["subprocess"]

[tool.coverage.report]
fail_under = 90
precision = 2
include_namespace_packages = true
EOF
mk_pkg src/parsim
S=$SANDBOX/ws/src
run_lcc "PYTHONPATH=$S"
assert_eq 0 "$RC" "C2 exit"
assert_out C2 '{"tool": {"coverage": {
  "run": {"source": ["src/parsim"], "branch": false, "parallel": true, "patch": ["subprocess"]},
  "report": {"fail_under": 90, "precision": 2, "include_namespace_packages": true}}}}'
teardown_sandbox

# C3 governalia's shape
setup_sandbox
cat >pyproject.toml <<'EOF'
[tool.coverage.run]
source = ["src/governalia"]
branch = true

[tool.coverage.report]
fail_under = 95
precision = 2
EOF
mkdir -p src/governalia
run_lcc
assert_eq 0 "$RC" "C3 exit"
assert_roundtrip C3
assert_contains "$(cat "$SANDBOX/out/coverage.toml")" '"source" = ["src/governalia"]' "C3 source"
teardown_sandbox

# C4 every value type the emitter handles
setup_sandbox
cat >pyproject.toml <<'EOF'
[tool.coverage.run]
source = ["pkg"]
branch = true
sigterm = true
data-file = ".cov"

[tool.coverage.paths]
src = ["src/", "/ci/*/src/"]

[tool.coverage.report]
exclude_also = [
  'if TYPE_CHECKING:',
  '\.\.\.$',
  'raise NotImplementedError\("x"\)',
  "pragma: no cover 🙈",
  "del\u007fchar",
]
fail_under = 96.5
ratio = 1e-3

[tool.coverage.some_plugin.nested]
opt = "v"
items = [{a = 1, b = "x"}, {a = 2, b = "y"}]
EOF
mkdir pkg
run_lcc
assert_eq 0 "$RC" "C4 exit"
assert_roundtrip C4
teardown_sandbox

# C5 no [tool.coverage]: the out file is run.branch = false alone
setup_sandbox
printf '[project]\nname = "x"\n' >pyproject.toml
run_lcc
assert_eq 0 "$RC" "C5 exit"
assert_roundtrip C5
assert_eq '{"tool": {"coverage": {"run": {"branch": false}}}}' \
  "$(python3 -c 'import tomllib,sys,json; print(json.dumps(tomllib.load(open(sys.argv[1],"rb"))))' "$SANDBOX/out/coverage.toml")" "C5 content"
teardown_sandbox

# C6 run.branch already false
setup_sandbox
printf '[tool.coverage.run]\nbranch = false\nsource = ["a"]\n' >pyproject.toml
mkdir a
run_lcc
assert_eq 0 "$RC" "C6 exit"
assert_roundtrip C6
teardown_sandbox

# C7 a TOML date value is refused with its key named
setup_sandbox
printf '[tool.coverage.report]\nx = 2026-01-01\n' >pyproject.toml
run_lcc
assert_eq 1 "$RC" "C7 exit"
assert_eq "report.x: unsupported value type date" "$OUT" "C7 stderr"
[[ ! -e $SANDBOX/out/coverage.toml ]] || fail "C7 out file written"
teardown_sandbox

# C8 a .coveragerc.toml beside pyproject is refused
setup_sandbox
printf '[tool.coverage.run]\nbranch = true\n' >pyproject.toml
: >.coveragerc.toml
run_lcc
assert_eq 1 "$RC" "C8 exit"
assert_contains "$OUT" ".coveragerc.toml" "C8 stderr"
[[ ! -e $SANDBOX/out/coverage.toml ]] || fail "C8 out file written"
teardown_sandbox

# C9 a tox.ini with no coverage: section is not refused
setup_sandbox
printf '[tool.coverage.run]\nbranch = true\n' >pyproject.toml
printf '[testenv]\ncommands = pytest\n' >tox.ini
run_lcc
assert_eq 0 "$RC" "C9 exit"
assert_roundtrip C9
teardown_sandbox

# C10 no pyproject.toml
setup_sandbox
run_lcc
assert_eq 1 "$RC" "C10 exit"
assert_contains "$OUT" "pyproject.toml" "C10 stderr"
[[ ! -e $SANDBOX/out/coverage.toml ]] || fail "C10 out file written"
teardown_sandbox

# C11 an unterminated header is one line, no traceback
setup_sandbox
printf '[tool.coverage.run\nbranch = true\n' >pyproject.toml
run_lcc
assert_eq 1 "$RC" "C11 exit"
assert_contains "$OUT" "pyproject.toml" "C11 stderr"
assert_not_contains "$OUT" "Traceback" "C11 traceback"
assert_eq 1 "$(wc -l <<<"$OUT")" "C11 line count"
teardown_sandbox

# C12 table names with a dot and with a space
setup_sandbox
cat >pyproject.toml <<'EOF'
[tool.coverage."my.plugin"]
opt = "a b"

[tool.coverage."two words"]
x = 1
EOF
run_lcc
assert_eq 0 "$RC" "C12 exit"
assert_roundtrip C12
teardown_sandbox

# C13 a tox.ini [coverage:report] section is refused
setup_sandbox
printf '[tool.coverage.run]\nbranch = true\n' >pyproject.toml
printf '[coverage:report]\nfail_under = 90\n' >tox.ini
run_lcc
assert_eq 1 "$RC" "C13 exit"
assert_contains "$OUT" "tox.ini" "C13 stderr"
[[ ! -e $SANDBOX/out/coverage.toml ]] || fail "C13 out file written"
teardown_sandbox

# C14 wrong argument count
setup_sandbox
run_capture python3 "$LCC" pyproject.toml
assert_eq 1 "$RC" "C14 exit"
assert_eq "usage: line-coverage-config.py <pyproject.toml> <out.toml>" "$OUT" "C14 usage"
teardown_sandbox

# run_mutant OLD NEW: runs a copy of line-coverage-config.py with OLD replaced by NEW (a
# deliberately broken emitter) on ws/pyproject.toml; fails when OLD is not in the script.
run_mutant() {
  python3 - "$LCC" "$SANDBOX/mutant.py" "$1" "$2" <<'PY' || fail "mutant: [$1] not in script"
import sys

src, dest, old, new = sys.argv[1:5]
text = open(src).read()
if old not in text:
    sys.exit(1)
open(dest, "w").write(text.replace(old, new))
PY
  run_capture python3 "$SANDBOX/mutant.py" pyproject.toml "$SANDBOX/out/coverage.toml"
}

# C15 a .coveragerc beside pyproject is refused
setup_sandbox
printf '[tool.coverage.run]\nbranch = true\n' >pyproject.toml
: >.coveragerc
run_lcc
assert_eq 1 "$RC" "C15 exit"
assert_eq ".coveragerc exists" "$OUT" "C15 stderr"
[[ ! -e $SANDBOX/out/coverage.toml ]] || fail "C15 out file written"
teardown_sandbox

# C16 a setup.cfg [coverage:run] section is refused
setup_sandbox
printf '[tool.coverage.run]\nbranch = true\n' >pyproject.toml
printf '[coverage:run]\nbranch = True\n' >setup.cfg
run_lcc
assert_eq 1 "$RC" "C16 exit"
assert_eq "setup.cfg has a [coverage:run] section" "$OUT" "C16 stderr"
[[ ! -e $SANDBOX/out/coverage.toml ]] || fail "C16 out file written"
teardown_sandbox

# C17 an unreadable tox.ini and an unreadable setup.cfg are refused by name
for f in tox.ini setup.cfg; do
  setup_sandbox
  printf '[tool.coverage.run]\nbranch = true\n' >pyproject.toml
  printf 'no section header\n' >"$f"
  run_lcc
  assert_eq 1 "$RC" "C17 $f exit"
  assert_contains "$OUT" "cannot read $f" "C17 $f stderr"
  assert_eq 1 "$(wc -l <<<"$OUT")" "C17 $f line count"
  [[ ! -e $SANDBOX/out/coverage.toml ]] || fail "C17 $f out file written"
  teardown_sandbox
done

# C18 the round-trip compare is type-strict: a bool emitted as 1 is refused
setup_sandbox
printf '[tool.coverage.report]\nskip_covered = true\n' >pyproject.toml
run_mutant 'return "true" if value else "false"' 'return "1" if value else "0"'
assert_eq 1 "$RC" "C18 exit"
assert_eq "derived config does not round-trip" "$OUT" "C18 stderr"
teardown_sandbox

# C19 an int emitted as a float is refused
setup_sandbox
printf '[tool.coverage.report]\nprecision = 2\n' >pyproject.toml
run_mutant 'return repr(value)' 'return repr(float(value))'
assert_eq 1 "$RC" "C19 exit"
assert_eq "derived config does not round-trip" "$OUT" "C19 stderr"
teardown_sandbox

# C20 text that does not parse back is one refusal line, not a traceback
setup_sandbox
printf '[tool.coverage.report]\nx = "a\\u007fb"\n' >pyproject.toml
run_mutant '.replace("\x7f", "\\u007f")' ''
assert_eq 1 "$RC" "C20 exit"
assert_eq "derived config does not round-trip" "$OUT" "C20 stderr"
teardown_sandbox

# C21 a non-table `tool` is one refusal line
setup_sandbox
printf 'tool = 1\n' >pyproject.toml
run_lcc
assert_eq 1 "$RC" "C21 exit"
assert_eq "tool is not a table" "$OUT" "C21 stderr"
[[ ! -e $SANDBOX/out/coverage.toml ]] || fail "C21 out file written"
teardown_sandbox

# assert_refusal ID MESSAGE: exit 1, exactly MESSAGE on stderr, no out file.
assert_refusal() {
  assert_eq 1 "$RC" "$1 exit"
  assert_eq "$2" "$OUT" "$1 stderr"
  assert_no_out "$1"
}

# assert_outside_refusal ID ENTRY KIND PATH: exit 1, one line `run.source: ENTRY resolves to
# <realpath>, KIND (install the project editable)` whose realpath contains PATH, no out file.
assert_outside_refusal() {
  assert_eq 1 "$RC" "$1 exit"
  [[ $OUT == "run.source: $2 resolves to "*", $3 (install the project editable)" ]] ||
    fail "$1 stderr: [$OUT]"
  assert_contains "$OUT" "$4" "$1 resolved path"
  assert_eq 1 "$(wc -l <<<"$OUT")" "$1 line count"
  assert_no_out "$1"
}

# C22 penstock's shape: two packages and a directory, in their positions
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["penstock", "_penstock_render", "scripts/dask_worker"]\nbranch = true\n' \
  >pyproject.toml
mk_pkg src/penstock src/_penstock_render
mkdir -p scripts/dask_worker
run_lcc "PYTHONPATH=$S"
assert_eq 0 "$RC" "C22 exit"
assert_out C22 '{"tool": {"coverage": {"run": {"source": ["src/penstock", "src/_penstock_render",
  "scripts/dask_worker"], "branch": false}}}}'
teardown_sandbox

# C23 flat layout: a package at the workspace top is a directory and stays as it is
setup_sandbox
printf '[tool.coverage.run]\nsource = ["pkg"]\nbranch = true\n' >pyproject.toml
mk_pkg pkg
run_lcc
assert_eq 0 "$RC" "C23 exit"
assert_out C23 '{"tool": {"coverage": {"run": {"source": ["pkg"], "branch": false}}}}'
teardown_sandbox

# C24 a name that does not import is refused
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["kayghd_absent_pkg"]\nbranch = true\n' >pyproject.toml
run_lcc "PYTHONPATH=$S"
assert_refusal C24 \
  "run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)"
teardown_sandbox

# C27 a namespace package is named by every portion, in import order
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["ns"]\nbranch = true\n' >pyproject.toml
mkdir -p src/ns lib2/ns
: >src/ns/a.py
: >lib2/ns/b.py
run_lcc "PYTHONPATH=$S:$SANDBOX/ws/lib2"
assert_eq 0 "$RC" "C27 exit"
assert_out C27 '{"tool": {"coverage": {"run": {"source": ["src/ns", "lib2/ns"], "branch": false}}}}'
teardown_sandbox

# C28 a top-level module in the workspace stays as it is
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["single"]\nbranch = true\n' >pyproject.toml
mkdir -p src
: >src/single.py
run_lcc "PYTHONPATH=$S"
assert_eq 0 "$RC" "C28 exit"
assert_out C28 '{"tool": {"coverage": {"run": {"source": ["single"], "branch": false}}}}'
teardown_sandbox

# C29 a dotted module is refused
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["rp.mod"]\nbranch = true\n' >pyproject.toml
mk_pkg src/rp
: >src/rp/mod.py
run_lcc "PYTHONPATH=$S"
assert_refusal C29 "run.source: rp.mod is a submodule, which testmon runs cannot measure by name"
teardown_sandbox

# C30 a package outside the workspace is refused
setup_sandbox
printf '[tool.coverage.run]\nsource = ["extpkg"]\nbranch = true\n' >pyproject.toml
mk_pkg "$SANDBOX/outside/extpkg"
run_lcc "PYTHONPATH=$SANDBOX/outside"
assert_outside_refusal C30 extpkg "outside the workspace" /outside/extpkg
teardown_sandbox

# C33 a workspace reached through a symlink still names the package relative to it
setup_sandbox
printf '[tool.coverage.run]\nsource = ["pkg"]\nbranch = true\n' >pyproject.toml
mk_pkg src/pkg
ln -s "$SANDBOX/ws" "$SANDBOX/wslink"
cd "$SANDBOX/wslink" || exit 1
run_lcc "PYTHONPATH=$SANDBOX/wslink/src"
assert_eq 0 "$RC" "C33 exit"
assert_out C33 '{"tool": {"coverage": {"run": {"source": ["src/pkg"], "branch": false}}}}'
teardown_sandbox

# C34 a non-string entry, and a source that is not an array
setup_sandbox
printf '[tool.coverage.run]\nsource = [1]\nbranch = true\n' >pyproject.toml
run_lcc
assert_refusal "C34 entry" "run.source: 1 is not a string"
printf '[tool.coverage.run]\nsource = "pkg"\nbranch = true\n' >pyproject.toml
run_lcc
assert_refusal "C34 array" "run.source is not an array"
teardown_sandbox

# C35 an entry with $ is refused before it is resolved
setup_sandbox
# shellcheck disable=SC2016  # a literal $ is the input under test
printf '[tool.coverage.run]\nsource = ["$SRC/pkg"]\nbranch = true\n' >pyproject.toml
run_lcc
# shellcheck disable=SC2016  # a literal $ is the input under test
assert_refusal C35 'run.source: $SRC/pkg contains $, which coverage expands from the environment'
teardown_sandbox

# C36 a built-in module has no source file
setup_sandbox
printf '[tool.coverage.run]\nsource = ["sys"]\nbranch = true\n' >pyproject.toml
run_lcc
assert_refusal C36 "run.source: sys has no source file"
teardown_sandbox

# C38 a rewritten path with $ is refused, naming that path
setup_sandbox
printf '[tool.coverage.run]\nsource = ["pkg"]\nbranch = true\n' >pyproject.toml
# shellcheck disable=SC2016  # a literal $ is the input under test
mk_pkg 'd$x/pkg'
run_lcc "PYTHONPATH=$SANDBOX/ws/d\$x"
# shellcheck disable=SC2016  # a literal $ is the input under test
assert_refusal C38 \
  'run.source: pkg resolves to d$x/pkg, which contains $, which coverage expands from the environment'
teardown_sandbox

# C39 a package in a sibling directory of the workspace is outside it
setup_sandbox
printf '[tool.coverage.run]\nsource = ["sibpkg"]\nbranch = true\n' >pyproject.toml
mk_pkg "$SANDBOX/ws2/sibpkg"
run_lcc "PYTHONPATH=$SANDBOX/ws2"
assert_outside_refusal C39 sibpkg "outside the workspace" /ws2/sibpkg
teardown_sandbox

# C40 a package reached through a symlink in the workspace is judged by its real path
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["lnpkg"]\nbranch = true\n' >pyproject.toml
mk_pkg "$SANDBOX/outside/lnpkg"
mkdir src && ln -s "$SANDBOX/outside/lnpkg" src/lnpkg
run_lcc "PYTHONPATH=$S"
assert_outside_refusal C40 lnpkg "outside the workspace" /outside/lnpkg
teardown_sandbox

# C41 an empty source stays empty
setup_sandbox
printf '[tool.coverage.run]\nsource = []\nbranch = true\n' >pyproject.toml
run_lcc
assert_eq 0 "$RC" "C41 exit"
assert_roundtrip C41
teardown_sandbox

# C43 a flat-layout module of a project that is not installed does not import
setup_sandbox
printf '[tool.coverage.run]\nsource = ["mod"]\nbranch = true\n' >pyproject.toml
: >mod.py
run_lcc
assert_refusal C43 "run.source: mod is not importable from the job venv (install the project editable)"
teardown_sandbox

# C44 a workspace venv: an editable-style install is rewritten, an installed copy is refused
setup_sandbox
python3 -m venv --without-pip .venv
PURELIB=$(.venv/bin/python -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])')
mk_pkg "$PURELIB/vpkg" src/epkg
printf '%s\n' "$SANDBOX/ws/src" >"$PURELIB/kayghd-test.pth"
printf '[tool.coverage.run]\nsource = ["epkg"]\nbranch = true\n' >pyproject.toml
run_capture .venv/bin/python "$LCC" pyproject.toml "$SANDBOX/out/coverage.toml"
assert_eq 0 "$RC" "C44 (a) exit"
assert_out "C44 (a)" '{"tool": {"coverage": {"run": {"source": ["src/epkg"], "branch": false}}}}'
rm -rf "$SANDBOX/out"
printf '[tool.coverage.run]\nsource = ["vpkg"]\nbranch = true\n' >pyproject.toml
run_capture .venv/bin/python "$LCC" pyproject.toml "$SANDBOX/out/coverage.toml"
assert_outside_refusal "C44 (b)" vpkg "an installed copy in the job venv" /.venv/lib/
teardown_sandbox

# C45 a package whose directory is the workspace itself is outside it, not rewritten to .
setup_sandbox
printf '[tool.coverage.run]\nsource = ["ws"]\nbranch = true\n' >pyproject.toml
: >__init__.py
run_lcc "PYTHONPATH=$SANDBOX"
assert_outside_refusal C45 ws "outside the workspace" /ws
teardown_sandbox

# C25 a parent package that raises on import gives a one-line refusal, not a traceback
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["boom.child"]\nbranch = true\n' >pyproject.toml
mk_pkg src/boom/child
printf 'raise RuntimeError("needs a GPU")\n' >src/boom/__init__.py
run_lcc "PYTHONPATH=$S"
assert_refusal C25 "run.source: cannot resolve boom.child: RuntimeError: needs a GPU"
assert_not_contains "$OUT" Traceback "C25 no traceback"
assert_eq 1 "$(wc -l <<<"$OUT")" "C25 line count"
teardown_sandbox

# C25b a parent package that calls sys.exit is refused, and its output is not seen
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["ex.child"]\nbranch = true\n' >pyproject.toml
mk_pkg src/ex/child
printf 'import sys; sys.stderr.write("bye\\n"); sys.exit(3)\n' >src/ex/__init__.py
run_lcc "PYTHONPATH=$S"
assert_refusal C25b "run.source: cannot resolve ex.child: SystemExit: 3"
teardown_sandbox

# C25c what a parent package writes on import, buffered or not, does not reach the output
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["noisy.child", "kayghd_absent_pkg"]\nbranch = true\n' \
  >pyproject.toml
mk_pkg src/noisy/child
cat >src/noisy/__init__.py <<'EOF'
import logging, os, sys
print("out noise")
sys.stderr.write("err noise\n")
os.write(2, b"fd2 noise\n")
logging.warning("log noise")
sys.stderr.write("partial err")
EOF
run_lcc "PYTHONPATH=$S"
assert_refusal C25c \
  "run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)"
teardown_sandbox

# C25d a parent package that replaces sys.stdout does not silence the script
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["so.child", "kayghd_absent_pkg"]\nbranch = true\n' \
  >pyproject.toml
mk_pkg src/so/child
printf 'import sys; print("out noise"); sys.stdout = None\n' >src/so/__init__.py
run_lcc "PYTHONPATH=$S"
assert_refusal C25d \
  "run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)"
teardown_sandbox

# C25e a parent package that replaces sys.stderr and then raises still gives the refusal
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["se.child"]\nbranch = true\n' >pyproject.toml
mk_pkg src/se/child
printf 'import io, sys; sys.stderr = io.StringIO(); raise RuntimeError("needs a GPU")\n' \
  >src/se/__init__.py
run_lcc "PYTHONPATH=$S"
assert_refusal C25e "run.source: cannot resolve se.child: RuntimeError: needs a GPU"
teardown_sandbox

# C25f a parent package that closes sys.stdout does not silence the script
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["sc.child", "kayghd_absent_pkg"]\nbranch = true\n' \
  >pyproject.toml
mk_pkg src/sc/child
printf 'import sys; print("out noise"); sys.stdout.close()\n' >src/sc/__init__.py
run_lcc "PYTHONPATH=$S"
assert_refusal C25f \
  "run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)"
teardown_sandbox

# C25g a parent package that closes sys.stderr does not silence the script
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["sg.child", "kayghd_absent_pkg"]\nbranch = true\n' \
  >pyproject.toml
mk_pkg src/sg/child
printf 'import sys; sys.stderr.write("partial err"); sys.stderr.close()\n' >src/sg/__init__.py
run_lcc "PYTHONPATH=$S"
assert_refusal C25g \
  "run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)"
teardown_sandbox

# C26 a dotted package is named by its directory, and its parent's import writes no bytecode
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource = ["rp.sub"]\nbranch = true\n' >pyproject.toml
mk_pkg src/rp src/rp/sub
run_lcc "PYTHONPATH=$S"
assert_eq 0 "$RC" "C26 exit"
assert_out C26 '{"tool": {"coverage": {"run": {"source": ["src/rp/sub"], "branch": false}}}}'
[[ ! -e src/rp/__pycache__ ]] || fail "C26 src/rp/__pycache__ written"
teardown_sandbox

# C31 source_pkgs entries move into source, after its own entries; other keys stay
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource_pkgs = ["pkg"]\nsource = ["scripts/w"]\nsource_dirs = ["lib"]\ninclude = ["src/*"]\nbranch = true\n' >pyproject.toml
mk_pkg src/pkg
mkdir -p scripts/w lib
run_lcc "PYTHONPATH=$S"
assert_eq 0 "$RC" "C31 exit"
assert_out C31 '{"tool": {"coverage": {"run": {"source": ["scripts/w", "src/pkg"], "source_dirs": ["lib"], "include": ["src/*"], "branch": false}}}}'
teardown_sandbox

# C32 a top-level module stays in source_pkgs; a package moves into a new source
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource_pkgs = ["pkg", "single"]\nbranch = true\n' >pyproject.toml
mk_pkg src/pkg
: >src/single.py
run_lcc "PYTHONPATH=$S"
assert_eq 0 "$RC" "C32 exit"
assert_out C32 '{"tool": {"coverage": {"run": {"source_pkgs": ["single"], "source": ["src/pkg"], "branch": false}}}}'
teardown_sandbox

# C37 a source_pkgs entry that is not importable is refused under its own key
setup_sandbox
printf '[tool.coverage.run]\nsource_pkgs = ["kayghd_absent_pkg"]\nbranch = true\n' >pyproject.toml
run_lcc
assert_refusal C37 \
  "run.source_pkgs: kayghd_absent_pkg is not importable from the job venv (install the project editable)"
teardown_sandbox

# C42 a source_pkgs entry that is only a directory is not importable: no directory shortcut
setup_sandbox
printf '[tool.coverage.run]\nsource_pkgs = ["scripts/w"]\nbranch = true\n' >pyproject.toml
mkdir -p scripts/w
run_lcc
assert_refusal C42 \
  "run.source_pkgs: scripts/w is not importable from the job venv (install the project editable)"
teardown_sandbox

# C46 a source_pkgs package writes no bytecode while resolved
setup_sandbox
S=$SANDBOX/ws/src
printf '[tool.coverage.run]\nsource_pkgs = ["rp.sub"]\nbranch = true\n' >pyproject.toml
mk_pkg src/rp src/rp/sub
run_lcc "PYTHONPATH=$S"
assert_eq 0 "$RC" "C46 exit"
assert_out C46 '{"tool": {"coverage": {"run": {"source": ["src/rp/sub"], "branch": false}}}}'
[[ ! -e src/rp/__pycache__ ]] || fail "C46 src/rp/__pycache__ written"
teardown_sandbox

# C47 a top-level module outside the workspace is refused
setup_sandbox
printf '[tool.coverage.run]\nsource = ["extmod"]\nbranch = true\n' >pyproject.toml
mkdir -p "$SANDBOX/outside" && : >"$SANDBOX/outside/extmod.py"
run_lcc "PYTHONPATH=$SANDBOX/outside"
assert_outside_refusal C47 extmod "outside the workspace" /outside/extmod.py
teardown_sandbox

# C48 a path entry that is not a directory is refused as neither a directory nor a name
setup_sandbox
printf '[tool.coverage.run]\nsource = ["src/gone"]\nbranch = true\n' >pyproject.toml
run_lcc
assert_refusal C48 "run.source: src/gone is neither a directory nor an importable name"
teardown_sandbox

finish
