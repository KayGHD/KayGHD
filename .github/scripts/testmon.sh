#!/usr/bin/env bash
# Decides how a python-test.yml run uses pytest-testmon.
#
#   testmon.sh <plan|decide>
#
# plan: from TESTMON, DATA_PATHS, ALWAYS_RUN, INPUTS_JSON and the runner's GITHUB_EVENT_NAME,
# GITHUB_SHA, GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT, RUNNER_OS and RUNNER_ARCH, appends `mode`
# (record | select | full), `reason`, `prefix`, `key` and `always-run` to $GITHUB_OUTPUT in
# one write, as its last action. schedule and workflow_dispatch record; pull_request selects
# unless a changed file matches a data path or a built-in force-full pattern, or the changed
# files cannot be listed; every other event runs the whole suite. `always-run` is the tracked
# test files ALWAYS_RUN names, space-separated (empty when it names none), resolved on every
# event. Refuses DATA_PATHS or ALWAYS_RUN without TESTMON=true, a job venv without
# pytest-testmon, and an ALWAYS_RUN line that matches no tracked test file or a matched file
# the output cannot carry. Run from the workspace root.
#
# decide: from MODE, REASON, PREFIX, MATCHED (the restored cache key, empty when none), COVERAGE,
# ALWAYS_RUN_FILES (space-separated, default empty) and RUNNER_TEMP, appends `selected` (true only
# for a selected run), `selection` (full | partial), `line-coverage` (true | false), `pytest-args`,
# `always-run-args` and `always-run-paths` to $GITHUB_OUTPUT in one write, then its summary line
# to $GITHUB_STEP_SUMMARY (two on a selected run with ALWAYS_RUN_FILES). Such a run adds
# --ignore=<file> per file to `pytest-args`, sets `always-run-args` (--no-testmon, plus
# --cov-append and the coverage arguments with COVERAGE=true) and `always-run-paths`, and writes
# a second summary line naming the files; every other run leaves both outputs empty. A record
# run passes --testmon-noselect; a select run passes --testmon-forceselect only when MATCHED is
# a record of PREFIX at most MAX_AGE_DAYS old and .testmondata exists; every other case runs the
# whole suite with no testmon argument. With COVERAGE=true a record or select run also passes
# --cov-config (a line-only copy of the pyproject coverage settings, package sources named by
# directory, derived into $RUNNER_TEMP) and --cov-fail-under=0, and line-coverage is true. Only
# a record run whose line-only config cannot be derived exits non-zero; every other case exits
# 0, a select run that cannot derive it runs the whole suite.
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

# list_lines TEXT: the non-blank lines of TEXT, each trimmed, one per line.
list_lines() {
  local line
  while IFS= read -r line; do
    line=$(trim "$line")
    if [[ -n $line ]]; then
      printf '%s\n' "$line"
    fi
  done <<<"$1"
}

# is_test_file PATH: whether PATH's basename is test_*.py or *_test.py.
is_test_file() {
  [[ ${1##*/} == test_*.py || ${1##*/} == *_test.py ]]
}

# force_full_reason DATA_PATHS: for the pull request at HEAD (a merge whose first parent is
# the base), prints why the whole suite must run, or nothing when selection is safe. Never
# fails: a fetch or diff error is itself a reason. DATA_PATHS is newline-separated globs.
force_full_reason() {
  local tmp err path glob i
  local -a changed=() globs=() kinds=() data_globs=()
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

  mapfile -t data_globs < <(list_lines "$1")
  for glob in "${data_globs[@]}"; do
    globs+=("$glob")
    kinds+=("testmon data path")
  done
  for glob in "${FORCE_FULL_BUILTIN[@]}"; do
    globs+=("$glob")
    kinds+=("built-in force-full pattern")
  done

  # first match wins: data paths before built-ins, changed files in git order
  for i in "${!globs[@]}"; do
    glob=${globs[i]}
    for path in "${changed[@]}"; do
      # shellcheck disable=SC2053  # the right-hand side is a pattern on purpose
      if [[ $path == $glob ]]; then
        echo "$path matches ${kinds[i]} $glob"
        return
      fi
    done
  done
}

# resolve_always_run: sets always_run to the tracked test files (basename test_*.py or
# *_test.py) that the newline-separated lines of ALWAYS_RUN name, each once, in `git ls-files`
# order, joined by one space. A line, trimmed and without a trailing /, names a file, a glob
# (bash rules, `*` also matches /) or a directory. With no non-blank line, always_run is empty
# and git is not called. Dies when the tracked files cannot be listed, on the first line that
# matches no test file, and on a matched file containing whitespace or starting with -. Never
# call it in $(...): die must end the script.
resolve_always_run() {
  local line tmp err f i matched
  local -a lines=() tracked=() picked=()
  always_run=
  mapfile -t lines < <(list_lines "${ALWAYS_RUN:-}")
  ((${#lines[@]} > 0)) || return 0

  tmp=$(mktemp)
  if ! err=$(git -c core.quotePath=false ls-files -z 2>&1 >"$tmp"); then
    rm -f "$tmp"
    die "testmon-always-run: cannot list tracked files ($(one_line "$err"))"
  fi
  mapfile -d '' -t tracked <"$tmp"
  rm -f "$tmp"

  for line in "${lines[@]}"; do
    line=${line%/}
    matched=false
    for i in "${!tracked[@]}"; do
      f=${tracked[i]}
      # shellcheck disable=SC2053  # the right-hand side is a pattern on purpose
      if is_test_file "$f" && [[ $f == $line || $f == $line/* ]]; then
        picked[i]=1
        matched=true
      fi
    done
    if [[ $matched != true ]]; then
      die "testmon-always-run: $line matches no tracked test file (test_*.py or *_test.py)"
    fi
  done

  # the indices of a sparse array come in ascending order: git order
  for i in "${!picked[@]}"; do
    f=${tracked[i]}
    if [[ $f == *[[:space:]]* ]]; then
      die "testmon-always-run: $f contains whitespace"
    fi
    if [[ $f == -* ]]; then
      die "testmon-always-run: $f starts with -"
    fi
    always_run+="${always_run:+ }$f"
  done
}

plan() {
  local testmon=${TESTMON:-} data_paths=${DATA_PATHS:-}
  local h today prefix key mode reason
  if [[ $testmon != true && -n $data_paths ]]; then
    die "testmon-data-paths is set but testmon is not true"
  fi
  if [[ $testmon != true && -n ${ALWAYS_RUN:-} ]]; then
    die "testmon-always-run is set but testmon is not true"
  fi
  bash "$(dirname "$0")/import-check.sh" .venv/bin/python testmon ||
    die "pytest-testmon is not installed in the job venv: add pytest-testmon to [project.optional-dependencies] dev and re-lock"
  resolve_always_run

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

  printf 'mode=%s\nreason=%s\nprefix=%s\nkey=%s\nalways-run=%s\n' \
    "$mode" "$(one_line "$reason")" "$prefix" "$key" "$always_run" >>"$GITHUB_OUTPUT"
}

# emit SELECTED SELECTION LINE_COVERAGE ARGS ALWAYS_RUN_ARGS ALWAYS_RUN_PATHS SUMMARY: the decide
# outputs in one append, then the summary line.
emit() {
  printf 'selected=%s\nselection=%s\nline-coverage=%s\npytest-args=%s\nalways-run-args=%s\nalways-run-paths=%s\n' \
    "$1" "$2" "$3" "$4" "$5" "$6" >>"$GITHUB_OUTPUT"
  echo "$7" >>"$GITHUB_STEP_SUMMARY"
}

# whole_suite WHY: the decide outcome for a run of every test with no testmon argument.
whole_suite() {
  emit false "$SELECTION_FULL" false "" "" "" "testmon: whole suite — $1"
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
      emit false "$SELECTION_FULL" "$linecov" "--testmon-noselect$cfg_args" "" "" \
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
  local -a ar_files
  local ar_ignore="" ar_args="" ar_paths="" f
  read -ra ar_files <<<"${ALWAYS_RUN_FILES:-}"
  if ((${#ar_files[@]} > 0)); then
    for f in "${ar_files[@]}"; do
      ar_ignore+=" --ignore=$f"
    done
    ar_args=--no-testmon
    if [[ $linecov == true ]]; then
      ar_args+=" --cov-append$cfg_args"
    fi
    ar_paths=${ar_files[*]}
  fi
  emit true "$SELECTION_PARTIAL" "$linecov" "--testmon-forceselect$cfg_args$ar_ignore" \
    "$ar_args" "$ar_paths" "testmon: selected run, record from $day ($age days old)$note"
  if ((${#ar_files[@]} > 0)); then
    echo "testmon: always-run, outside the selection and without testmon (${#ar_files[@]} file(s)): ${ar_paths// /, }" \
      >>"$GITHUB_STEP_SUMMARY"
  fi
}

case ${1:-} in
  plan) plan ;;
  decide) decide ;;
  *) die "usage: testmon.sh <plan|decide>" ;;
esac
