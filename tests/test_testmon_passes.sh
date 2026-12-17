#!/usr/bin/env bash
# testmon-passes.sh: runs the testmon selection pass, then the always-run pass, against a stub
# .venv/bin/pytest that logs each call's argv, and checks the argv order, the exit rule, the
# usage refusal, the signal forward and that stdin reaches the first pass.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$REPO_DIR/.github/scripts/testmon-passes.sh"
COMMON_ARGV=(3 --cov --cov-report=json:coverage.json --cov-report=term-missing:skip-covered
  -m 'not slow' -rA)
COV='[--cov][--cov-report=json:coverage.json][--cov-report=term-missing:skip-covered]'
LINE1="${COV}[--testmon-forceselect][--ignore=tests/test_g.py][-m][not slow][-rA]"
LINE2="${COV}[--no-testmon][--cov-append][-m][not slow][-rA][tests/test_g.py]"
USAGE='::error::usage: testmon-passes.sh <n> <n coverage words> <pytest args...>'

# mk_pytest_stub: .venv/bin/pytest in cwd. Call k (the line count of $SANDBOX/calls plus 1)
# appends its argv as [word]... to $SANDBOX/calls and exits FAKE_RC_<k> (default 0). With
# FAKE_STDIN=1 it appends its stdin to $SANDBOX/stdin. With FAKE_SLEEP=1 it traps TERM (touch
# $SANDBOX/got-term, kill its sleep, exit 143), writes its pid to $SANDBOX/pid and waits on a
# background `sleep 30`, so the trap runs as soon as TERM arrives.
mk_pytest_stub() {
  mkdir -p .venv/bin
  cat >.venv/bin/pytest <<STUB
#!/usr/bin/env bash
k=\$(( \$(cat "$SANDBOX/calls" 2>/dev/null | wc -l) + 1 ))
{ printf '[%s]' "\$@"; printf '\n'; } >>"$SANDBOX/calls"
if [[ "\${FAKE_STDIN:-}" == 1 ]]; then
  cat >>"$SANDBOX/stdin"
fi
if [[ "\${FAKE_SLEEP:-}" == 1 ]]; then
  sp=
  trap 'touch "$SANDBOX/got-term"; [[ -n \$sp ]] && kill "\$sp" 2>/dev/null; exit 143' TERM
  echo "\$\$" >"$SANDBOX/pid"
  sleep 30 &
  sp=\$!
  wait
fi
rc_var=FAKE_RC_\$k
exit "\${!rc_var:-0}"
STUB
  chmod +x .venv/bin/pytest
}

# passes_cmd [VAR=VAL...] [-- ARG...]: sets CMD to the script's command line with the common
# environment; each VAR=VAL before `--` overrides it, the words after `--` replace the common
# argv (no `--`: COMMON_ARGV).
passes_cmd() {
  local envs=()
  while (($# > 0)) && [[ "$1" != -- ]]; do
    envs+=("$1")
    shift
  done
  local argv=("${COMMON_ARGV[@]}")
  if (($# > 0)); then
    shift
    argv=("$@")
  fi
  CMD=(env ALWAYS_RUN_PATHS=tests/test_g.py 'ALWAYS_RUN_ARGS=--no-testmon --cov-append'
    'TESTMON_ARGS=--testmon-forceselect --ignore=tests/test_g.py' "${envs[@]}"
    bash "$SCRIPT" "${argv[@]}")
}

# run_passes [VAR=VAL...] [-- ARG...]: runs passes_cmd's command line; sets $OUT and $RC.
run_passes() {
  passes_cmd "$@"
  run_capture "${CMD[@]}"
}

# calls: the stub's call log, empty when it was never called.
calls() {
  cat "$SANDBOX/calls" 2>/dev/null
}

# call_count: the number of stub calls.
call_count() {
  calls | wc -l | tr -d ' '
}

# signal_case ID SIGNAL PREFIX...: starts the script in the background (behind PREFIX words,
# when given) with FAKE_SLEEP=1, sends SIGNAL to it once the stub wrote $SANDBOX/pid (at most
# 10 s), and sets $RC to the script's exit status and $OUT to its output.
signal_case() {
  local id=$1 sig=$2 bg i
  shift 2
  passes_cmd FAKE_SLEEP=1
  "$@" "${CMD[@]}" >"$SANDBOX/out" 2>&1 &
  bg=$!
  for ((i = 0; i < 100; i++)); do
    [[ -s "$SANDBOX/pid" ]] && break
    sleep 0.1
  done
  [[ -s "$SANDBOX/pid" ]] || fail "$id: no pid file after 10 s"
  kill -"$sig" "$bg" 2>/dev/null
  wait "$bg"
  RC=$?
  OUT=$(cat "$SANDBOX/out")
}

# R1: both passes succeed; argv order, logged commands and the status line.
setup_sandbox
mk_pytest_stub
run_passes
assert_eq 0 "$RC" "R1 exit"
assert_eq "$LINE1"$'\n'"$LINE2" "$(calls)" "R1 calls"
assert_call_line "$OUT" 'testmon: pass 1: .venv/bin/pytest --cov --cov-report=json:coverage.json --cov-report=term-missing:skip-covered --testmon-forceselect --ignore=tests/test_g.py -m not\ slow -rA' "R1 pass 1 log"
assert_call_line "$OUT" 'testmon: pass 2: .venv/bin/pytest --cov --cov-report=json:coverage.json --cov-report=term-missing:skip-covered --no-testmon --cov-append -m not\ slow -rA tests/test_g.py' "R1 pass 2 log"
assert_call_line "$OUT" 'testmon: pass 1 exit 0, pass 2 exit 0' "R1 status line"
teardown_sandbox

# R2: pass 1 fails; pass 2 still runs; the script fails.
setup_sandbox
mk_pytest_stub
run_passes FAKE_RC_1=1
assert_eq 1 "$RC" "R2 exit"
assert_eq 2 "$(call_count)" "R2 calls"
teardown_sandbox

# R3: pass 2 fails.
setup_sandbox
mk_pytest_stub
run_passes FAKE_RC_2=1
assert_eq 1 "$RC" "R3 exit"
assert_eq 2 "$(call_count)" "R3 calls"
teardown_sandbox

# R4: pass 1 collected nothing; that counts as 0 and pass 2 decides.
setup_sandbox
mk_pytest_stub
run_passes FAKE_RC_1=5
assert_eq 0 "$RC" "R4 exit"
assert_contains "$OUT" 'pass 1 selected no tests' "R4 log"
assert_call_line "$OUT" 'testmon: pass 1 exit 5, pass 2 exit 0' "R4 status line"
teardown_sandbox

# R5: pass 2 collected nothing; that stays a failure.
setup_sandbox
mk_pytest_stub
run_passes FAKE_RC_2=5
assert_eq 5 "$RC" "R5 exit"
assert_contains "$OUT" '::error::testmon-always-run: the always-run pass collected no tests' "R5 error"
teardown_sandbox

# R5b: both passes collected nothing.
setup_sandbox
mk_pytest_stub
run_passes FAKE_RC_1=5 FAKE_RC_2=5
assert_eq 5 "$RC" "R5b exit"
assert_contains "$OUT" 'pass 1 selected no tests' "R5b pass 1 log"
assert_contains "$OUT" "::error::testmon-always-run: the always-run pass collected no tests; its files hold no test that the caller's -m and -k select" "R5b error"
assert_call_line "$OUT" 'testmon: pass 1 exit 5, pass 2 exit 5' "R5b status line"
teardown_sandbox

# R6: pass 1's failure outranks pass 2's.
setup_sandbox
mk_pytest_stub
run_passes FAKE_RC_1=2 FAKE_RC_2=1
assert_eq 2 "$RC" "R6 exit"
teardown_sandbox

# R7: no coverage words.
setup_sandbox
mk_pytest_stub
run_passes -- 0 -rA
assert_eq 0 "$RC" "R7 exit"
assert_eq '[--testmon-forceselect][--ignore=tests/test_g.py][-rA]' "$(calls | head -n 1)" "R7 call 1"
teardown_sandbox

# R8: usage refusals, no pytest call.
for r8 in 'x' 'neg' 'short' 'paths'; do
  setup_sandbox
  mk_pytest_stub
  case $r8 in
  x) run_passes -- x -rA ;;
  neg) run_passes -- -1 -rA ;;
  short) run_passes -- 4 --cov ;;
  paths) run_passes ALWAYS_RUN_PATHS= ;;
  esac
  assert_eq 1 "$RC" "R8 $r8 exit"
  assert_call_line "$OUT" "$USAGE" "R8 $r8 usage"
  [[ ! -e "$SANDBOX/calls" ]] || fail "R8 $r8: pytest was called"
  teardown_sandbox
done

# R9: TERM to the script is forwarded to the running pass; pass 2 never starts.
setup_sandbox
mk_pytest_stub
signal_case R9 TERM
assert_eq 143 "$RC" "R9 exit"
[[ -e "$SANDBOX/got-term" ]] || fail "R9: pytest got no TERM"
assert_eq 1 "$(call_count)" "R9 calls"
teardown_sandbox

# R9b: INT to the script (launched with INT at its default: a background job of a
# non-interactive shell starts with INT ignored) sends TERM to the running pass.
setup_sandbox
mk_pytest_stub
signal_case R9b INT env --default-signal=INT
assert_eq 130 "$RC" "R9b exit"
[[ -e "$SANDBOX/got-term" ]] || fail "R9b: pytest got no TERM"
assert_eq 1 "$(call_count)" "R9b calls"
teardown_sandbox

# R10: the script's stdin reaches pass 1.
setup_sandbox
mk_pytest_stub
run_passes FAKE_STDIN=1 <<<hello
assert_eq 0 "$RC" "R10 exit"
assert_eq hello "$(cat "$SANDBOX/stdin" 2>/dev/null)" "R10 stdin"
teardown_sandbox

finish
