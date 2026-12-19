#!/usr/bin/env bash
# coverage-gates.yml: the "Coverage gates" step validates testmon-line-coverage and builds
# coverage_gate.py's argv from the inputs and the event. The step's run body is extracted
# from job gate and run the way GitHub runs a bash step, against a stub uv that logs its
# argv; the end-to-end cases run the real script through that stub.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' ||
  { echo "test_coverage_gates_workflow.sh: python3 >= 3.11 required (tomllib)" >&2; exit 1; }

WORKFLOW="$REPO_DIR/.github/workflows/coverage-gates.yml"

# the step body is extracted once and reused by every case
STEP=$(mktemp)
trap 'rm -f "$STEP"' EXIT
extract_run "$WORKFLOW" "Coverage gates" "$STEP" gate || fail "extract the Coverage gates step"

# q ARG...: ARGs as the stub uv logs them, one `printf %q` word and a space each.
q() {
  printf '%q ' "$@"
}

# mk_stub_uv: $SANDBOX/bin/uv, first on PATH, appends its argv to $SANDBOX/uv.log and
# exits ${FAKE_UV_RC:-0}.
mk_stub_uv() {
  mkdir -p "$SANDBOX/bin"
  : >"$SANDBOX/uv.log"
  cat >"$SANDBOX/bin/uv" <<STUB
#!/usr/bin/env bash
printf '%q ' "\$@" >>"$SANDBOX/uv.log"
echo >>"$SANDBOX/uv.log"
exit "\${FAKE_UV_RC:-0}"
STUB
  chmod +x "$SANDBOX/bin/uv"
  export PATH="$SANDBOX/bin:$PATH"
}

# mk_e2e_uv: a stub uv that logs its argv, drops `run --no-project python` and runs the
# rest with python3, against this repo's scripts through $RUNNER_TEMP/kayghd-ci; a line-only
# report under $REPORTS is left to the case.
mk_e2e_uv() {
  mkdir -p "$SANDBOX/bin" "$RUNNER_TEMP/kayghd-ci/.github"
  : >"$SANDBOX/uv.log"
  cat >"$SANDBOX/bin/uv" <<STUB
#!/usr/bin/env bash
printf '%q ' "\$@" >>"$SANDBOX/uv.log"
echo >>"$SANDBOX/uv.log"
if [[ "\${1:-} \${2:-} \${3:-}" != "run --no-project python" ]]; then
  echo "stub uv: unexpected argv: \$*" >&2
  exit 99
fi
shift 3
exec python3 "\$@"
STUB
  chmod +x "$SANDBOX/bin/uv"
  export PATH="$SANDBOX/bin:$PATH"
  ln -s "$REPO_DIR/.github/scripts" "$RUNNER_TEMP/kayghd-ci/.github/scripts"
  printf '[tool.coverage.run]\nbranch = false\n' >"$SANDBOX/ws/pyproject.toml"
}

# write_line_only_report: a line-only (no branch data) coverage.json under $REPORTS.
write_line_only_report() {
  mkdir -p "$REPORTS"
  cat >"$REPORTS/coverage.json" <<'JSON'
{"meta": {"branch_coverage": false},
 "files": {"src/pkg/a.py": {"executed_lines": [1, 2, 3, 4], "missing_lines": [5]}},
 "totals": {"percent_covered": 80.0, "percent_statements_covered": 80.0}}
JSON
}

# run_step: runs the extracted step with the given extra env assignments; later ones win.
run_step() {
  run_capture env EVENT_NAME=push LINE_ONLY=false SOURCE_ROOTS= DIFF_THRESHOLD=90 \
    RATCHET_SLACK=0.5 REPORTS="$REPORTS" "$@" bash --noprofile --norc -eo pipefail "$STEP"
}

# new_case: a fresh sandbox, $REPORTS inside it, and the logging stub uv.
new_case() {
  setup_sandbox
  SCRIPT="$RUNNER_TEMP/kayghd-ci/.github/scripts/coverage_gate.py"
  REPORTS=$SANDBOX/reports
  mk_stub_uv
}

# base_argv: the argv every gate run starts with, as the stub logs it.
base_argv() {
  q run --no-project python "$SCRIPT" --coverage-json "$REPORTS/coverage.json" \
    --pyproject pyproject.toml --summary "$GITHUB_STEP_SUMMARY" --diff-threshold 90 \
    --ratchet-slack 0.5
}

# 1 a pull request: every option in order, each trimmed source root its own argument
new_case
run_step EVENT_NAME=pull_request LINE_ONLY=false SOURCE_ROOTS=$'src/a\n  src/b  \n\n'
assert_eq 0 "$RC" "1 exit"
assert_eq "$(base_argv)$(q --source-root=src/a --source-root=src/b --base HEAD^1)" \
  "$(<"$SANDBOX/uv.log")" "1 argv"
teardown_sandbox

# 1s a RUNNER_TEMP with a space in it: the script path is still one word
setup_sandbox
export RUNNER_TEMP="$SANDBOX/runner temp"
mkdir -p "$RUNNER_TEMP"
SCRIPT="$RUNNER_TEMP/kayghd-ci/.github/scripts/coverage_gate.py"
REPORTS=$SANDBOX/reports
mk_stub_uv
run_step EVENT_NAME=push LINE_ONLY=false SOURCE_ROOTS=
assert_eq 0 "$RC" "1s exit"
assert_contains "$(<"$SANDBOX/uv.log")" "$(base_argv)" "1s argv"
assert_contains "$(<"$SANDBOX/uv.log")" 'runner\ temp/kayghd-ci/.github/scripts/coverage_gate.py ' "1s one word"
teardown_sandbox

# 1b a source root with a space reaches the script as one argument
new_case
run_step EVENT_NAME=push LINE_ONLY=false SOURCE_ROOTS='src/my pkg'
assert_eq 0 "$RC" "1b exit"
assert_eq "$(base_argv)$(q '--source-root=src/my pkg')" "$(<"$SANDBOX/uv.log")" "1b argv"
assert_contains "$(<"$SANDBOX/uv.log")" '--source-root=src/my\ pkg ' "1b one argument"
teardown_sandbox

# 2 a push with a line-only report: --no-ratchet, no diff and no source root
new_case
run_step EVENT_NAME=push LINE_ONLY=true SOURCE_ROOTS=
assert_eq 0 "$RC" "2 exit"
log=$(<"$SANDBOX/uv.log")
[[ "$log" == *"$(q --ratchet-slack 0.5 --no-ratchet)" ]] || fail "2 argv suffix: [$log]"
assert_not_contains "$log" "--base" "2 no base"
assert_not_contains "$log" "--source-root" "2 no source root"
teardown_sandbox

# 3 an empty testmon-line-coverage runs the ratchet
new_case
run_step EVENT_NAME=pull_request LINE_ONLY=
assert_eq 0 "$RC" "3 exit"
log=$(<"$SANDBOX/uv.log")
assert_contains "$log" "$(q --base HEAD^1)" "3 base"
assert_not_contains "$log" "--no-ratchet" "3 no no-ratchet"
teardown_sandbox

# 4 a value that is not true, false or empty is refused before uv runs
for bad in yes True ' true'; do
  new_case
  run_step LINE_ONLY="$bad"
  assert_eq 1 "$RC" "4 [$bad] exit"
  assert_contains "$OUT" "::error::testmon-line-coverage is '$bad': pass python-test.yml's testmon-line-coverage output ('true', 'false' or empty)" "4 [$bad] message"
  assert_eq "" "$(<"$SANDBOX/uv.log")" "4 [$bad] no uv call"
  teardown_sandbox
done

# 5 a scheduled run with a line-only report: --no-ratchet, no diff
new_case
run_step EVENT_NAME=schedule LINE_ONLY=true
assert_eq 0 "$RC" "5 exit"
log=$(<"$SANDBOX/uv.log")
assert_contains "$log" "--no-ratchet" "5 no-ratchet"
assert_not_contains "$log" "--base" "5 no base"
teardown_sandbox

# 5a a selected pull request: source root, then --no-ratchet, then the diff base
new_case
run_step EVENT_NAME=pull_request LINE_ONLY=true SOURCE_ROOTS=src/a
assert_eq 0 "$RC" "5a exit"
log=$(<"$SANDBOX/uv.log")
[[ "$log" == *"$(q --source-root=src/a --no-ratchet --base HEAD^1)" ]] ||
  fail "5a argv suffix: [$log]"
teardown_sandbox

# 6 the script's exit status passes through
for rc in 1 2; do
  new_case
  run_step FAKE_UV_RC="$rc"
  assert_eq "$rc" "$RC" "6 [$rc] exit"
  teardown_sandbox
done

# 7 end to end: a line-only report on a push skips the floor and passes
setup_sandbox
REPORTS=$SANDBOX/reports
mk_e2e_uv
write_line_only_report
run_step EVENT_NAME=push LINE_ONLY=true
assert_eq 0 "$RC" "7 exit: [$OUT]"
assert_contains "$(<"$GITHUB_STEP_SUMMARY")" "**Floor check:** skipped" "7 summary"
teardown_sandbox

# 7b end to end: no reports downloaded is an input error, not a pass
setup_sandbox
REPORTS=$SANDBOX/reports
mk_e2e_uv
run_step EVENT_NAME=push LINE_ONLY=true
assert_eq 2 "$RC" "7b exit: [$OUT]"
assert_contains "$OUT$(<"$GITHUB_STEP_SUMMARY")" "cannot read coverage report" "7b message"
teardown_sandbox

finish
