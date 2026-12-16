#!/usr/bin/env bash
# check-python-test-additive.sh: a caller of python-test.yml that leaves testmon and
# testmon-data-paths unset runs the baseline steps unchanged. Compares the workflow at the
# pre-change baseline commit with the working copy, allowing exactly the testmon additions:
#   (1) the inputs are the baseline's, in order, followed by exactly testmon and
#       testmon-data-paths, each equal to its expected mapping; no baseline input is
#       removed or changed
#   (2) the step labels are the baseline's with `Testmon plan`, `Restore testmon data` and
#       `Testmon decide` inserted immediately before `pytest` and `Save testmon data`
#       appended last; each new step equals its expected mapping key for key, and its `if`
#       is false for a caller with both inputs at default: it is `inputs.testmon`, has
#       `inputs.testmon &&` as a conjunct, or is `inputs.testmon || inputs.testmon-data-paths != ''`
#   (3) every baseline step equals its baseline copy, except that `Locate this workflow's
#       commit` and `Check out the shared scripts` differ only in `if`, and `pytest` gains
#       exactly TESTMON_ARGS in `env` and the testmon argument array in `run`
#   (4) the job id, every job key, and every workflow-level key are unchanged, except
#       on.workflow_call.inputs, an added on.workflow_call.outputs and an added job
#       outputs, the two equal to their expected mappings
# The next change to python-test.yml rebaselines BASELINE to its own pre-change
# commit, or retires this check.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BASELINE=5bf399f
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
import re
import sys

import yaml

old_path, new_path = sys.argv[1:3]

# The expected additions, as YAML text parsed the way GitHub reads the workflow.
NEW_INPUTS = yaml.safe_load(
    """
testmon:
  description: >
    Select tests with pytest-testmon. schedule and workflow_dispatch runs run the
    whole suite and record; pull_request runs restore the newest record of at most
    8 days and run only the affected tests, with the coverage floor off; every other
    event runs as without testmon. Needs pytest-testmon in the locked dev extra.
  required: false
  type: boolean
  default: false
testmon-data-paths:
  description: >
    With testmon, newline-separated globs of non-Python files the tests read; a pull
    request that changes any of them runs the whole suite. Bash pattern rules: * also
    matches /.
  required: false
  type: string
  default: ''
"""
)

WORKFLOW_OUTPUTS = yaml.safe_load(
    """
testmon-selected:
  description: "'true' when pytest ran a testmon selection (coverage floor off), else 'false'"
  value: ${{ jobs.test.outputs.testmon-selected }}
"""
)

JOB_OUTPUTS = yaml.safe_load(
    """
testmon-selected: ${{ steps.testmon-decide.outputs.selected || 'false' }}
"""
)

PRE_PYTEST_STEPS = yaml.safe_load(
    """
- name: Testmon plan
  id: testmon-plan
  if: ${{ inputs.testmon || inputs.testmon-data-paths != '' }}
  env:
    TESTMON: ${{ inputs.testmon }}
    DATA_PATHS: ${{ inputs.testmon-data-paths }}
    INPUTS_JSON: ${{ toJSON(inputs) }}
  run: bash .kayghd-ci/.github/scripts/testmon.sh plan

- name: Restore testmon data
  id: testmon-restore
  if: ${{ inputs.testmon && steps.testmon-plan.outputs.mode == 'select' }}
  uses: actions/cache/restore@v6
  with:
    path: .testmondata
    key: ${{ steps.testmon-plan.outputs.key }}
    restore-keys: ${{ steps.testmon-plan.outputs.prefix }}

- name: Testmon decide
  id: testmon-decide
  if: ${{ inputs.testmon }}
  env:
    MODE: ${{ steps.testmon-plan.outputs.mode }}
    REASON: ${{ steps.testmon-plan.outputs.reason }}
    PREFIX: ${{ steps.testmon-plan.outputs.prefix }}
    MATCHED: ${{ steps.testmon-restore.outputs.cache-matched-key }}
    COVERAGE: ${{ inputs.coverage }}
  run: bash .kayghd-ci/.github/scripts/testmon.sh decide
"""
)

LAST_STEPS = yaml.safe_load(
    """
- name: Save testmon data
  if: ${{ success() && inputs.testmon && steps.testmon-plan.outputs.mode == 'record' }}
  uses: actions/cache/save@v6
  with:
    path: .testmondata
    key: ${{ steps.testmon-plan.outputs.key }}
"""
)

SCRIPTS_IF = yaml.safe_load(
    """
if: ${{ inputs.native-package != '' || inputs.native-module != '' || inputs.testmon || inputs.testmon-data-paths != '' }}
"""
)["if"]
SCRIPTS_STEPS = ("Locate this workflow's commit", "Check out the shared scripts")

PYTEST_ENV_ADDED = yaml.safe_load(
    """
TESTMON_ARGS: ${{ steps.testmon-decide.outputs.pytest-args }}
"""
)

# (old, new, occurrences in the baseline pytest run) for the pytest run's plain replacements.
PYTEST_RUN_EDITS = (
    ("cov_args=()\n", 'cov_args=()\nread -ra tm_args <<<"$TESTMON_ARGS"\n', 1),
    (
        '"${cov_args[@]}" ${{ inputs.pytest-args }}',
        '"${cov_args[@]}" "${tm_args[@]}" ${{ inputs.pytest-args }}',
        2,
    ),
)
FLOOR_COMMENT = "# which pytest-cov enforces; the workflow never passes its own."
FLOOR_COMMENT_NEW = (
    "# which pytest-cov enforces; the workflow passes none of its own,",
    "# except --cov-fail-under=0 on a testmon-selected run.",
)

PLAN_IF = "inputs.testmon || inputs.testmon-data-paths != ''"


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


def gated_on_testmon(cond):
    """Whether the step condition is false when testmon and testmon-data-paths are unset."""
    m = re.fullmatch(r"\$\{\{\s*(.*?)\s*\}\}", cond) if isinstance(cond, str) else None
    if m is None:
        return False
    expr = m.group(1)
    return expr == "inputs.testmon" or "inputs.testmon &&" in expr or expr == PLAN_IF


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


# (1) inputs: the baseline's, then exactly the new ones, in order
old_in, new_in = old_wc.get("inputs") or {}, new_wc.get("inputs") or {}
want_in = {**old_in, **NEW_INPUTS}
for key, spec in want_in.items():
    what = "removed" if key in old_in else "missing"
    if key not in new_in:
        fail(1, f"input {key!r} {what}")
    elif new_in[key] != spec:
        fail(1, f"input {key!r} changed: expected {spec!r}, got {new_in[key]!r}")
for key in sorted(set(new_in) - set(want_in)):
    fail(1, f"input {key!r} added")
if set(new_in) == set(want_in) and list(new_in) != list(want_in):
    fail(1, f"inputs are in order {list(new_in)}, expected {list(want_in)}")


# (4) every workflow-level key but jobs, on.workflow_call.inputs and .outputs: name, env,
# defaults, permissions, concurrency, other triggers, workflow_call secrets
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
changed(
    "on.workflow_call.",
    without(old_wc, "inputs", "outputs"),
    without(new_wc, "inputs", "outputs"),
)
if new_wc.get("outputs") != WORKFLOW_OUTPUTS:
    fail(
        4,
        f"on.workflow_call.outputs: expected {WORKFLOW_OUTPUTS!r}, got {new_wc.get('outputs')!r}",
    )

# (4) job id, env, runs-on, timeout-minutes (every job key but steps and outputs)
old_jobs, new_jobs = old_doc.get("jobs") or {}, new_doc.get("jobs") or {}
if list(old_jobs) != ["test"] or list(new_jobs) != ["test"]:
    fail(4, f"job ids: old {list(old_jobs)}, new {list(new_jobs)}, expected ['test']")
old_job, new_job = old_jobs.get("test", {}), new_jobs.get("test", {})
for key in sorted((set(old_job) | set(new_job)) - {"steps", "outputs"}):
    if old_job.get(key) != new_job.get(key):
        fail(4, f"job key {key!r} changed: {old_job.get(key)!r} -> {new_job.get(key)!r}")
if new_job.get("outputs") != JOB_OUTPUTS:
    fail(4, f"job outputs: expected {JOB_OUTPUTS!r}, got {new_job.get('outputs')!r}")

old_steps = old_job.get("steps", [])
new_steps = new_job.get("steps", [])


def expected_pytest(old):
    """The new form of the pytest step, or None when its baseline run has drifted."""
    run = old.get("run")
    if not isinstance(run, str):
        return None
    comment = re.compile(rf"^( *){re.escape(FLOOR_COMMENT)}$", re.M)
    counts = [run.count(a) for a, _, _ in PYTEST_RUN_EDITS] + [run.count(FLOOR_COMMENT)]
    if counts != [n for _, _, n in PYTEST_RUN_EDITS] + [1] or len(comment.findall(run)) != 1:
        return None
    for a, b, _ in PYTEST_RUN_EDITS:
        run = run.replace(a, b)
    run = comment.sub(lambda m: "\n".join(m.group(1) + line for line in FLOOR_COMMENT_NEW), run)
    want = dict(old)
    want["env"] = {**(old.get("env") or {}), **PYTEST_ENV_ADDED}
    want["run"] = run
    return want


def expected_step(old):
    """The new form of a baseline step, and its assertion number."""
    name = label(old)
    if name in SCRIPTS_STEPS:
        return {**old, "if": SCRIPTS_IF}
    if name == "pytest":
        want = expected_pytest(old)
        if want is None:
            fail(3, "baseline pytest run drifted")
            return old
        return want
    return old


def compare(n, i, name, want, new):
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


# (2) the new steps sit where allowed and equal their expected form; (3) the baseline
# steps equal their baseline copy except the allowed edits
old_names = [label(s) for s in old_steps]
if "pytest" not in old_names:
    fail(3, "baseline has no pytest step")
    want_steps = [(s, 3) for s in old_steps]
else:
    at = old_names.index("pytest")
    want_steps = (
        [(s, 3) for s in old_steps[:at]]
        + [(s, 2) for s in PRE_PYTEST_STEPS]
        + [(s, 3) for s in old_steps[at:]]
        + [(s, 2) for s in LAST_STEPS]
    )
want_names = [label(s) for s, _ in want_steps]
new_names = [label(s) for s in new_steps]
if want_names != new_names:
    # A pairwise diff after an added or dropped step would only repeat the shift.
    fail(2, f"steps are {new_names}, expected {want_names}")
else:
    for i, ((ref, n), new) in enumerate(zip(want_steps, new_steps)):
        name = label(ref)
        if n == 2:
            if not gated_on_testmon(new.get("if")):
                fail(2, f"step {i} {name!r} if {new.get('if')!r} is not gated on inputs.testmon")
            compare(2, i, name, ref, new)
        else:
            compare(3, i, name, expected_step(ref), new)

for line in sorted(failures, key=lambda f: f[:3]):
    print(line)
sys.exit(1 if failures else 0)
PY

echo "check-python-test-additive.sh: ok"
