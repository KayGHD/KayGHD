#!/usr/bin/env bash
# Runs a selected python-test.yml run's two pytest passes: the testmon selection, then the
# always-run files outside it.
#
#   testmon-passes.sh <n> <coverage word 1> ... <coverage word n> <caller pytest-args...>
#
# Reads TESTMON_ARGS, ALWAYS_RUN_ARGS and ALWAYS_RUN_PATHS from the environment, each split
# into words. Run from the workspace root; calls .venv/bin/pytest.
#
# Refuses, with a usage error and exit 1, an <n> that is not a whole number, fewer than <n>
# words after it, or an empty ALWAYS_RUN_PATHS.
#
# Pass 1: <coverage words> <TESTMON_ARGS> <caller words>. Pass 2, always run after pass 1:
# <coverage words> <ALWAYS_RUN_ARGS> <caller words> <ALWAYS_RUN_PATHS>, the paths last. Each
# pass's command is logged before it starts, each word shell-quoted.
#
# Exit status: pass 1's exit 5 (no tests collected) counts as 0, since its selection may
# legitimately be empty; pass 2's exit 5 stays a failure, with an error, since its files were
# named to run. The script exits with pass 1's status when that is non-zero, else with pass
# 2's, after logging both raw statuses.
#
# Each pass runs as a background job that keeps the script's stdin and default INT and QUIT
# handling. On TERM or INT the script sends TERM to the running pass, waits for it and exits
# 143 or 130 without starting pass 2.
set -euo pipefail

pid=

# shellcheck disable=SC2317,SC2329  # reached through the traps below
on_signal() {
  if [[ -n "$pid" ]]; then
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" || true
  fi
  exit "$1"
}

trap 'on_signal 143' TERM
trap 'on_signal 130' INT

usage() {
  echo "::error::usage: testmon-passes.sh <n> <n coverage words> <pytest args...>"
  exit 1
}

# run_pass K WORD...: logs and runs pass K with WORD... and sets rc to its exit status.
run_pass() {
  local k=$1
  shift
  printf 'testmon: pass %s: .venv/bin/pytest' "$k"
  if (($# > 0)); then
    printf ' %q' "$@"
  fi
  printf '\n'
  env --default-signal=INT,QUIT .venv/bin/pytest "$@" 0<&0 &
  pid=$!
  rc=0
  wait "$pid" || rc=$?
  pid=
}

[[ "${1-}" =~ ^[0-9]+$ ]] || usage
n=$((10#$1))
shift
(($# >= n)) || usage
[[ -n "${ALWAYS_RUN_PATHS:-}" ]] || usage

cov_words=("${@:1:n}")
caller_words=("${@:n+1}")
read -ra tm_words <<<"${TESTMON_ARGS:-}"
read -ra ar_args <<<"${ALWAYS_RUN_ARGS:-}"
read -ra ar_paths <<<"${ALWAYS_RUN_PATHS:-}"
((${#ar_paths[@]} > 0)) || usage

run_pass 1 "${cov_words[@]}" "${tm_words[@]}" "${caller_words[@]}"
rc1=$rc
eff1=$rc1
if ((rc1 == 5)); then
  echo "testmon: pass 1 selected no tests; the always-run pass decides"
  eff1=0
fi

run_pass 2 "${cov_words[@]}" "${ar_args[@]}" "${caller_words[@]}" "${ar_paths[@]}"
rc2=$rc
if ((rc2 == 5)); then
  echo "::error::testmon-always-run: the always-run pass collected no tests; its files hold no test that the caller's -m and -k select"
fi

echo "testmon: pass 1 exit $rc1, pass 2 exit $rc2"
if ((eff1 != 0)); then
  exit "$eff1"
fi
exit "$rc2"
