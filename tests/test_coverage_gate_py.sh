#!/usr/bin/env bash
# test_coverage_gate_py.sh: runs the pytest suites for .github/scripts/coverage_gate.py.
# Pytest and coverage come from uvx at pinned versions, so the run needs no project
# environment and leaves no bytecode or cache directory in the checkout. The exit status
# is pytest's.
set -uo pipefail
REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_DIR" || exit 1

PYTHONDONTWRITEBYTECODE=1 uvx --python 3.12 --from pytest==9.2.0 --with coverage==7.18.0 \
  pytest -q -p no:cacheprovider tests/coverage_gate
