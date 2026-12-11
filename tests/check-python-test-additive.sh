#!/usr/bin/env bash
# check-python-test-additive.sh: a caller of python-test.yml that leaves native-package
# unset runs the baseline steps unchanged. Compares the workflow at the pre-change
# baseline commit with the working copy:
#   (1) inputs identical to the baseline's: none added, removed or changed
#   (2) the step count, order and names are unchanged, and every step equals its
#       baseline step except `Native build env`
#   (3) `Native build env` differs only in `run`, a plain scalar equal to
#       `bash .kayghd-ci/.github/scripts/maturin-env.sh`; its name, `if` and every
#       other key equal the baseline's
#   (4) the job id, every job key other than steps, and every workflow-level key other
#       than on.workflow_call.inputs are unchanged
# The next change to python-test.yml rebaselines BASELINE to its own pre-change
# commit, or retires this check.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BASELINE=d6f7814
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


NATIVE_ENV = "Native build env"
NATIVE_RUN = "bash .kayghd-ci/.github/scripts/maturin-env.sh"

# (1) inputs
old_in, new_in = old_wc.get("inputs") or {}, new_wc.get("inputs") or {}
for key, spec in old_in.items():
    if key not in new_in:
        fail(1, f"input {key!r} removed")
    elif new_in[key] != spec:
        fail(1, f"input {key!r} changed: {spec!r} -> {new_in[key]!r}")
for key in sorted(set(new_in) - set(old_in)):
    fail(1, f"input {key!r} added")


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



def expected_native(old):
    """The new form of the native env step: the baseline with its run replaced."""
    want = dict(old)
    want["run"] = NATIVE_RUN
    return want


# (2) the steps keep their count, order and names; (3) the native env step differs as allowed
old_names = [label(s) for s in old_steps]
new_names = [label(s) for s in new_steps]
if old_names != new_names:
    # A pairwise diff after an added or dropped step would only repeat the shift.
    fail(2, f"steps are {new_names}, expected {old_names}")
else:
    for i, (old, new) in enumerate(zip(old_steps, new_steps)):
        name = label(old)
        want = expected_native(old) if name == NATIVE_ENV else old
        n = 3 if name == NATIVE_ENV else 2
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
