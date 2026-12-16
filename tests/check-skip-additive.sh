#!/usr/bin/env bash
# check-skip-additive.sh: the skip-if-tested wiring only adds to the three shared workflows.
# Compares python-test.yml, python-lint.yml and rust-pyo3.yml at the pre-change baseline
# commit with the working copy:
#   (1) inputs equal the baseline's plus exactly `skip-if-tested`, last, with its fixed
#       spec; nothing else added, removed or changed
#   (2) per job, the step list is the baseline list with the new steps inserted: the
#       decision steps after the shared-scripts checkout, the record steps last (python-test
#       re-publishes its reports just before them), and python-lint gains a shared-scripts
#       checkout after its workspace checkout. Every baseline step equals its baseline copy,
#       except that a step after `Skip if tested` has its `if` in the guarded form (no `if`
#       becomes `${{ GUARD }}`; `X` or `${{ X }}` becomes `${{ GUARD && (X) }}`, compared
#       string-exact); python-test's `Check out the shared scripts` has exactly the widened
#       `if`; its upload step gains only `id: reports`. python-lint's new checkout is
#       python-test's baseline one with its own `if`. The new steps' contents are
#       check-shared-steps.sh's to check; here only their names and positions count.
#   (3) job ids, every job key other than steps, and every workflow-level key other than
#       on.workflow_call.inputs are unchanged
# Every failure line starts with the workflow file name.
# The next change to any of the three workflows rebaselines BASELINE to its own pre-change
# commit, or retires this check.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BASELINE=5bf399f
WORKFLOWS=(python-test.yml python-lint.yml rust-pyo3.yml)

if ! git -C "$REPO_DIR" cat-file -e "$BASELINE^{commit}" 2>/dev/null; then
  echo "baseline commit $BASELINE is not in this clone: run git fetch origin" >&2
  exit 1
fi

old=$(mktemp -d)
trap 'rm -rf "$old"' EXIT
for wf in "${WORKFLOWS[@]}"; do
  git -C "$REPO_DIR" show "$BASELINE:.github/workflows/$wf" >"$old/$wf" || exit 1
done

uvx --from pyyaml==6.0.2 python - "$old" "$REPO_DIR/.github/workflows" <<'PY' || exit 1
import difflib
import os
import sys

import yaml

old_dir, new_dir = sys.argv[1:3]

GUARD = "steps.tested.outputs.skip != 'true'"
NEW_DECISION = (
    "Find a PR run that tested this state",
    "Download the PR run's record and reports",
    "Skip if tested",
)
NEW_RECORD = ("Record the tested state", "Upload the tested record")
REPUBLISH = "Re-publish the PR run's reports"
SHARED = "Check out the shared scripts"
UPLOAD = "Upload coverage and pyright reports"
TEST_SHARED_IF = (
    "${{ inputs.native-package != '' || inputs.native-module != '' || "
    "(job.workflow_sha != '' && job.workflow_repository != '') }}"
)
LINT_SHARED_IF = "${{ job.workflow_sha != '' && job.workflow_repository != '' }}"
SKIP_INPUT = yaml.safe_load(
    """
description: >
  On a push to the default branch, skip this job when a green pull_request run of the
  same caller workflow already tested the same tree, shared-workflow revision, job,
  inputs and matrix leg; the summary links that run. Needs `actions: read` in the
  caller's permissions; without it the job runs in full. Recording on pull_request runs
  happens either way.
required: false
type: boolean
default: true
"""
)

failures = []


def fail(wf, n, msg):
    failures.append(f"{wf}: ({n}) {msg}")


def without(d, *keys):
    """The mapping d minus the given keys."""
    return {k: v for k, v in d.items() if k not in keys}


def label(s):
    """A step's name, or its uses when it has none."""
    if not isinstance(s, dict):
        return repr(s)
    return s.get("name", s.get("uses"))


def guarded(x):
    """The guarded form of a baseline `if` x (None when the step has none)."""
    if x is None:
        return "${{ " + GUARD + " }}"
    inner = str(x).strip()
    if inner.startswith("${{") and inner.endswith("}}"):
        inner = inner[3:-2].strip()
    return "${{ " + GUARD + " && (" + inner + ") }}"


def load(path):
    """The parsed file, or None when it is missing."""
    try:
        with open(path, encoding="utf-8") as f:
            return yaml.safe_load(f)
    except FileNotFoundError:
        return None


def on_key(doc):
    # PyYAML reads the bare `on:` key as boolean True (YAML 1.1).
    return True if True in doc else "on"


def workflow_call(doc):
    """The doc's on.workflow_call mapping, or None when it has none."""
    on = doc.get(on_key(doc))
    if not isinstance(on, dict) or not isinstance(on.get("workflow_call"), dict):
        return None
    return on["workflow_call"]


def with_if(step, value):
    """The step with its `if` replaced."""
    want = dict(step)
    want["if"] = value
    return want


def guard_all(steps):
    """Each step with its `if` rewritten to the guarded form."""
    return [(label(s), with_if(s, guarded(s.get("if")))) for s in steps]


def new_steps(names):
    """Expected entries for new steps: their names only."""
    return [(n, None) for n in names]


def compare_step(wf, job, i, want, got):
    name = label(want)
    for key in sorted(set(want) | set(got), key=str):
        want_v, got_v = want.get(key), got.get(key)
        if want_v == got_v:
            continue
        if isinstance(want_v, str) and isinstance(got_v, str):
            diff = "\n".join(
                difflib.unified_diff(
                    want_v.splitlines(), got_v.splitlines(), "expected", "got", lineterm=""
                )
            )
            fail(wf, 2, f"job {job} step {i} {name!r} key {key!r} differs:\n{diff}")
        else:
            fail(wf, 2, f"job {job} step {i} {name!r} key {key!r}: expected {want_v!r}, got {got_v!r}")


def split_at(wf, job, steps, name):
    """The baseline steps up to and including `name`, and the rest."""
    names = [label(s) for s in steps]
    if name not in names:
        fail(wf, 2, f"job {job}: baseline has no step {name!r}")
        return steps, []
    i = names.index(name) + 1
    return steps[:i], steps[i:]


def expect_python_test(wf, job, steps, test_steps):
    head, rest = split_at(wf, job, steps, SHARED)
    head = [(label(s), with_if(s, TEST_SHARED_IF) if label(s) == SHARED else s) for s in head]
    body = []
    for name, s in guard_all(rest):
        if name == UPLOAD:
            s = dict(s)
            s["id"] = "reports"
        body.append((name, s))
    return head + new_steps(NEW_DECISION) + body + new_steps((REPUBLISH,) + NEW_RECORD)


def expect_python_lint(wf, job, steps, test_steps):
    head, rest = split_at(wf, job, steps, "actions/checkout@v7")
    shared = [s for s in test_steps if label(s) == SHARED]
    if not shared:
        fail(wf, 2, f"job {job}: baseline python-test.yml has no step {SHARED!r} to copy")
        lint_shared = None
    else:
        lint_shared = with_if(shared[0], LINT_SHARED_IF)
    head = [(label(s), s) for s in head] + [(SHARED, lint_shared)]
    return head + new_steps(NEW_DECISION) + guard_all(rest) + new_steps(NEW_RECORD)


def expect_rust_pyo3(wf, job, steps, test_steps):
    head, rest = split_at(wf, job, steps, SHARED)
    head = [(label(s), s) for s in head]
    return head + new_steps(NEW_DECISION) + guard_all(rest) + new_steps(NEW_RECORD)


EXPECT = {
    "python-test.yml": {"test": expect_python_test},
    "python-lint.yml": {"lint": expect_python_lint},
    "rust-pyo3.yml": {"rust": expect_rust_pyo3, "python": expect_rust_pyo3},
}


def check_inputs(wf, old_wc, new_wc):
    old_in, new_in = old_wc.get("inputs") or {}, new_wc.get("inputs") or {}
    for key, spec in old_in.items():
        if key not in new_in:
            fail(wf, 1, f"input {key!r} removed")
        elif new_in[key] != spec:
            fail(wf, 1, f"input {key!r} changed: {spec!r} -> {new_in[key]!r}")
    for key in [k for k in new_in if k not in old_in and k != "skip-if-tested"]:
        fail(wf, 1, f"input {key!r} added")
    if "skip-if-tested" not in new_in:
        fail(wf, 1, "input 'skip-if-tested' missing")
        return
    if new_in["skip-if-tested"] != SKIP_INPUT:
        fail(wf, 1, f"input 'skip-if-tested' is {new_in['skip-if-tested']!r}, expected {SKIP_INPUT!r}")
    if list(new_in)[-1] != "skip-if-tested":
        fail(wf, 1, f"input 'skip-if-tested' is not last: inputs are {list(new_in)}")


def changed(wf, path, old, new):
    for key in sorted(set(old) | set(new), key=str):
        if old.get(key) != new.get(key):
            fail(wf, 3, f"workflow key {path}{key} changed")


def check_workflow_keys(wf, old_doc, new_doc, old_wc, new_wc):
    old_on_k, new_on_k = on_key(old_doc), on_key(new_doc)
    changed(wf, "", without(old_doc, "jobs", old_on_k), without(new_doc, "jobs", new_on_k))
    old_on, new_on = old_doc.get(old_on_k), new_doc.get(new_on_k)
    if isinstance(old_on, dict) and isinstance(new_on, dict):
        changed(wf, "on.", without(old_on, "workflow_call"), without(new_on, "workflow_call"))
    elif old_on != new_on:
        fail(wf, 3, "workflow key on changed")
    changed(wf, "on.workflow_call.", without(old_wc, "inputs"), without(new_wc, "inputs"))


def check_jobs(wf, old_doc, new_doc, test_steps):
    old_jobs, new_jobs = old_doc.get("jobs") or {}, new_doc.get("jobs") or {}
    expect = EXPECT[wf]
    if list(old_jobs) != list(expect) or list(new_jobs) != list(expect):
        fail(wf, 3, f"job ids: old {list(old_jobs)}, new {list(new_jobs)}, expected {list(expect)}")
    for job, build in expect.items():
        old_job, new_job = old_jobs.get(job) or {}, new_jobs.get(job) or {}
        for key in sorted((set(old_job) | set(new_job)) - {"steps"}):
            if old_job.get(key) != new_job.get(key):
                fail(wf, 3, f"job {job} key {key!r} changed: {old_job.get(key)!r} -> {new_job.get(key)!r}")
        old_steps, got_steps = old_job.get("steps") or [], new_job.get("steps") or []
        if not all(isinstance(s, dict) for s in old_steps + got_steps):
            fail(wf, 2, f"job {job}: a step is not a mapping")
            continue
        want = build(wf, job, old_steps, test_steps)
        want_names = [n for n, _ in want]
        got_names = [label(s) for s in got_steps]
        if want_names != got_names:
            # A pairwise diff after an added or dropped step would only repeat the shift.
            fail(wf, 2, f"job {job} steps are {got_names}, expected {want_names}")
            continue
        for i, ((_, w), g) in enumerate(zip(want, got_steps)):
            if w is not None:
                compare_step(wf, job, i, w, g)


old_test = load(os.path.join(old_dir, "python-test.yml"))
try:
    test_steps = old_test["jobs"]["test"]["steps"]
except (TypeError, KeyError):
    test_steps = []

for wf in EXPECT:
    old_doc, new_doc = load(os.path.join(old_dir, wf)), load(os.path.join(new_dir, wf))
    if not isinstance(old_doc, dict) or not isinstance(new_doc, dict):
        which = f"baseline {wf}" if not isinstance(old_doc, dict) else wf
        fail(wf, 3, f"{which} is missing or not a mapping")
        continue
    old_wc, new_wc = workflow_call(old_doc), workflow_call(new_doc)
    if old_wc is None or new_wc is None:
        # Every other assertion would only repeat this one.
        which = f"baseline {wf}" if old_wc is None else wf
        fail(wf, 1, f"{which} has no on.workflow_call")
        continue
    check_inputs(wf, old_wc, new_wc)
    check_workflow_keys(wf, old_doc, new_doc, old_wc, new_wc)
    check_jobs(wf, old_doc, new_doc, test_steps)

for line in failures:
    print(line)
sys.exit(1 if failures else 0)
PY

echo "check-skip-additive.sh: ok"
