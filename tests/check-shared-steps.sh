#!/usr/bin/env bash
# check-shared-steps.sh: the steps named "Locate this workflow's commit" and "Check out
# the shared scripts" in python-test.yml equal, key for key except `if`, their copies in
# every job of rust-pyo3.yml, so the one checkout recipe stays the same in both
# workflows. python-test.yml and each rust-pyo3.yml job must carry both steps.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

uvx --from pyyaml==6.0.2 python - \
  "$REPO_DIR/.github/workflows/python-test.yml" \
  "$REPO_DIR/.github/workflows/rust-pyo3.yml" <<'PY' || exit 1
import sys

import yaml

SHARED = ("Locate this workflow's commit", "Check out the shared scripts")

failures = []


def load(path):
    """The parsed workflow, or None when it is missing or not a mapping."""
    try:
        with open(path, encoding="utf-8") as f:
            doc = yaml.safe_load(f)
    except FileNotFoundError:
        return None
    return doc if isinstance(doc, dict) else None


def shared_steps(job):
    """The job's shared steps by name, minus their `if` key."""
    found = {}
    for step in job.get("steps") or []:
        if step.get("name") in SHARED:
            found[step["name"]] = {k: v for k, v in step.items() if k != "if"}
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

for line in failures:
    print(line)
sys.exit(1 if failures else 0)
PY

echo "check-shared-steps.sh: ok"
