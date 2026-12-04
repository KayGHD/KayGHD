#!/usr/bin/env bash
# Runs every tests/test_*.sh and tests/check-*.sh; exits non-zero on the first failing file.
set -euo pipefail

cd "$(dirname "$0")"
shopt -s nullglob
tests=(test_*.sh check-*.sh)
if ((${#tests[@]} == 0)); then
  echo "no tests found" >&2
  exit 1
fi
for t in "${tests[@]}"; do
  bash "$t" || { echo "tests/run.sh: $t failed" >&2; exit 1; }
done
echo "tests/run.sh: all ${#tests[@]} file(s) passed"
