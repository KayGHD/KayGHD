#!/usr/bin/env bash
# python-test.yml: the "Check GPU lock inputs" step validates gpu-lock-vram-mb, and the
# pytest step passes it to the host queue as --vram-mb. Each step's run body is
# extracted from the workflow and run the way GitHub runs a bash step.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

WORKFLOW="$REPO_DIR/.github/workflows/python-test.yml"

# extract_run STEP_NAME DEST: writes the step's run body to DEST; fails when no step has
# that name.
extract_run() {
  uvx --from pyyaml==6.0.2 python - "$WORKFLOW" "$1" "$2" <<'PY'
import sys

import yaml

path, name, dest = sys.argv[1:4]
with open(path, encoding="utf-8") as f:
    steps = yaml.safe_load(f)["jobs"]["test"]["steps"]
for step in steps:
    if step.get("name") == name:
        with open(dest, "w", encoding="utf-8") as out:
            out.write(step["run"])
        sys.exit(0)
print(f"no step named {name!r}", file=sys.stderr)
sys.exit(1)
PY
}

# run_check: runs the extracted check step with the given extra env assignments.
run_check() {
  run_capture env WAIT_MIN=30 TIMEOUT_MIN=90 "$@" bash --noprofile --norc -eo pipefail "$SANDBOX/check.sh"
}

# mk_pytest_fixture: the extracted pytest step with a fake queue, a stub pytest and no
# caller pytest-args.
mk_pytest_fixture() {
  extract_run pytest "$SANDBOX/pytest-step.sh" || fail "extract the pytest step"
  sed -i -e "s|^Q=/opt/gpu-run-serialization/gpu_queue.sh\$|Q=$SANDBOX/fake-queue|" \
    -e 's|\${{ inputs.pytest-args }}||g' "$SANDBOX/pytest-step.sh"
  cat >"$SANDBOX/fake-queue" <<'STUB'
#!/usr/bin/env bash
printf 'queue ' >>"$CALLS_LOG"
printf '%q ' "$@" >>"$CALLS_LOG"
echo >>"$CALLS_LOG"
while [[ "${1:-}" != "--" ]]; do shift; done
shift
exec "$@"
STUB
  chmod +x "$SANDBOX/fake-queue"
  mkdir -p "$SANDBOX/ws/.venv/bin"
  cat >"$SANDBOX/ws/.venv/bin/pytest" <<'STUB'
#!/bin/sh
echo "pytest $*" >>"$CALLS_LOG"
exit 0
STUB
  chmod +x "$SANDBOX/ws/.venv/bin/pytest"
}

# run_pytest_step: runs the fixture step with the given extra env assignments.
run_pytest_step() {
  run_capture env COVERAGE=false WAIT_MIN=30 GITHUB_REPOSITORY=o/r GITHUB_JOB=test "$@" \
    bash --noprofile --norc -eo pipefail "$SANDBOX/pytest-step.sh"
}

# the queue's argv up to the command, as the fake queue logs it
SIZED_ARGV='queue run -w 1800 --vram-mb 1024 -- env GPU_LOCK_JOB=o/r/test sh -c '
UNSIZED_ARGV='queue run -w 1800 -- env GPU_LOCK_JOB=o/r/test sh -c '

# C1 a size that is not a whole number above 0 is refused with the named error
for bad in 0 -1 abc 01 1.5; do
  setup_sandbox
  extract_run "Check GPU lock inputs" "$SANDBOX/check.sh" || fail "C1 extract the check step"
  run_check GPU_LOCK=true VRAM_MB="$bad"
  assert_eq 1 "$RC" "C1 [$bad] exit"
  assert_contains "$OUT" "::error::gpu-lock-vram-mb is $bad: it must be a whole number of MB above 0, with no sign or leading zero" "C1 [$bad] message"
  teardown_sandbox
done

# C2 a size without gpu-lock is refused
setup_sandbox
extract_run "Check GPU lock inputs" "$SANDBOX/check.sh" || fail "C2 extract the check step"
run_check GPU_LOCK=false VRAM_MB=1024
assert_eq 1 "$RC" "C2 exit"
assert_contains "$OUT" "::error::gpu-lock-vram-mb is set (1024) but gpu-lock is not true: a sized ticket needs the GPU lock" "C2 message"
teardown_sandbox

# C3 a valid size is accepted and echoed
setup_sandbox
extract_run "Check GPU lock inputs" "$SANDBOX/check.sh" || fail "C3 extract the check step"
run_check GPU_LOCK=true VRAM_MB=1024
assert_eq 0 "$RC" "C3 exit"
assert_eq "GPU lock wait up to 30 min, job timeout 90 min, ticket 1024 MB" "$OUT" "C3 echo"
teardown_sandbox

# C4 no size: the echo is the one callers of an unsized lock already see
setup_sandbox
extract_run "Check GPU lock inputs" "$SANDBOX/check.sh" || fail "C4 extract the check step"
run_check GPU_LOCK=true VRAM_MB=
assert_eq 0 "$RC" "C4 exit"
assert_eq "GPU lock wait up to 30 min, job timeout 90 min" "$OUT" "C4 echo"
teardown_sandbox

# C5 the wait-minutes check runs before the size check
setup_sandbox
extract_run "Check GPU lock inputs" "$SANDBOX/check.sh" || fail "C5 extract the check step"
run_check GPU_LOCK=true VRAM_MB=0 WAIT_MIN=29
assert_eq 1 "$RC" "C5 exit"
assert_contains "$OUT" "::error::gpu-lock-wait-minutes is 29: it must be a whole number of minutes, at least 30" "C5 wait message"
assert_not_contains "$OUT" "gpu-lock-vram-mb" "C5 no size error"
teardown_sandbox

# C6 the timeout check still fires with an empty size
setup_sandbox
extract_run "Check GPU lock inputs" "$SANDBOX/check.sh" || fail "C6 extract the check step"
run_check GPU_LOCK=true VRAM_MB= TIMEOUT_MIN=30
assert_eq 1 "$RC" "C6 exit"
assert_contains "$OUT" "::error::timeout-minutes (30) must be greater than gpu-lock-wait-minutes (30)" "C6 message"
teardown_sandbox

# P1 a size reaches the queue as two separate words before the --
setup_sandbox
mk_pytest_fixture
run_pytest_step GPU_LOCK=true VRAM_MB=1024
assert_eq 0 "$RC" "P1 exit"
calls=$(<"$CALLS_LOG")
assert_contains "$calls" "$SIZED_ARGV" "P1 queue argv"
assert_contains "$calls" "pytest " "P1 pytest ran"
teardown_sandbox

# P2 no size: the queue's argv is the whole-card one
setup_sandbox
mk_pytest_fixture
run_pytest_step GPU_LOCK=true VRAM_MB=
assert_eq 0 "$RC" "P2 exit"
calls=$(<"$CALLS_LOG")
assert_contains "$calls" "$UNSIZED_ARGV" "P2 queue argv"
assert_not_contains "$calls" "--vram-mb" "P2 no size option"
assert_contains "$calls" "pytest " "P2 pytest ran"
teardown_sandbox

# P3 without the lock the queue is not called, whatever the wait minutes hold
setup_sandbox
mk_pytest_fixture
run_pytest_step GPU_LOCK=false VRAM_MB= WAIT_MIN=2.5
assert_eq 0 "$RC" "P3 exit"
calls=$(<"$CALLS_LOG")
assert_contains "$calls" "pytest " "P3 pytest ran"
assert_not_contains "$calls" "queue " "P3 no queue call"
teardown_sandbox

finish
