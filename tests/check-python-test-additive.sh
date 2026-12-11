#!/usr/bin/env bash
# check-python-test-additive.sh: a caller of python-test.yml that leaves gpu-lock-vram-mb
# unset runs the baseline steps unchanged. Compares the workflow at the pre-change
# baseline commit with the working copy:
#   (1) old inputs unchanged; the only new input is gpu-lock-vram-mb, type string,
#       default '', not required, and no keys beyond description, required, type, default
#   (2) the step count and order are unchanged, and every step equals its baseline step
#       except `Check GPU lock timing` (renamed `Check GPU lock inputs`) and `pytest`
#   (3) those two differ only as allowed: the check step by its name, its `if`, the
#       GPU_LOCK and VRAM_MB env keys and a run body equal to the baseline's with the
#       size checks and the echo suffix added; the pytest step by the VRAM_MB env key
#       and a run body equal to the baseline's with the `-w` argument of the queue call
#       replaced by "${q_opts[@]}", the q_opts block inserted above the shellcheck
#       directive, and one comment clause
#   (4) the job id, job env, runs-on and timeout-minutes are unchanged, and so is
#       every workflow-level key other than jobs and on.workflow_call.inputs
# The next change to python-test.yml rebaselines BASELINE to its own pre-change
# commit, or retires this check.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BASELINE=9c6aacf
WORKFLOW=.github/workflows/python-test.yml

if ! git -C "$REPO_DIR" cat-file -e "$BASELINE^{commit}" 2>/dev/null; then
  echo "baseline commit $BASELINE is not in this clone: run git fetch origin" >&2
  exit 1
fi

old=$(mktemp)
trap 'rm -f "$old"' EXIT
git -C "$REPO_DIR" show "$BASELINE:$WORKFLOW" >"$old" || exit 1

uvx --from pyyaml==6.0.2 python - "$old" "$REPO_DIR/$WORKFLOW" <<'PY' || exit 1
import difflib
import sys

import yaml

old_path, new_path = sys.argv[1:3]


failures = []


def fail(n, msg):
    failures.append(f"({n}) {msg}")


def without(d, *keys):
    """The mapping d minus the given keys."""
    return {k: v for k, v in d.items() if k not in keys}


def label(s):
    """A step's name, or its uses when it has none."""
    return s.get("name", s.get("uses"))


def load(path):
    """The parsed file, or None when it is missing."""
    try:
        with open(path, encoding="utf-8") as f:
            return yaml.safe_load(f)
    except FileNotFoundError:
        return None


old_doc, new_doc = load(old_path), load(new_path)
if not isinstance(old_doc, dict) or not isinstance(new_doc, dict):
    print("(4) python-test.yml is missing or not a mapping")
    sys.exit(1)

# PyYAML reads the bare `on:` key as boolean True (YAML 1.1).
ON = True if True in new_doc or True in old_doc else "on"


def workflow_call(doc):
    """The doc's on.workflow_call mapping, or None when it has none."""
    on = doc.get(ON)
    if not isinstance(on, dict) or not isinstance(on.get("workflow_call"), dict):
        return None
    return on["workflow_call"]


old_wc, new_wc = workflow_call(old_doc), workflow_call(new_doc)
if old_wc is None or new_wc is None:
    # Every other assertion would only repeat this one.
    which = "baseline python-test.yml" if old_wc is None else "python-test.yml"
    print(f"(1) {which} has no on.workflow_call")
    sys.exit(1)


NEW_INPUTS = {"gpu-lock-vram-mb"}
OLD_CHECK = "Check GPU lock timing"
NEW_CHECK = "Check GPU lock inputs"
CHECK_GATE = "${{ inputs.gpu-lock || inputs.gpu-lock-vram-mb != '' }}"

# (1) inputs
old_in, new_in = old_wc.get("inputs") or {}, new_wc.get("inputs") or {}
for key, spec in old_in.items():
    if key not in new_in:
        fail(1, f"input {key!r} removed")
    elif new_in[key] != spec:
        fail(1, f"input {key!r} changed: {spec!r} -> {new_in[key]!r}")
added = set(new_in) - set(old_in)
if added != NEW_INPUTS:
    fail(1, f"new input keys are {sorted(added)}, expected {sorted(NEW_INPUTS)}")
for key in sorted(NEW_INPUTS & added):
    spec = new_in[key]
    if (
        spec.get("type") != "string"
        or spec.get("default") != ""
        or spec.get("required", False) is not False
        or set(spec) - {"description", "required", "type", "default"}
    ):
        fail(
            1,
            f"input {key!r} must be type string, default '', not required, with only "
            f"description, required, type, default keys: got {spec!r}",
        )


# (4) every workflow-level key but jobs and on.workflow_call.inputs: name, env,
# defaults, permissions, concurrency, other triggers, workflow_call secrets/outputs
def changed(path, old, new):
    for key in sorted(set(old) | set(new), key=str):
        if old.get(key) != new.get(key):
            fail(4, f"workflow key {path}{key} changed")


changed("", without(old_doc, "jobs", ON), without(new_doc, "jobs", ON))
old_on, new_on = old_doc.get(ON), new_doc.get(ON)
if isinstance(old_on, dict) and isinstance(new_on, dict):
    changed("on.", without(old_on, "workflow_call"), without(new_on, "workflow_call"))
elif old_on != new_on:
    fail(4, "workflow key on changed")
changed("on.workflow_call.", without(old_wc, "inputs"), without(new_wc, "inputs"))

# (4) job id, env, runs-on, timeout-minutes (every job key but steps)
old_jobs, new_jobs = old_doc.get("jobs") or {}, new_doc.get("jobs") or {}
if list(old_jobs) != ["test"] or list(new_jobs) != ["test"]:
    fail(4, f"job ids: old {list(old_jobs)}, new {list(new_jobs)}, expected ['test']")
old_job, new_job = old_jobs.get("test", {}), new_jobs.get("test", {})
for key in sorted((set(old_job) | set(new_job)) - {"steps"}):
    if old_job.get(key) != new_job.get(key):
        fail(4, f"job key {key!r} changed: {old_job.get(key)!r} -> {new_job.get(key)!r}")

old_steps = old_job.get("steps", [])
new_steps = new_job.get("steps", [])

CHECK_FIRST = 'if [[ ! "$WAIT_MIN" =~ ^[0-9]+$ ]]'
SIZE_GPU_CHECK = (
    'if [[ -n "$VRAM_MB" && "$GPU_LOCK" != true ]]; then\n'
    '  echo "::error::gpu-lock-vram-mb is set ($VRAM_MB) but gpu-lock is not true: '
    'a sized ticket needs the GPU lock"\n'
    "  exit 1\n"
    "fi\n"
)
OLD_ECHO = 'echo "GPU lock wait up to $WAIT_MIN min, job timeout $TIMEOUT_MIN min"\n'
NEW_ECHO = (
    'if [[ -n "$VRAM_MB" && ! "$VRAM_MB" =~ ^[1-9][0-9]*$ ]]; then\n'
    '  echo "::error::gpu-lock-vram-mb is $VRAM_MB: it must be a whole number of MB above 0, '
    'with no sign or leading zero"\n'
    "  exit 1\n"
    "fi\n"
    'msg="GPU lock wait up to $WAIT_MIN min, job timeout $TIMEOUT_MIN min"\n'
    'if [[ -n "$VRAM_MB" ]]; then\n'
    '  msg="$msg, ticket $VRAM_MB MB"\n'
    "fi\n"
    'echo "$msg"\n'
)
OLD_COMMENT = (
    "# on timeout. The host publishes the script; without it the run fails rather than\n"
    "# take the lock blind.\n"
)
NEW_COMMENT = (
    "# on timeout; a set gpu-lock-vram-mb sizes the ticket. The host publishes the\n"
    "# script; without it the run fails rather than take the lock blind.\n"
)
OLD_SHELLCHECK = "# shellcheck disable=SC2016  # the inner sh expands these\n"
Q_BLOCK = (
    "q_opts=(-w $((10#$WAIT_MIN * 60)))\n"
    'if [[ -n "$VRAM_MB" ]]; then\n'
    '  q_opts+=(--vram-mb "$VRAM_MB")\n'
    "fi\n"
)
OLD_QCALL = '"$Q" run -w $((10#$WAIT_MIN * 60)) -- \\\n'
NEW_QCALL = '"$Q" run "${q_opts[@]}" -- \\\n'


def replace_once(run, before, after, what):
    """run with its one occurrence of before replaced by after; fails when not exactly one."""
    if run.count(before) != 1:
        fail(3, f"baseline run has {run.count(before)} occurrences of {what}, expected 1")
        return run
    return run.replace(before, after)


def expected_check(old):
    """The new form of the check step: the baseline with its allowed differences."""
    want = dict(old)
    want["name"] = NEW_CHECK
    want["if"] = CHECK_GATE
    want["env"] = {
        "GPU_LOCK": "${{ inputs.gpu-lock }}",
        "VRAM_MB": "${{ inputs.gpu-lock-vram-mb }}",
        **old.get("env", {}),
    }
    run = replace_once(old["run"], OLD_ECHO, NEW_ECHO, "the closing echo")
    want["run"] = replace_once(run, CHECK_FIRST, SIZE_GPU_CHECK + CHECK_FIRST, "the first check")
    return want


def expected_pytest(old):
    """The new form of the pytest step: the baseline with its allowed differences."""
    want = dict(old)
    want["env"] = {**old.get("env", {}), "VRAM_MB": "${{ inputs.gpu-lock-vram-mb }}"}
    run = replace_once(old["run"], OLD_COMMENT, NEW_COMMENT, "the lock comment")
    run = replace_once(run, OLD_QCALL, NEW_QCALL, "the queue call")
    want["run"] = replace_once(run, OLD_SHELLCHECK, Q_BLOCK + OLD_SHELLCHECK, "the shellcheck directive")
    return want


# (2) the steps keep their count and order; (3) the two changed steps differ as allowed
old_names = [NEW_CHECK if label(s) == OLD_CHECK else label(s) for s in old_steps]
new_names = [label(s) for s in new_steps]
if old_names != new_names:
    # A pairwise diff after an added or dropped step would only repeat the shift.
    fail(2, f"steps are {new_names}, expected {old_names}")
else:
    for i, (old, new) in enumerate(zip(old_steps, new_steps)):
        name = label(old)
        if name == OLD_CHECK:
            want = expected_check(old)
        elif name == "pytest":
            want = expected_pytest(old)
        else:
            want = old
        n = 3 if name in (OLD_CHECK, "pytest") else 2
        for key in sorted(set(want) | set(new)):
            want_v, new_v = want.get(key), new.get(key)
            if want_v == new_v:
                continue
            if isinstance(want_v, str) and isinstance(new_v, str):
                diff = "\n".join(
                    difflib.unified_diff(
                        want_v.splitlines(), new_v.splitlines(), "expected", "got", lineterm=""
                    )
                )
                fail(n, f"step {i} {name!r} key {key!r} differs:\n{diff}")
            else:
                fail(n, f"step {i} {name!r} key {key!r}: expected {want_v!r}, got {new_v!r}")

for line in sorted(failures, key=lambda f: f[:3]):
    print(line)
sys.exit(1 if failures else 0)
PY

echo "check-python-test-additive.sh: ok"
