#!/usr/bin/env bash
# check-shared-steps.sh: the steps named "Locate this workflow's commit" and "Check out
# the shared scripts" in python-test.yml equal, key for key except `if`, their copies in
# every job of rust-pyo3.yml, so the one checkout recipe stays the same in both
# workflows. python-test.yml and each rust-pyo3.yml job must carry both steps.
# The step "Native build env" in python-test.yml equals, key for key except `if`, the
# one in rust-pyo3.yml job `python`, and sits after "Check out the shared scripts" and
# before the install step (`uv sync (locked)` in python-test.yml, `Build and install`
# in rust-pyo3.yml). No workflow-level or job-level env in rust-pyo3.yml sets a
# MATURIN_ key. python-lint.yml job `lint` carries "Check out the shared scripts" equal,
# key for key except `if`, to python-test.yml's; "Locate this workflow's commit" is
# required only in python-test.yml and rust-pyo3.yml.
# The five skip-if-tested steps ("Find a PR run that tested this state", "Download the
# PR run's record and reports", "Skip if tested", "Record the tested state", "Upload the
# tested record") sit in python-test.yml `test`, python-lint.yml `lint` and rust-pyo3.yml
# `rust` and `python`, equal key for key to python-test.yml's, except, on "Find a PR run
# that tested this state" and "Record the tested state" only, `env.TESTED_JOB` (the
# `<workflow file>:<job id>` of the job, required there), and on the record step only,
# `env.REPORTS_ID` (python-test.yml reads the reports step's artifact id; every other job
# sets '') and `env.SELECTION` (python-test.yml reads the testmon selection, `full` when
# there is none; every other job sets ''). In python-test.yml the find and decide steps
# carry no `if`, the `if` of the download, record and upload steps is pinned, the upload
# step's `with.name` is pinned to the record step's record-name output, and "Re-publish the
# PR run's reports" (python-test.yml only) is pinned key for key. The cache steps' hosted-only
# `if` also requires that the job was not skipped as already tested.
# In rust-pyo3.yml, job `python` carries the steps "Cargo workspaces for the cache
# (GitHub-hosted)" and "rust-cache (GitHub-hosted)", each equal key for key, `if`
# included, to the step of the same name in job `rust`, where both are skipped on
# self-hosted runners. In job `python` both come after "Set up Rust", the workspaces
# step before the rust-cache step, and both before "Build and install".
# coverage-gates.yml job `gate` carries both shared steps equal, key for key except `if`,
# to python-test.yml's, and neither carries an `if`. Its steps are ordered: the workspace
# checkout (the first step, `actions/checkout@v7`, unnamed), "Locate this workflow's
# commit", "Check out the shared scripts", "Move the shared scripts out of the workspace",
# "Download the test job's reports", then "Coverage gates", which is the last step.
# Each of the five jobs (python-test.yml `test`, rust-pyo3.yml `rust` and `python`,
# python-lint.yml `lint`, coverage-gates.yml `gate`) carries one "Move the shared scripts
# out of the workspace" step, immediately after "Check out the shared scripts", equal key
# for key except `if` to the MOVE_STEP contract pinned in this file; its `if` equals that
# job's checkout `if`. In coverage-gates.yml the step carries no `if`.
# Both python-test.yml steps that upload `reports` set `overwrite: true`: a run keeps one
# `reports`, so a re-run's readers never get an earlier attempt's.
# No step of any job of the four workflows has a `run` that names `.kayghd-ci/`: the
# scripts are called at "$RUNNER_TEMP/kayghd-ci/.github/scripts/<file>".
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

uvx --from pyyaml==6.0.2 python - \
  "$REPO_DIR/.github/workflows/python-test.yml" \
  "$REPO_DIR/.github/workflows/rust-pyo3.yml" \
  "$REPO_DIR/.github/workflows/python-lint.yml" \
  "$REPO_DIR/.github/workflows/coverage-gates.yml" <<'PY' || exit 1
import sys

import yaml

SHARED = ("Locate this workflow's commit", "Check out the shared scripts")
NATIVE_ENV = "Native build env"
CHECKOUT = SHARED[1]

failures = []


def load(path):
    """The parsed workflow, or None when it is missing or not a mapping."""
    try:
        with open(path, encoding="utf-8") as f:
            doc = yaml.safe_load(f)
    except FileNotFoundError:
        return None
    return doc if isinstance(doc, dict) else None


def shared_steps(job, names=SHARED, drop=("if",)):
    """The job's steps among `names`, by name, minus the keys in `drop` (default `if`)."""
    found = {}
    for step in job.get("steps") or []:
        if step.get("name") in names:
            found[step["name"]] = {k: v for k, v in step.items() if k not in drop}
    return found


py_path, rust_path, lint_path, gates_path = sys.argv[1:5]
py_doc, rust_doc, lint_doc, gates_doc = (
    load(py_path),
    load(rust_path),
    load(lint_path),
    load(gates_path),
)
for path, doc in (
    (py_path, py_doc),
    (rust_path, rust_doc),
    (lint_path, lint_doc),
    (gates_path, gates_doc),
):
    if doc is None:
        print(f"{path} is missing or not a mapping")
        sys.exit(1)

py_jobs = py_doc.get("jobs") or {}
if "test" not in py_jobs:
    print("python-test.yml has no job 'test'")
    sys.exit(1)
reference = shared_steps(py_jobs["test"])
for name in SHARED:
    if name not in reference:
        failures.append(f"python-test.yml job 'test' has no step {name!r}")

rust_jobs = rust_doc.get("jobs") or {}
if not rust_jobs:
    failures.append("rust-pyo3.yml has no jobs")
for job_id, job in rust_jobs.items():
    copies = shared_steps(job)
    for name in SHARED:
        if name not in copies:
            failures.append(f"rust-pyo3.yml job {job_id!r} has no step {name!r}")
        elif name in reference and copies[name] != reference[name]:
            failures.append(
                f"rust-pyo3.yml job {job_id!r} step {name!r} differs from python-test.yml: "
                f"expected {reference[name]!r}, got {copies[name]!r}"
            )

lint_jobs = lint_doc.get("jobs") or {}
if "lint" not in lint_jobs:
    failures.append("python-lint.yml has no job 'lint'")
else:
    lint_copy = shared_steps(lint_jobs["lint"], (CHECKOUT,))
    if CHECKOUT not in lint_copy:
        failures.append(f"python-lint.yml job 'lint' has no step {CHECKOUT!r}")
    elif CHECKOUT in reference and lint_copy[CHECKOUT] != reference[CHECKOUT]:
        failures.append(
            f"python-lint.yml job 'lint' step {CHECKOUT!r} differs from python-test.yml: "
            f"expected {reference[CHECKOUT]!r}, got {lint_copy[CHECKOUT]!r}"
        )


def step_names(job):
    """The job's step names in order (None for an unnamed step)."""
    return [step.get("name") for step in job.get("steps") or []]


def check_move(where, job):
    """The job's move step: one copy, right after the checkout, equal to MOVE_STEP but for `if`."""
    steps = job.get("steps") or []
    moves = [i for i, s in enumerate(steps) if s.get("name") == MOVE]
    if not moves:
        failures.append(f"{where} has no step {MOVE!r}")
        return
    if len(moves) > 1:
        failures.append(f"{where} must have exactly one step {MOVE!r}")
        return
    step = steps[moves[0]]
    checkouts = [i for i, s in enumerate(steps) if s.get("name") == CHECKOUT]
    if checkouts and moves[0] != checkouts[0] + 1:
        failures.append(f"{where} step {MOVE!r} must come immediately after {CHECKOUT!r}")
    got = {k: v for k, v in step.items() if k != "if"}
    if got != MOVE_STEP:
        failures.append(
            f"{where} step {MOVE!r} differs from the contract: "
            f"expected {MOVE_STEP!r}, got {got!r}"
        )
    if checkouts and step.get("if") != steps[checkouts[0]].get("if"):
        failures.append(f"{where} step {MOVE!r} if must equal its {CHECKOUT!r} if")


def check_order(where, job, before):
    """Fail unless NATIVE_ENV sits after CHECKOUT and before the step named `before`."""
    names = step_names(job)
    if NATIVE_ENV not in names:
        return
    for other in (CHECKOUT, before):
        if other not in names:
            failures.append(f"{where} has no step {other!r} to order {NATIVE_ENV!r} against")
            return
    if not names.index(CHECKOUT) < names.index(NATIVE_ENV) < names.index(before):
        failures.append(
            f"{where}: {NATIVE_ENV!r} must come after {CHECKOUT!r} and before {before!r}"
        )


py_native = shared_steps(py_jobs["test"], (NATIVE_ENV,)).get(NATIVE_ENV)
rust_native = shared_steps(rust_jobs.get("python") or {}, (NATIVE_ENV,)).get(NATIVE_ENV)
if py_native is None:
    failures.append(f"python-test.yml job 'test' has no step {NATIVE_ENV!r}")
if rust_native is None:
    failures.append(f"rust-pyo3.yml job 'python' has no step {NATIVE_ENV!r}")
if py_native is not None and rust_native is not None and py_native != rust_native:
    failures.append(
        f"rust-pyo3.yml job 'python' step {NATIVE_ENV!r} differs from python-test.yml: "
        f"expected {py_native!r}, got {rust_native!r}"
    )
check_order("python-test.yml job 'test'", py_jobs["test"], "uv sync (locked)")
check_order("rust-pyo3.yml job 'python'", rust_jobs.get("python") or {}, "Build and install")

CACHE_WS = "Cargo workspaces for the cache (GitHub-hosted)"
CACHE = "rust-cache (GitHub-hosted)"
HOSTED_ONLY = "${{ steps.tested.outputs.skip != 'true' && (runner.environment != 'self-hosted') }}"


rust_cache = shared_steps(rust_jobs.get("rust") or {}, (CACHE_WS, CACHE), drop=())
python_cache = shared_steps(rust_jobs.get("python") or {}, (CACHE_WS, CACHE), drop=())
for name in (CACHE_WS, CACHE):
    if name not in rust_cache:
        failures.append(f"rust-pyo3.yml job 'rust' has no step {name!r}")
        continue
    if rust_cache[name].get("if") != HOSTED_ONLY:
        failures.append(
            f"rust-pyo3.yml job 'rust' step {name!r} must have if: {HOSTED_ONLY!r}, "
            f"got {rust_cache[name].get('if')!r}"
        )
    if name not in python_cache:
        failures.append(f"rust-pyo3.yml job 'python' has no step {name!r}")
    elif python_cache[name] != rust_cache[name]:
        failures.append(
            f"rust-pyo3.yml job 'python' step {name!r} differs from job 'rust': "
            f"expected {rust_cache[name]!r}, got {python_cache[name]!r}"
        )
py_names = step_names(rust_jobs.get("python") or {})
chain = ["Set up Rust", CACHE_WS, CACHE, "Build and install"]
for n in chain:
    if n not in py_names:
        failures.append(
            f"rust-pyo3.yml job 'python' has no step {n!r} to order the cache steps against"
        )
if all(n in py_names for n in chain):
    if [py_names.index(n) for n in chain] != sorted(py_names.index(n) for n in chain):
        failures.append(f"rust-pyo3.yml job 'python': steps must be ordered {chain!r}")

FIND, DOWNLOAD, DECIDE, RECORD, UPLOAD = NEW_STEPS = (
    "Find a PR run that tested this state",
    "Download the PR run's record and reports",
    "Skip if tested",
    "Record the tested state",
    "Upload the tested record",
)
PINNED_IF = {
    DOWNLOAD: "${{ steps.tested-find.outputs.match == 'true' }}",
    RECORD: "${{ success() && github.event_name == 'pull_request' }}",
    UPLOAD: (
        "${{ success() && github.event_name == 'pull_request' "
        "&& steps.tested-record.outputs.record-name != '' }}"
    ),
}
PINNED_NAME = {UPLOAD: "${{ steps.tested-record.outputs.record-name }}"}
REPORTS_ID = "${{ steps.reports.outputs.artifact-id }}"
SELECTION = "${{ steps.testmon-decide.outputs.selection || 'full' }}"
REPUBLISH = "Re-publish the PR run's reports"
REPUBLISH_STEP = {
    "name": REPUBLISH,
    "if": "${{ steps.tested.outputs.skip == 'true' && steps.tested.outputs.reports-dir != '' }}",
    "uses": "actions/upload-artifact@v7",
    "with": {
        "name": "reports",
        "path": "${{ steps.tested.outputs.reports-dir }}",
        "retention-days": 14,
        "if-no-files-found": "error",
        "overwrite": True,
    },
}
MOVE = "Move the shared scripts out of the workspace"
MOVE_STEP = {
    "name": MOVE,
    "run": 'rm -rf "${RUNNER_TEMP:?}/kayghd-ci"\nmv .kayghd-ci "$RUNNER_TEMP/kayghd-ci"\n',
}
# The env keys that differ per job, by step name.
PER_JOB_ENV = {FIND: ("TESTED_JOB",), RECORD: ("TESTED_JOB", "REPORTS_ID", "SELECTION")}


def new_steps(job):
    """The job's skip-if-tested steps by name, the full step mapping each."""
    return shared_steps(job, NEW_STEPS, drop=())


def common(step):
    """The step minus the env keys that differ per job for that step."""
    drop = PER_JOB_ENV.get(step.get("name"), ())
    env = {k: v for k, v in (step.get("env") or {}).items() if k not in drop}
    rest = {k: v for k, v in step.items() if k != "env"}
    return {**rest, **({"env": env} if "env" in step else {})}


py_new = new_steps(py_jobs["test"])
for name in (FIND, DECIDE):
    if name in py_new and "if" in py_new[name]:
        failures.append(
            f"python-test.yml job 'test' step {name!r} must have no if, "
            f"got {py_new[name]['if']!r}"
        )
py_republish = [s for s in py_jobs["test"].get("steps") or [] if s.get("name") == REPUBLISH]
if len(py_republish) != 1:
    failures.append(f"python-test.yml job 'test' must have exactly one step {REPUBLISH!r}")
elif py_republish[0] != REPUBLISH_STEP:
    failures.append(
        f"python-test.yml job 'test' step {REPUBLISH!r} differs from the contract: "
        f"expected {REPUBLISH_STEP!r}, got {py_republish[0]!r}"
    )
for name, want in PINNED_IF.items():
    if name in py_new and py_new[name].get("if") != want:
        failures.append(
            f"python-test.yml job 'test' step {name!r} must have if: {want!r}, "
            f"got {py_new[name].get('if')!r}"
        )
for name, want in PINNED_NAME.items():
    if name in py_new and (py_new[name].get("with") or {}).get("name") != want:
        failures.append(
            f"python-test.yml job 'test' step {name!r} must have with.name: {want!r}, "
            f"got {(py_new[name].get('with') or {}).get('name')!r}"
        )
uploads = [
    s
    for s in py_jobs["test"].get("steps") or []
    if str(s.get("uses", "")).startswith("actions/upload-artifact@")
    and (s.get("with") or {}).get("name") == "reports"
]
if len(uploads) != 2:
    failures.append(f"python-test.yml job 'test' must upload `reports` in 2 steps, got {len(uploads)}")
for step in uploads:
    if step["with"].get("overwrite") is not True:
        failures.append(
            f"python-test.yml job 'test' step {step.get('name')!r} must have with.overwrite: true"
        )
if RECORD in py_new and (py_new[RECORD].get("env") or {}).get("REPORTS_ID") != REPORTS_ID:
    failures.append(
        f"python-test.yml job 'test' step {RECORD!r} env.REPORTS_ID must be {REPORTS_ID!r}"
    )
for file_name, jobs in (
    ("python-test.yml", {"test": py_jobs["test"]}),
    ("python-lint.yml", {"lint": lint_jobs.get("lint") or {}}),
    ("rust-pyo3.yml", {j: rust_jobs.get(j) or {} for j in ("rust", "python")}),
):
    for job_id, job in jobs.items():
        where = f"{file_name} job {job_id!r}"
        check_move(where, job)
        have = new_steps(job)
        for name in NEW_STEPS:
            if name not in have:
                failures.append(f"{where} has no step {name!r}")
                continue
            step = have[name]
            env = step.get("env") or {}
            want_job = f"{file_name}:{job_id}"
            if name in (FIND, RECORD) and env.get("TESTED_JOB") != want_job:
                failures.append(
                    f"{where} step {name!r} env.TESTED_JOB must be {want_job!r}, "
                    f"got {env.get('TESTED_JOB')!r}"
                )
            if name == RECORD:
                want_id = REPORTS_ID if file_name == "python-test.yml" else ""
                if env.get("REPORTS_ID") != want_id:
                    failures.append(
                        f"{where} step {name!r} env.REPORTS_ID must be {want_id!r}, "
                        f"got {env.get('REPORTS_ID')!r}"
                    )
                want_sel = SELECTION if file_name == "python-test.yml" else ""
                if env.get("SELECTION") != want_sel:
                    failures.append(
                        f"{where} step {name!r} env.SELECTION must be {want_sel!r}, "
                        f"got {env.get('SELECTION')!r}"
                    )
            if name in py_new and common(step) != common(py_new[name]):
                failures.append(
                    f"{where} step {name!r} differs from python-test.yml: "
                    f"expected {common(py_new[name])!r}, got {common(step)!r}"
                )

gate_job = (gates_doc.get("jobs") or {}).get("gate")
if gate_job is None:
    failures.append("coverage-gates.yml has no job 'gate'")
else:
    gate_steps = gate_job.get("steps") or []
    gate_copies = shared_steps(gate_job)
    for name in SHARED:
        if name not in gate_copies:
            failures.append(f"coverage-gates.yml job 'gate' has no step {name!r}")
        elif name in reference and gate_copies[name] != reference[name]:
            failures.append(
                f"coverage-gates.yml job 'gate' step {name!r} differs from python-test.yml: "
                f"expected {reference[name]!r}, got {gate_copies[name]!r}"
            )
    for step in gate_steps:
        if step.get("name") in SHARED + (MOVE,) and "if" in step:
            failures.append(
                f"coverage-gates.yml job 'gate' step {step['name']!r} must have no if, "
                f"got {step['if']!r}"
            )
    DOWNLOAD_REPORTS = "Download the test job's reports"
    GATES = "Coverage gates"
    gate_names = step_names(gate_job)
    check_move("coverage-gates.yml job 'gate'", gate_job)
    chain = [SHARED[0], SHARED[1], MOVE, DOWNLOAD_REPORTS, GATES]
    missing = [n for n in chain if n not in gate_names]
    for n in missing:
        failures.append(f"coverage-gates.yml job 'gate' has no step {n!r}")
    first = gate_steps[0] if gate_steps else {}
    if first.get("uses") != "actions/checkout@v7":
        failures.append(
            "coverage-gates.yml job 'gate': the first step must be the workspace "
            f"checkout 'actions/checkout@v7', got {first.get('uses')!r}"
        )
    if not missing:
        idx = [gate_names.index(n) for n in chain]
        if idx != sorted(idx) or idx[-1] != len(gate_names) - 1:
            failures.append(
                f"coverage-gates.yml job 'gate': steps must be ordered {chain!r}, "
                f"with {GATES!r} last"
            )

for where, env in [("rust-pyo3.yml", rust_doc.get("env"))] + [
    (f"rust-pyo3.yml job {job_id!r}", job.get("env")) for job_id, job in rust_jobs.items()
]:
    if isinstance(env, dict):
        for key in env:
            if str(key).startswith("MATURIN_"):
                failures.append(f"{where} env sets {key}: it comes from maturin-env.sh")

for file_name, doc in (
    ("python-test.yml", py_doc),
    ("rust-pyo3.yml", rust_doc),
    ("python-lint.yml", lint_doc),
    ("coverage-gates.yml", gates_doc),
):
    for job_id, job in (doc.get("jobs") or {}).items():
        for step in job.get("steps") or []:
            run = step.get("run")
            if isinstance(run, str) and ".kayghd-ci/" in run:
                failures.append(
                    f"{file_name} job {job_id!r} step {step.get('name')!r} run names "
                    '.kayghd-ci/: call the scripts at "$RUNNER_TEMP/kayghd-ci/.github/scripts/"'
                )

for line in failures:
    print(line)
sys.exit(1 if failures else 0)
PY

echo "check-shared-steps.sh: ok"
