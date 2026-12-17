#!/usr/bin/env bash
# Decides how a python-test.yml run uses pytest-testmon.
#
#   testmon.sh <plan|decide>
#
# plan: from TESTMON, DATA_PATHS, INPUTS_JSON and the runner's GITHUB_EVENT_NAME, GITHUB_SHA,
# GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT, RUNNER_OS and RUNNER_ARCH, appends `mode`
# (record | select | full), `reason`, `prefix` and `key` to $GITHUB_OUTPUT in one write, as
# its last action. schedule and workflow_dispatch record; pull_request selects unless a
# changed file matches a data path or a built-in force-full pattern, or the changed files
# cannot be listed; every other event runs the whole suite. Refuses DATA_PATHS without
# TESTMON=true and a job venv without pytest-testmon. Run from the workspace root.
#
# decide: from MODE, REASON, PREFIX, MATCHED (the restored cache key, empty when none), COVERAGE
# and RUNNER_TEMP, appends `selected` (true only for a selected run), `selection` (full | partial),
# `line-coverage` (true | false) and `pytest-args` to $GITHUB_OUTPUT in one write, then one summary
# line to $GITHUB_STEP_SUMMARY. A record run passes --testmon-noselect; a select run passes
# --testmon-forceselect only when MATCHED is a record of PREFIX at most MAX_AGE_DAYS old and
# .testmondata exists; every other case runs the whole suite with no testmon argument. With
# COVERAGE=true a record or select run also passes --cov-config (a line-only copy of the
# pyproject coverage settings, derived into $RUNNER_TEMP) and --cov-fail-under=0, and
# line-coverage is true. Only a record run whose line-only config cannot be derived exits
# non-zero; every other case exits 0, a select run that cannot derive it runs the whole suite.
set -euo pipefail

# A restored record older than this many days is not selected from.
MAX_AGE_DAYS=8
# The `selection` output values.
SELECTION_FULL=full
SELECTION_PARTIAL=partial
# Cache-key format version: bump it when the recorded data stops being comparable.
FORMAT=v1
# Changes testmon cannot see (test configuration, collection-time hooks, compiled Rust sources
# and their manifests: testmon fingerprints Python files only, so a change to code built into an
# extension module is invisible to it) or that make it re-run every test (the lock): a pull
# request touching one runs the whole suite. Bash patterns, `*` also matches `/`.
FORCE_FULL_BUILTIN=(
  pyproject.toml '*/pyproject.toml' pytest.ini tox.ini setup.cfg .coveragerc uv.lock
  conftest.py '*/conftest.py' '*.rs' Cargo.toml '*/Cargo.toml' Cargo.lock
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
  local tmp err path glob line kind i
  local -a changed=() globs=() kinds=()
  tmp=$(mktemp -d)
  if ! {
    git rev-parse -q --verify 'HEAD^1' >/dev/null 2>&1 ||
      git fetch --no-tags --depth=2 origin "$GITHUB_SHA" >/dev/null 2>"$tmp/err"
  } || ! git -c core.quotePath=false diff --name-only --no-renames -z 'HEAD^1' HEAD \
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
    [[ -n $line ]] && globs+=("$line") && kinds+=("testmon data path")
  done <<<"$1"
  for glob in "${FORCE_FULL_BUILTIN[@]}"; do
    globs+=("$glob")
    kinds+=("built-in force-full pattern")
  done

  # first match wins: data paths before built-ins, changed files in git order
  for i in "${!globs[@]}"; do
    glob=${globs[i]} kind=${kinds[i]}
    for path in "${changed[@]}"; do
      # shellcheck disable=SC2053  # the right-hand side is a pattern on purpose
      if [[ $path == $glob ]]; then
        echo "$path matches $kind $glob"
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

# emit SELECTED SELECTION LINE_COVERAGE ARGS SUMMARY: the decide outputs in one append, then the
# summary line.
emit() {
  printf 'selected=%s\nselection=%s\nline-coverage=%s\npytest-args=%s\n' \
    "$1" "$2" "$3" "$4" >>"$GITHUB_OUTPUT"
  echo "$5" >>"$GITHUB_STEP_SUMMARY"
}

# whole_suite WHY: the decide outcome for a run of every test with no testmon argument.
whole_suite() {
  emit false "$SELECTION_FULL" false "" "testmon: whole suite — $1"
}

# derive_config: writes the line-only coverage config under $RUNNER_TEMP; on failure prints one
# line saying why and returns 1.
derive_config() {
  local err
  if [[ -z ${RUNNER_TEMP:-} ]]; then
    echo "\$RUNNER_TEMP is empty or unset"
    return 1
  fi
  if [[ $RUNNER_TEMP == *[[:space:]]* ]]; then
    echo "\$RUNNER_TEMP contains whitespace"
    return 1
  fi
  if ! err=$(.venv/bin/python "$(dirname "$0")/line-coverage-config.py" pyproject.toml \
    "$RUNNER_TEMP/kayghd-testmon/coverage.toml" 2>&1 >/dev/null); then
    err=$(one_line "$err")
    echo "${err:-line-coverage-config.py exited without a reason}"
    return 1
  fi
}

decide() {
  local mode=${MODE:-} prefix=${PREFIX:-} matched=${MATCHED:-}
  local rest day then_s today_s age why linecov=false cfg_args="" note=""
  if [[ ${COVERAGE:-} == true ]]; then
    linecov=true
    cfg_args=" --cov-config=${RUNNER_TEMP:-}/kayghd-testmon/coverage.toml --cov-fail-under=0"
    note="; line coverage only, coverage floor not enforced"
  fi
  case $mode in
    record)
      if [[ $linecov == true ]] && ! why=$(derive_config); then
        die "testmon: cannot derive a line-only coverage config: $why"
      fi
      emit false "$SELECTION_FULL" "$linecov" "--testmon-noselect$cfg_args" \
        "testmon: recording run, whole suite$note"
      return
      ;;
    full)
      whole_suite "${REASON:-}"
      return
      ;;
    select) ;;
    *)
      whole_suite "no plan"
      return
      ;;
  esac

  if [[ -z $matched ]]; then
    whole_suite "no recorded data for these inputs"
    return
  fi
  rest=${matched#"$prefix"}
  day=${rest:0:8}
  if [[ $matched != "$prefix"* || ! $day =~ ^[0-9]{8}$ || ${rest:8:1} != - ]] ||
    ! then_s=$(date -u -d "$day" +%s 2>/dev/null); then
    whole_suite "unreadable record key $matched"
    return
  fi
  today_s=$(date -u -d "$(date -u +%Y%m%d)" +%s)
  age=$(((today_s - then_s) / 86400))
  if ((age > MAX_AGE_DAYS)); then
    whole_suite "record from $day is $age days old (limit $MAX_AGE_DAYS)"
    return
  fi
  if [[ ! -e .testmondata ]]; then
    whole_suite "restored record has no .testmondata"
    return
  fi
  if [[ $linecov == true ]] && ! why=$(derive_config); then
    whole_suite "cannot derive a line-only coverage config: $why"
    return
  fi
  emit true "$SELECTION_PARTIAL" "$linecov" "--testmon-forceselect$cfg_args" \
    "testmon: selected run, record from $day ($age days old)$note"
}

case ${1:-} in
  plan) plan ;;
  decide) decide ;;
  *) die "usage: testmon.sh <plan|decide>" ;;
esac
