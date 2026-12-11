#!/usr/bin/env bash
# check-shared-steps.sh: the steps named "Locate this workflow's commit" and "Check out
# the shared scripts" in python-test.yml equal, key for key except `if`, their copies in
# every job of rust-pyo3.yml, so the one checkout recipe stays the same in both
# workflows. python-test.yml and each rust-pyo3.yml job must carry both steps.
# The step "Native build env" in python-test.yml equals, key for key except `if`, the
# one in rust-pyo3.yml job `python`, and sits after "Check out the shared scripts" and
# before the install step (`uv sync (locked)` in python-test.yml, `Build and install`
# in rust-pyo3.yml). No workflow-level or job-level env in rust-pyo3.yml sets a
# MATURIN_ key.
# In rust-pyo3.yml, job `python` carries the steps "Cargo workspaces for the cache
# (GitHub-hosted)" and "rust-cache (GitHub-hosted)", each equal key for key, `if`
# included, to the step of the same name in job `rust`, where both are skipped on
# self-hosted runners. In job `python` both come after "Set up Rust", the workspaces
# step before the rust-cache step, and both before "Build and install".
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

uvx --from pyyaml==6.0.2 python - \
  "$REPO_DIR/.github/workflows/python-test.yml" \
  "$REPO_DIR/.github/workflows/rust-pyo3.yml" <<'PY' || exit 1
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


py_path, rust_path = sys.argv[1:3]
py_doc, rust_doc = load(py_path), load(rust_path)
for path, doc in ((py_path, py_doc), (rust_path, rust_doc)):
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


def step_names(job):
    """The job's step names in order (None for an unnamed step)."""
    return [step.get("name") for step in job.get("steps") or []]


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
HOSTED_ONLY = "${{ runner.environment != 'self-hosted' }}"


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

for where, env in [("rust-pyo3.yml", rust_doc.get("env"))] + [
    (f"rust-pyo3.yml job {job_id!r}", job.get("env")) for job_id, job in rust_jobs.items()
]:
    if isinstance(env, dict):
        for key in env:
            if str(key).startswith("MATURIN_"):
                failures.append(f"{where} env sets {key}: it comes from maturin-env.sh")

for line in failures:
    print(line)
sys.exit(1 if failures else 0)
PY

echo "check-shared-steps.sh: ok"
