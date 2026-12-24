#!/usr/bin/env bash
# check-skip-additive.sh: the skip-if-tested and testmon wiring only adds to the three
# shared workflows. Compares python-test.yml, python-lint.yml and rust-pyo3.yml at the
# pre-change baseline commit with the working copy:
#   (1) inputs equal the baseline's plus exactly `skip-if-tested`, last, with its fixed
#       spec; python-test.yml also gains `testmon`, `testmon-data-paths` and
#       `testmon-always-run`, each with its fixed spec, immediately after `native-module`;
#       nothing else added, removed or changed
#   (2) per job, the step list is the baseline list with the new steps inserted: the
#       decision steps after the move step `Move the shared scripts out of the workspace`,
#       which sits right after the shared-scripts checkout in every job (python-lint's
#       after its new checkout; its contents are check-shared-steps.sh's), the record steps
#       last (python-test re-publishes its reports just before them), and python-lint gains
#       a shared-scripts checkout after its workspace checkout. Every baseline step equals
#       its baseline copy, except that a step after `Skip if tested` has its `if` in the
#       guarded form (no `if` becomes `${{ GUARD }}`; `X` or `${{ X }}` becomes
#       `${{ GUARD && (X) }}`, compared string-exact) and that a guarded baseline step's
#       `.kayghd-ci/.github/scripts/<file>` is compared as
#       `"$RUNNER_TEMP/kayghd-ci/.github/scripts/<file>"`; python-test's `Locate this
#       workflow's commit` and `Check out the shared scripts` have exactly their widened
#       `if`s (each also tests `inputs.testmon-always-run`); its upload step gains only
#       `id: reports` and `with.overwrite: true`. python-lint's new checkout is
#       python-test's baseline one with its own `if`. The skip-if-tested steps' contents are check-shared-steps.sh's to check; here
#       only their names and positions count. python-test's testmon steps `Testmon plan`,
#       `Restore testmon data` and `Testmon decide` sit immediately before `pytest`, and
#       `Save testmon data` immediately after the reports upload; each equals its fixed
#       mapping key for key, its `if` in the guarded form. python-test's `pytest` is its
#       guarded baseline plus exactly `env.TESTMON_ARGS`, `env.ALWAYS_RUN_ARGS` and
#       `env.ALWAYS_RUN_PATHS`, the testmon argument array and the `pytest_cmd` array with
#       its two-pass branch in `run`; `Testmon plan` also takes `env.ALWAYS_RUN` and
#       `Testmon decide` `env.ALWAYS_RUN_FILES`.
#   (3) job ids, every job key other than steps, and every workflow-level key other than
#       on.workflow_call.inputs are unchanged, except that python-test.yml's
#       on.workflow_call.outputs and job `test`'s outputs equal their fixed testmon mappings
# Every failure line starts with the workflow file name.
# BASELINE stays 5bf399f, the commit before skip-if-tested and testmon: a later change to the
# three workflows grows the allow-lists below against it.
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
import re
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
MOVE = "Move the shared scripts out of the workspace"
SHARED = "Check out the shared scripts"
UPLOAD = "Upload coverage and pyright reports"
LOCATE = "Locate this workflow's commit"
LOCATE_IF = (
    "${{ inputs.native-package != '' || inputs.native-module != '' || "
    "inputs.testmon || inputs.testmon-data-paths != '' || inputs.testmon-always-run != '' }}"
)
TEST_SHARED_IF = (
    "${{ inputs.native-package != '' || inputs.native-module != '' || "
    "inputs.testmon || inputs.testmon-data-paths != '' || inputs.testmon-always-run != '' || "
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

# python-test.yml's testmon additions, as YAML text parsed the way GitHub reads the workflow.
TESTMON_INPUTS = yaml.safe_load(
    """
testmon:
  description: >
    Select tests with pytest-testmon. schedule and workflow_dispatch runs run the
    whole suite and record; pull_request runs restore the newest record of at most
    8 days and run only the affected tests. Both measure line coverage only with the
    coverage floor off; every other event runs as without testmon. Needs
    pytest-testmon in the locked dev extra.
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
testmon-always-run:
  description: >
    With testmon, newline-separated paths or globs of test files that testmon cannot
    select (tests that read source as text, tests that run code only in a child
    process). On a selected run they run in a second pytest pass without testmon;
    on every other run they run with the suite when it collects them (keep them under
    the caller's testpaths). Bash pattern rules: * also matches /, and a directory
    names the test files under it.
  required: false
  type: string
  default: ''
"""
)

TESTMON_WORKFLOW_OUTPUTS = yaml.safe_load(
    """
testmon-selected:
  description: "'true' when pytest ran a testmon selection (a subset of the tests), else 'false'"
  value: ${{ jobs.test.outputs.testmon-selected }}
testmon-line-coverage:
  description: >
    'true' when coverage.json is line-only and the floor was not enforced (testmon
    record and selected runs): skip the floor ratchet. Else 'false'.
  value: ${{ jobs.test.outputs.testmon-line-coverage }}
"""
)

TESTMON_JOB_OUTPUTS = yaml.safe_load(
    """
testmon-selected: ${{ steps.testmon-decide.outputs.selected || 'false' }}
testmon-line-coverage: ${{ steps.testmon-decide.outputs.line-coverage || 'false' }}
"""
)

# Each step's `if` here is its unguarded form; the expectation guards it.
TESTMON_PRE_PYTEST = yaml.safe_load(
    """
- name: Testmon plan
  id: testmon-plan
  if: ${{ inputs.testmon || inputs.testmon-data-paths != '' || inputs.testmon-always-run != '' }}
  env:
    TESTMON: ${{ inputs.testmon }}
    DATA_PATHS: ${{ inputs.testmon-data-paths }}
    ALWAYS_RUN: ${{ inputs.testmon-always-run }}
    INPUTS_JSON: ${{ toJSON(inputs) }}
  run: bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon.sh" plan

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
    ALWAYS_RUN_FILES: ${{ steps.testmon-plan.outputs.always-run }}
  run: bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon.sh" decide
"""
)

TESTMON_SAVE = yaml.safe_load(
    """
- name: Save testmon data
  if: ${{ success() && inputs.testmon && steps.testmon-plan.outputs.mode == 'record' }}
  uses: actions/cache/save@v6
  with:
    path: .testmondata
    key: ${{ steps.testmon-plan.outputs.key }}
"""
)

PYTEST_ENV_ADDED = yaml.safe_load(
    """
TESTMON_ARGS: ${{ steps.testmon-decide.outputs.pytest-args }}
ALWAYS_RUN_ARGS: ${{ steps.testmon-decide.outputs.always-run-args }}
ALWAYS_RUN_PATHS: ${{ steps.testmon-decide.outputs.always-run-paths }}
"""
)

# The pytest_cmd block, at column 0 as a run's text is dedented.
PYTEST_CMD_BLOCK = (
    "# With testmon-always-run on a selected run, testmon-passes.sh runs the\n"
    "# selection, then the always-run files without testmon.\n"
    'pytest_cmd=(.venv/bin/pytest "${cov_args[@]}" "${tm_args[@]}")\n'
    'if [[ -n "$ALWAYS_RUN_PATHS" ]]; then\n'
    '  pytest_cmd=(bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon-passes.sh" "${#cov_args[@]}" "${cov_args[@]}")\n'
    "fi\n"
)

# (old, new, occurrences in the baseline pytest run) for the pytest run's plain replacements.
PYTEST_RUN_EDITS = (
    ("cov_args=()\n", 'cov_args=()\nread -ra tm_args <<<"$TESTMON_ARGS"\n', 1),
    (
        '.venv/bin/pytest "${cov_args[@]}" ${{ inputs.pytest-args }}',
        '"${pytest_cmd[@]}" ${{ inputs.pytest-args }}',
        2,
    ),
    ('if [[ "$GPU_LOCK" != true ]]; then', PYTEST_CMD_BLOCK + 'if [[ "$GPU_LOCK" != true ]]; then', 1),
)
FLOOR_COMMENT = "# which pytest-cov enforces; the workflow never passes its own."
FLOOR_COMMENT_NEW = (
    "# which pytest-cov enforces; the workflow passes none of its own,",
    "# except --cov-fail-under=0 on a testmon run.",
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


def relocated(step):
    """The step with each `.kayghd-ci/.github/scripts/<file>` in its run at its moved path."""
    run = step.get("run")
    if not isinstance(run, str):
        return step
    want = dict(step)
    want["run"] = re.sub(r'\.kayghd-ci/(\.github/scripts/[\w.-]+)', r'"$RUNNER_TEMP/kayghd-ci/\1"', run)
    return want


def guard_all(steps):
    """Each step relocated, with its `if` rewritten to the guarded form."""
    return [(label(s), with_if(relocated(s), guarded(s.get("if")))) for s in steps]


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


def expected_pytest(step):
    """The guarded baseline pytest step with the testmon edits, or None when its run drifted."""
    run = step.get("run")
    if not isinstance(run, str):
        return None
    comment = re.compile(rf"^( *){re.escape(FLOOR_COMMENT)}$", re.M)
    counts = [run.count(a) for a, _, _ in PYTEST_RUN_EDITS] + [run.count(FLOOR_COMMENT)]
    if counts != [n for _, _, n in PYTEST_RUN_EDITS] + [1] or len(comment.findall(run)) != 1:
        return None
    for a, b, _ in PYTEST_RUN_EDITS:
        run = run.replace(a, b)
    run = comment.sub(lambda m: "\n".join(m.group(1) + line for line in FLOOR_COMMENT_NEW), run)
    want = dict(step)
    want["env"] = {**(step.get("env") or {}), **PYTEST_ENV_ADDED}
    want["run"] = run
    return want


def expect_python_test(wf, job, steps, test_steps):
    head, rest = split_at(wf, job, steps, SHARED)
    head_ifs = {LOCATE: LOCATE_IF, SHARED: TEST_SHARED_IF}
    head = [(label(s), with_if(s, head_ifs[label(s)]) if label(s) in head_ifs else s) for s in head]
    names = [label(s) for s in rest]
    for name in ("pytest", UPLOAD):
        if name not in names:
            fail(wf, 2, f"job {job}: baseline has no step {name!r}")
    body = []
    for name, s in guard_all(rest):
        if name == "pytest":
            body += guard_all(TESTMON_PRE_PYTEST)
            want = expected_pytest(s)
            if want is None:
                fail(wf, 2, f"job {job}: baseline pytest run drifted")
            else:
                s = want
        if name == UPLOAD:
            s = dict(s)
            s["id"] = "reports"
            s["with"] = {**s["with"], "overwrite": True}
        body.append((name, s))
        if name == UPLOAD:
            body += guard_all(TESTMON_SAVE)
    return head + new_steps((MOVE,) + NEW_DECISION) + body + new_steps((REPUBLISH,) + NEW_RECORD)


def expect_python_lint(wf, job, steps, test_steps):
    head, rest = split_at(wf, job, steps, "actions/checkout@v7")
    shared = [s for s in test_steps if label(s) == SHARED]
    if not shared:
        fail(wf, 2, f"job {job}: baseline python-test.yml has no step {SHARED!r} to copy")
        lint_shared = None
    else:
        lint_shared = with_if(shared[0], LINT_SHARED_IF)
    head = [(label(s), s) for s in head] + [(SHARED, lint_shared)]
    head += new_steps((MOVE,))
    return head + new_steps(NEW_DECISION) + guard_all(rest) + new_steps(NEW_RECORD)


def expect_rust_pyo3(wf, job, steps, test_steps):
    head, rest = split_at(wf, job, steps, SHARED)
    head = [(label(s), s) for s in head]
    return head + new_steps((MOVE,) + NEW_DECISION) + guard_all(rest) + new_steps(NEW_RECORD)


EXPECT = {
    "python-test.yml": {"test": expect_python_test},
    "python-lint.yml": {"lint": expect_python_lint},
    "rust-pyo3.yml": {"rust": expect_rust_pyo3, "python": expect_rust_pyo3},
}


def check_inputs(wf, old_wc, new_wc):
    old_in, new_in = old_wc.get("inputs") or {}, new_wc.get("inputs") or {}
    allowed = TESTMON_INPUTS if wf == "python-test.yml" else {}
    for key, spec in old_in.items():
        if key not in new_in:
            fail(wf, 1, f"input {key!r} removed")
        elif new_in[key] != spec:
            fail(wf, 1, f"input {key!r} changed: {spec!r} -> {new_in[key]!r}")
    for key in [k for k in new_in if k not in old_in and k not in allowed and k != "skip-if-tested"]:
        fail(wf, 1, f"input {key!r} added")
    names = list(new_in)
    for offset, (key, spec) in enumerate(allowed.items(), 1):
        if key not in new_in:
            fail(wf, 1, f"input {key!r} missing")
            continue
        if new_in[key] != spec:
            fail(wf, 1, f"input {key!r} is {new_in[key]!r}, expected {spec!r}")
        if "native-module" in names and names.index(key) != names.index("native-module") + offset:
            fail(wf, 1, f"input {key!r} is not {offset} after 'native-module': inputs are {names}")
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
    if wf != "python-test.yml":
        changed(wf, "on.workflow_call.", without(old_wc, "inputs"), without(new_wc, "inputs"))
        return
    changed(
        wf,
        "on.workflow_call.",
        without(old_wc, "inputs", "outputs"),
        without(new_wc, "inputs", "outputs"),
    )
    if new_wc.get("outputs") != TESTMON_WORKFLOW_OUTPUTS:
        fail(
            wf,
            3,
            f"on.workflow_call.outputs: expected {TESTMON_WORKFLOW_OUTPUTS!r}, "
            f"got {new_wc.get('outputs')!r}",
        )


def check_jobs(wf, old_doc, new_doc, test_steps):
    old_jobs, new_jobs = old_doc.get("jobs") or {}, new_doc.get("jobs") or {}
    expect = EXPECT[wf]
    if list(old_jobs) != list(expect) or list(new_jobs) != list(expect):
        fail(wf, 3, f"job ids: old {list(old_jobs)}, new {list(new_jobs)}, expected {list(expect)}")
    for job, build in expect.items():
        old_job, new_job = old_jobs.get(job) or {}, new_jobs.get(job) or {}
        added = {"outputs": TESTMON_JOB_OUTPUTS} if (wf, job) == ("python-test.yml", "test") else {}
        for key in sorted((set(old_job) | set(new_job)) - {"steps"} - set(added)):
            if old_job.get(key) != new_job.get(key):
                fail(wf, 3, f"job {job} key {key!r} changed: {old_job.get(key)!r} -> {new_job.get(key)!r}")
        for key, value in added.items():
            if new_job.get(key) != value:
                fail(wf, 3, f"job {job} key {key!r}: expected {value!r}, got {new_job.get(key)!r}")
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
